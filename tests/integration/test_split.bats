#!/usr/bin/env bats
load '../helpers/test_helper'

setup() {
    setup_test_environment
    setup_test_workflow default
    unset APR_SIZE_POLICY APR_MAX_PROMPT_BYTES APR_MAX_BUNDLE_BYTES APR_REDACT APR_NO_LINT APR_FAIL_ON_WARN
    export APR_NO_NPX=1 APR_REQUIRE_ACK=1
    mkdir "$TEST_DIR/bin"
    printf '#!/bin/sh\ntouch "$TEST_DIR/oracle-called"\nexit 99\n' > "$TEST_DIR/bin/oracle"
    chmod +x "$TEST_DIR/bin/oracle"
    export PATH="$TEST_DIR/bin:$PATH"
}

teardown() {
    local called=false
    [[ ! -e "$TEST_DIR/oracle-called" ]] || called=true
    teardown_test_environment
    [[ "$called" == false ]]
}

# Extract a message section by its public byte offsets, without interpreting
# any headings the user's own text might contain.
section() {
    local msg=$1 role=$2 offset bytes
    read -r offset bytes < <(jq -r --argjson msg "$msg" --arg role "$role" '
        .data.parts[$msg].sections[]|select(.role==$role)|[.offset,.bytes]|@tsv' "$TEST_DIR/export")
    dd if="$TEST_DIR/part$msg" bs=1 skip="$offset" count="$bytes" 2>/dev/null
}

@test "split preview preserves every selected byte and uses the same private pack as execution" {
    local i manifest digest
    for ((i=0;i<1100;i++)); do printf '𐍈'; done > SPECIFICATION.md
    printf '\n--- APR README ---\nend of spec\n\n' >> SPECIFICATION.md
    printf '\nImplementation tail\n\n' >> IMPLEMENTATION.md
    export APR_MAX_BUNDLE_BYTES=4300 APR_MAX_PROMPT_BYTES=4400
    bash "$APR_SCRIPT" robot split 1 --include-impl --include-bytes --compact > "$TEST_DIR/export"
    bash "$APR_SCRIPT" split 1 --include-impl --json > "$TEST_DIR/summary"
    jq -e --slurpfile s "$TEST_DIR/summary" '
        .data as $x | ($x|del(.parts[].text))==$s[0] and $x.limit_bytes==4300 and
        $x.spec_split_bytes>0 and $x.spec_split_bytes<4400 and $x.spec_split_bytes%4==0 and
        ($x.parts[0].text|endswith($x.ack)) and all($x.parts[];.bytes<=4300 and .bytes==(.text|utf8bytelength))
    ' "$TEST_DIR/export"
    for i in 0 1; do
        jq -j --argjson i "$i" '.data.parts[$i].text' "$TEST_DIR/export" > "$TEST_DIR/part$i"
        [[ "$(sha256sum "$TEST_DIR/part$i" | cut -d' ' -f1)" == "$(jq -r --argjson i "$i" '.data.parts[$i].sha256' "$TEST_DIR/export")" ]]
    done
    section 0 readme | cmp README.md -
    { section 0 spec; section 1 spec; } | cmp SPECIFICATION.md -
    section 1 implementation | cmp IMPLEMENTATION.md -
    # The complete original instructions, manifest and optional final ACK
    # requirement must be byte-identical to the regular rendering.
    APR_MAX_BUNDLE_BYTES=200000 bash "$APR_SCRIPT" robot render 1 --include-impl --compact > "$TEST_DIR/render"
    jq -e --slurpfile r "$TEST_DIR/render" '.data as $x | $x.parts[0].text|contains($r[0].data.prompt)' "$TEST_DIR/export"
    jq -j .data.prompt "$TEST_DIR/render" > "$TEST_DIR/prompt"
    manifest=$(jq -c .data.manifest "$TEST_DIR/render")
    digest=$(jq -r .data.prompt_hash "$TEST_DIR/render")
    mkdir -m 700 "$TEST_DIR/retained"
    load_apr_functions
    apr_split_pack "$TEST_DIR/retained" "$manifest" "$TEST_DIR/prompt" README.md SPECIFICATION.md IMPLEMENTATION.md 4400 4300 "$digest"
    cmp "$TEST_DIR/part0" "$TEST_DIR/retained/part1.txt"
    cmp "$TEST_DIR/part1" "$TEST_DIR/retained/part2.txt"
    jq -e --slurpfile s "$TEST_DIR/summary" '.parts==$s[0].parts and .ack==$s[0].ack' "$TEST_DIR/retained/plan.json"
    run apr_split_pack "$TEST_DIR/retained" "$manifest" "$TEST_DIR/prompt" README.md SPECIFICATION.md IMPLEMENTATION.md 4400 4300 "$digest"
    assert_failure
    mkdir -m 700 "$TEST_DIR/changed"
    run apr_split_pack "$TEST_DIR/changed" '{"v":1,"files":[]}' "$TEST_DIR/prompt" README.md SPECIFICATION.md IMPLEMENTATION.md 4400 4300 "$digest"
    assert_failure
    [[ ! -e "$TEST_DIR/changed/plan.json" ]]
    printf 'changed' >> SPECIFICATION.md
    run apr_split_pack "$TEST_DIR/changed" "$manifest" "$TEST_DIR/prompt" README.md SPECIFICATION.md IMPLEMENTATION.md 4400 4300 "$digest"
    assert_failure
    [[ ! -e "$TEST_DIR/changed/plan.json" && ! -d .apr/runs ]]
}

@test "split redaction, omission and private-by-default output respect local validation" {
    local token='ghp_0123456789abcdef0123456789abcdef'
    printf '\n%s\nSpec tail\n\n' "$token" >> SPECIFICATION.md
    export APR_REDACT=1
    bash "$APR_SCRIPT" robot split 1 --compact > "$TEST_DIR/meta"
    jq -e 'all(.data.parts[];has("text")|not)' "$TEST_DIR/meta"
    bash "$APR_SCRIPT" robot split 1 --include-bytes --compact > "$TEST_DIR/export"
    jq -e --arg tok "$token" '.data as $x |
        all($x.parts[];(.text|contains($tok)|not)) and
        ($x.parts[0].text|contains("[REDACTED:github_token]")) and
        ($x.parts[1].sections|all(.role!="implementation")) and
        ($x.manifest.files|any(.role=="spec" and .redaction.counts.github_token==1))' "$TEST_DIR/export"
    printf '\nedit\n' >> SPECIFICATION.md
    bash "$APR_SCRIPT" robot split 1 --compact > "$TEST_DIR/changed"
    jq -e --slurpfile m "$TEST_DIR/meta" '.data.ack!=$m[0].data.ack' "$TEST_DIR/changed"
    printf 'tiny\n' > README.md
    capture_streams bash "$APR_SCRIPT" robot split 1 --fail-on-warn --compact
    [[ "$CAPTURED_STATUS" != 0 ]]
    jq -e '.ok==false and any(.data.errors[];.strict==true and .details.role=="readme")' <<< "$CAPTURED_STDOUT"
}

@test "split refuses oversized fixed sections, invalid UTF-8 and binary sources offline" {
    local role
    for role in README IMPLEMENTATION; do
        cp "$role.md" "$TEST_DIR/saved"
        head -c 2500 /dev/zero | tr '\000' A > "$role.md"
        run env APR_MAX_BUNDLE_BYTES=2200 bash "$APR_SCRIPT" robot split 1 --include-impl --compact
        assert_failure
        assert_output --partial split_unavailable
        mv "$TEST_DIR/saved" "$role.md"
    done
    printf '\377broken\n' >> SPECIFICATION.md
    run bash "$APR_SCRIPT" robot split 1 --compact
    assert_failure
    assert_output --partial split_unavailable
    printf 'valid\0removed?\n' > SPECIFICATION.md
    run bash "$APR_SCRIPT" robot split 1 --compact
    assert_failure
    assert_output --partial split_unavailable
    [[ ! -d .apr/runs ]]
}

@test "split exports large message text without crossing the OS single-argument limit" {
    export APR_MAX_PROMPT_BYTES=153000 APR_MAX_BUNDLE_BYTES=152000
    head -c 192000 /dev/zero | tr '\000' x > SPECIFICATION.md
    bash "$APR_SCRIPT" robot split 1 --include-bytes --compact > "$TEST_DIR/export"
    jq -e '.data.parts as $p | $p[0].bytes==152000 and $p[1].bytes>40000 and
        all($p[]; .bytes==(.text|utf8bytelength)) and
        ([$p[].sections[]|select(.role=="spec").bytes]|add)==192000' "$TEST_DIR/export"
}
