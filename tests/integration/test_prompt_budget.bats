#!/usr/bin/env bats
# Exact final prompt budgeting; Oracle is a local process fixture only.
load '../helpers/test_helper'

setup() {
    setup_test_environment
    cd "$TEST_PROJECT" || return
    setup_test_workflow default
    mkdir -p docs "$TEST_DIR/bin"
    export APR_BUDGET_CAPTURE="$TEST_DIR/budget" APR_NO_NPX=1
    export APR_MAX_RETRIES=1 APR_RECOVERY_WAIT_SECS=0 APR_BUSY_WAIT_SECONDS=0
    unset APR_MAX_PROMPT_BYTES APR_MAX_BUNDLE_BYTES APR_BUDGET_MUTATE_FILE
    cat > "$TEST_DIR/bin/oracle" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "${1:-}" >> "$APR_BUDGET_CAPTURE.invocations"
case "${1:-}" in
    --version) printf 'oracle 1.0.0\n'; exit 0 ;;
    --help) printf '%s\n' '--notify --browser-attachments --write-output'; exit 0 ;;
    status) exit 0 ;;
    session) exit 19 ;;
esac
for argument in "$@"; do
    if [[ "$argument" == --render ]]; then
        if [[ -n "${APR_BUDGET_MUTATE_FILE:-}" && ! -e "$APR_BUDGET_CAPTURE.mutated" ]]; then
            head -c 220000 /dev/zero | tr '\000' z >> "$APR_BUDGET_MUTATE_FILE"
            : > "$APR_BUDGET_CAPTURE.mutated"
        fi
        exit 0
    fi
done
printf 'producer\n' >> "$APR_BUDGET_CAPTURE.producers"
output_path=''
while [[ $# -gt 0 ]]; do
    case "$1" in
        -p) printf '%s' "$2" > "$APR_BUDGET_CAPTURE.prompt"; shift ;;
        --file) cat "$2" >> "$APR_BUDGET_CAPTURE.attachments"; shift ;;
        --write-output) output_path="$2"; shift ;;
    esac
    shift
done
[[ -n "$output_path" ]] || exit 19
for ((line=0;line<100;line++)); do
    printf 'A complete useful review of the saved specification and supporting context.\n'
done > "$output_path"
EOF
    chmod +x "$TEST_DIR/bin/oracle"
    export PATH="$TEST_DIR/bin:$PATH"
}

teardown() { teardown_test_environment; }

budget_template() {
    cat > .apr/workflows/default.yaml <<'EOF'
name: default
documents:
  readme: README.md
  spec: SPECIFICATION.md
oracle:
  model: "5.2 Thinking"
  thinking_time: heavy
rounds:
  output_dir: .apr/rounds/default
template_directives: true
template: |
EOF
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
        printf '  %s\n' "$line" >> .apr/workflows/default.yaml
    done
}

budget_large_include() {
    head -c 140000 /dev/zero | tr '\000' x > docs/large.md
    budget_template <<'EOF'
Review the supporting material:
[[APR:FILE docs/large.md]]
EOF
}

@test "prompt budget: lint and offline render report the exact final prompt bytes" {
    budget_template <<'EOF'
Review the attached source documents carefully.
EOF
    capture_streams bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local preview="$CAPTURED_STDOUT" bytes
    bytes=$(jq -j .data.prompt <<< "$preview" | LC_ALL=C wc -c | tr -d '[:space:]')
    jq -e --argjson bytes "$bytes" '.ok and .data.prompt_bytes==$bytes and .data.max_prompt_bytes==120000' <<< "$preview"
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --argjson bytes "$bytes" '.valid and .resolved.prompt_bytes==$bytes and .resolved.max_prompt_bytes==120000' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" ]]
}

@test "prompt budget: a 140KB FILE is refused before every provider probe" {
    budget_large_include
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '
        .valid==false and .code=="validation_failed" and
        .resolved.prompt_bytes>140000 and .resolved.max_prompt_bytes==120000 and
        any(.errors[]; .details.kind=="prompt_budget" and
            .details.prompt_bytes>140000 and .details.max_prompt_bytes==120000 and
            (.message|contains("120000")) and (.hint|contains("EXCERPT")))
    ' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="validation_failed" and any(.data.errors[];.details.kind=="prompt_budget")' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" run 1 --dry-run
    [[ "$CAPTURED_STATUS" -eq 4 && "$CAPTURED_STDERR" == *"120000-byte APR prompt budget"* ]]
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" && ! -e "$APR_BUDGET_CAPTURE.producers" ]]
}

@test "prompt budget: an explicit larger budget renders every included byte without trimming" {
    budget_large_include
    capture_streams env APR_MAX_PROMPT_BYTES=200000 bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local bytes
    bytes=$(jq -j .data.prompt <<< "$CAPTURED_STDOUT" | LC_ALL=C wc -c | tr -d '[:space:]')
    jq -e --argjson bytes "$bytes" '
        .ok and .data.max_prompt_bytes==200000 and .data.prompt_bytes==$bytes and $bytes>140000 and
        (.data.prompt | endswith("x"*140000))
    ' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" ]]
}

@test "prompt budget: the exact boundary passes and one byte less fails" {
    budget_template <<'EOF'
Review the complete attached documents and identify important remaining gaps.
EOF
    capture_streams bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local bytes
    bytes=$(jq -j .data.prompt <<< "$CAPTURED_STDOUT" | LC_ALL=C wc -c | tr -d '[:space:]')
    capture_streams env APR_MAX_PROMPT_BYTES="$bytes" bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --argjson bytes "$bytes" '.valid and .resolved.prompt_bytes==$bytes and .resolved.max_prompt_bytes==$bytes' <<< "$CAPTURED_STDOUT"
    capture_streams env APR_MAX_PROMPT_BYTES="$((bytes-1))" bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e --argjson bytes "$bytes" '
        .ok==false and .data.resolved.prompt_bytes==$bytes and .data.resolved.max_prompt_bytes==($bytes-1) and
        any(.data.errors[];.details.kind=="prompt_budget")
    ' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" ]]
}

@test "prompt budget: UTF-8 and final included newlines count as emitted bytes" {
    printf 'Caf\303\251 \360\237\214\215\n\n' > docs/unicode.md
    budget_template <<'EOF'
Review this supporting note:
[[APR:FILE docs/unicode.md]]
EOF
    capture_streams bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local bytes
    bytes=$(jq -j .data.prompt <<< "$CAPTURED_STDOUT" | LC_ALL=C wc -c | tr -d '[:space:]')
    jq -e --argjson bytes "$bytes" '
        .data.prompt_bytes==$bytes and
        (.data.prompt|endswith("Caf\u00e9 \ud83c\udf0d\n\n")) and
        ($bytes > (.data.prompt|length))
    ' <<< "$CAPTURED_STDOUT"
    capture_streams env APR_MAX_PROMPT_BYTES="$bytes" bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams env APR_MAX_PROMPT_BYTES="$((bytes-1))" bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e --argjson bytes "$bytes" 'any(.errors[];.details.kind=="prompt_budget" and .details.prompt_bytes==$bytes)' <<< "$CAPTURED_STDOUT"
}

@test "prompt budget: invalid explicit limits fail configuration validation" {
    local limit
    for limit in '' 0 000000000 -1 +42 1.5 120000bytes 1000000000; do
        capture_streams env APR_MAX_PROMPT_BYTES="$limit" bash "$APR_SCRIPT" lint 1 --json
        [[ "$CAPTURED_STATUS" -eq 4 ]]
        jq -e '
            .valid==false and .code=="config_error" and
            any(.errors[];.source.label=="APR_MAX_PROMPT_BYTES" and (.hint|contains("120000")))
        ' <<< "$CAPTURED_STDOUT"
    done
    capture_streams env APR_MAX_PROMPT_BYTES=invalid bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="config_error"' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" ]]
}

@test "prompt budget: decimal leading zeros and a nine-digit positive limit are valid" {
    capture_streams env APR_MAX_PROMPT_BYTES=000120000 bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.valid and .resolved.max_prompt_bytes==120000' <<< "$CAPTURED_STDOUT"
    capture_streams env APR_MAX_PROMPT_BYTES=999999999 bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.max_prompt_bytes==999999999' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" ]]
}

@test "prompt budget: attached file sizes remain separate from prompt bytes" {
    head -c 160000 /dev/zero | tr '\000' x > README.md
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '
        .valid and .resolved.prompt_bytes<120000 and .resolved.max_prompt_bytes==120000 and
        any(.resolved.manifest.files[];.role=="readme" and .included and .bytes==160000) and
        .resolved.bundle_budget.attachment_bytes>160000 and
        .resolved.bundle_budget.total_bytes<.resolved.bundle_budget.max_bytes
    ' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" ]]
}

@test "prompt budget: explicit no-lint retains its recorded execution bypass" {
    capture_streams env APR_MAX_PROMPT_BYTES=1 bash "$APR_SCRIPT" run 1 --dry-run
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_BUDGET_CAPTURE.invocations" ]]
    capture_streams env APR_MAX_PROMPT_BYTES=1 APR_MAX_BUNDLE_BYTES=1 bash "$APR_SCRIPT" run 1 --no-lint --wait --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *"lint explicitly bypassed"* ]]
    [[ $(wc -l < "$APR_BUDGET_CAPTURE.producers") -eq 1 ]]
    jq -e '.validation.bypassed and .validation.bundle_budget==null and .state=="finished"' .apr/rounds/default/round_1.meta.json
}

@test "bundle budget: offline surfaces count prompt and selected UTF-8 bytes plus an explicit framing reserve" {
    printf '# README\nCaf\303\251 \360\237\214\215\n\n' > README.md
    printf '# Specification\nFull source with trailing newlines.\n\n\n' > SPECIFICATION.md
    budget_template <<'EOF'
Review the attached source documents and this repeated context:
[[APR:FILE README.md]]
EOF
    capture_streams bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local preview="$CAPTURED_STDOUT" prompt_bytes readme_bytes spec_bytes budget
    prompt_bytes=$(jq -j .data.prompt <<< "$preview" | LC_ALL=C wc -c | tr -d '[:space:]')
    readme_bytes=$(LC_ALL=C wc -c < README.md | tr -d '[:space:]')
    spec_bytes=$(LC_ALL=C wc -c < SPECIFICATION.md | tr -d '[:space:]')
    jq -e --argjson prompt "$prompt_bytes" --argjson readme "$readme_bytes" --argjson spec "$spec_bytes" '
        .ok and (.data.bundle_budget == {
            accounting:"content_plus_framing_reserve",prompt_bytes:$prompt,attachment_bytes:($readme+$spec),
            content_bytes:($prompt+$readme+$spec),framing_reserve_bytes:8192,per_file_framing_reserve_bytes:4096,
            total_bytes:($prompt+$readme+$spec+8192),max_bytes:200000,
            per_file_bytes:[{role:"readme",path:"README.md",bytes:$readme},{role:"spec",path:"SPECIFICATION.md",bytes:$spec}]
        })
    ' <<< "$preview"
    budget=$(jq -c .data.bundle_budget <<< "$preview")
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --argjson budget "$budget" '.resolved.bundle_budget==$budget' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" lint 1
    [[ "$CAPTURED_STATUS" -eq 0 && -z "$CAPTURED_STDOUT" && "$CAPTURED_STDERR" == *'Bundle budget:'* ]]
    [[ "$CAPTURED_STDERR" == *"readme: $readme_bytes bytes"* && "$CAPTURED_STDERR" == *'framing reserve 8192'* ]]
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" ]]
}

@test "bundle budget: individually fitting attachments cannot exceed the combined budget before provider discovery" {
    head -c 105000 /dev/zero | tr '\000' r > README.md
    head -c 105000 /dev/zero | tr '\000' s > SPECIFICATION.md
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '
        .valid==false and .resolved.prompt_bytes<120000 and
        .resolved.bundle_budget.attachment_bytes==210000 and .resolved.bundle_budget.max_bytes==200000 and
        any(.errors[];.details.kind=="bundle_budget" and .details.total_bytes>210000 and (.hint|contains("APR_MAX_BUNDLE_BYTES")))
    ' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="validation_failed" and any(.data.errors[];.details.kind=="bundle_budget")' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.state=="failed" and .execution.attempts_count==0 and .validation.bundle_budget.attachment_bytes==210000' \
        .apr/rounds/default/round_1.meta.json
    capture_streams bash "$APR_SCRIPT" run 1 --dry-run
    [[ "$CAPTURED_STATUS" -eq 4 && "$CAPTURED_STDERR" == *'200000-byte APR bundle budget'* ]]
    capture_streams bash "$APR_SCRIPT" run 1 --render
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" && ! -e "$APR_BUDGET_CAPTURE.producers" ]]
}

@test "bundle budget: the exact budget boundary includes framing and one byte less fails" {
    capture_streams bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local total
    total=$(jq -r .data.bundle_budget.total_bytes <<< "$CAPTURED_STDOUT")
    capture_streams env APR_MAX_BUNDLE_BYTES="$total" bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --argjson total "$total" '.valid and .resolved.bundle_budget.total_bytes==$total and .resolved.bundle_budget.max_bytes==$total' <<< "$CAPTURED_STDOUT"
    capture_streams env APR_MAX_BUNDLE_BYTES="$((total-1))" bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e --argjson total "$total" '
        .ok==false and .data.resolved.bundle_budget.total_bytes==$total and
        any(.data.errors[];.details.kind=="bundle_budget" and .details.max_bytes==($total-1))
    ' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" ]]
}

@test "bundle budget: implementation bytes count only when selected explicitly or by cadence" {
    head -c 210000 /dev/zero | tr '\000' i > IMPLEMENTATION.md
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.valid and .resolved.bundle_budget.attachment_bytes<210000 and (.resolved.bundle_budget.per_file_bytes|length)==2' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" lint 1 --include-impl --json
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.resolved.include_impl_effective and .resolved.bundle_budget.framing_reserve_bytes==12288 and any(.resolved.bundle_budget.per_file_bytes[];.role=="implementation" and .bytes==210000)' <<< "$CAPTURED_STDOUT"
    printf '\nimpl_every_n: 4\n' >> .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" lint 4 --json
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.resolved.include_impl_requested==false and .resolved.include_impl_effective and .resolved.impl_reason=="impl_every_n" and any(.errors[];.details.kind=="bundle_budget")' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" ]]
}

@test "bundle budget: a missing optional attachment contributes neither bytes nor framing" {
    cat > .apr/workflows/optional.yaml <<'EOF'
readme: README.md
spec: SPECIFICATION.md
implementation: missing-implementation.md
model: "5.2 Thinking"
thinking_time: heavy
output_dir: .apr/rounds/optional
impl_every_n: 1
EOF
    capture_streams bash "$APR_SCRIPT" lint 1 --workflow optional --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '
        .valid and .resolved.include_impl_effective==false and
        .resolved.bundle_budget.framing_reserve_bytes==8192 and
        ([.resolved.bundle_budget.per_file_bytes[].role]==["readme","spec"]) and
        any(.resolved.manifest.files[];.role=="implementation" and .skip_reason=="missing_optional")
    ' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" ]]
}

@test "bundle budget: invalid explicit limits fail locally while leading zeros remain decimal" {
    local limit
    for limit in '' 0 000000000 -1 +42 1.5 200000bytes 1000000000; do
        capture_streams env APR_MAX_BUNDLE_BYTES="$limit" bash "$APR_SCRIPT" robot run 1 --compact
        [[ "$CAPTURED_STATUS" -eq 4 ]]
        jq -e '.ok==false and .code=="config_error" and any(.data.errors[];.source.label=="APR_MAX_BUNDLE_BYTES" and (.hint|contains("200000")))' <<< "$CAPTURED_STDOUT"
    done
    capture_streams env APR_MAX_BUNDLE_BYTES=000200000 bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.valid and .resolved.bundle_budget.max_bytes==200000' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" ]]
}

@test "bundle budget: explicit larger budgets send all original bytes and persist the accounting" {
    head -c 130000 /dev/zero | tr '\000' r > README.md
    head -c 130000 /dev/zero | tr '\000' s > SPECIFICATION.md
    capture_streams env APR_MAX_BUNDLE_BYTES=400000 bash "$APR_SCRIPT" run 1 --wait --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_BUDGET_CAPTURE.producers") -eq 1 ]]
    cmp "$APR_BUDGET_CAPTURE.attachments" <(cat README.md SPECIFICATION.md)
    local prompt_bytes
    prompt_bytes=$(LC_ALL=C wc -c < "$APR_BUDGET_CAPTURE.prompt" | tr -d '[:space:]')
    jq -e --argjson prompt "$prompt_bytes" '
        .state=="finished" and .validation.bypassed==false and
        .validation.bundle_budget.prompt_bytes==$prompt and .validation.bundle_budget.attachment_bytes==260000 and
        .validation.bundle_budget.total_bytes==($prompt+260000+8192) and .validation.bundle_budget.max_bytes==400000
    ' .apr/rounds/default/round_1.meta.json
}

@test "bundle budget: a larger bundle allowance never disables the independent prompt guard" {
    budget_large_include
    capture_streams env APR_MAX_BUNDLE_BYTES=999999999 bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.code=="validation_failed" and any(.data.errors[];.details.kind=="prompt_budget") and all(.data.errors[];.details.kind!="bundle_budget")' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" ]]
}

@test "bundle budget: queued execution still enforces its budget when direct lint is bypassed" {
    capture_streams bash "$APR_SCRIPT" queue add 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams env APR_MAX_BUNDLE_BYTES=1 APR_NO_LINT=1 bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="validation_failed" and .data.counts.failed==1 and .data.entries[0].execution.attempts_count==0' <<< "$CAPTURED_STDOUT"
    jq -e '.validation.bypassed==false and .validation.bundle_budget.max_bytes==1 and .execution.attempts_count==0' \
        .apr/rounds/default/round_1.meta.json
    [[ ! -e "$APR_BUDGET_CAPTURE.invocations" && ! -e "$APR_BUDGET_CAPTURE.producers" ]]
}

@test "bundle budget: attachment growth after validation cannot replace the accepted captured bytes" {
    export APR_BUDGET_MUTATE_FILE="$TEST_PROJECT/README.md"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry
    [[ -e "$APR_BUDGET_CAPTURE.mutated" && $(LC_ALL=C wc -c < README.md) -gt 220000 ]]
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_BUDGET_CAPTURE.producers" ]]
    jq -e '.state=="failed" and .outcome.code=="attachment_mismatch" and .execution.attempts_count==0 and .validation.bundle_budget.total_bytes<200000' \
        .apr/rounds/default/round_1.meta.json
}
