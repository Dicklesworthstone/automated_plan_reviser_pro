#!/usr/bin/env bats
# Public CLI qualification for explicit size policies and transformed input
# custody. Oracle below is a local recorder, not a live-provider receipt.
load '../helpers/test_helper'

setup() {
    setup_test_environment
    cd "$TEST_PROJECT" || return
    setup_test_workflow default
    mkdir -p docs "$TEST_DIR/bin" "$TEST_DIR/capture" "$TEST_DIR/originals"
    unset APR_REDACT APR_VERIFY_COMPOSER APR_TEST_PREVIEW
    unset APR_SIZE_POLICY APR_MAX_PROMPT_BYTES APR_MAX_BUNDLE_BYTES APR_REQUIRE_ACK APR_NO_LINT
    unset APR_TRIM_MUTATE_FILE APR_TRIM_BLOCK ORACLE_REMOTE_POOL ORACLE_REMOTE_HOST ORACLE_REMOTE_TOKEN
    export APR_TRIM_CAPTURE="$TEST_DIR/capture" APR_NO_NPX=1
    export APR_MAX_RETRIES=1 APR_RECOVERY_WAIT_SECS=0 APR_BUSY_WAIT_SECONDS=0
    cat > "$TEST_DIR/bin/oracle" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "${1:-}" >> "$APR_TRIM_CAPTURE/invocations"
[[ "${APR_TRIM_BLOCK:-0}" != 1 ]] || exit 99
case "${1:-}" in
    --version) printf 'oracle 1.0.0\n'; exit 0 ;;
    --help) printf '%s\n' '--dry-run [mode] --notify --browser-attachments --write-output'; exit 0 ;;
    status) exit 0 ;;
    session) exit 19 ;;
esac
preview=false render=false copy=false prompt='' output_path=''
files=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) [[ "$2" == json ]]; preview=true; shift ;;
        --render) render=true ;;
        --copy) copy=true ;;
        -p)
            prompt="$2"; shift
            if [[ "$prompt" == - && ${APR_TEST_DASH_PROMPT:-supported} == supported ]]; then
                # Save the exact UTF-8 byte stream, including final newlines.
                prompt=$(cat && printf '.'); prompt=${prompt%.}
                printf 'stdin\n' >> "$APR_TRIM_CAPTURE/transport"
            fi ;;
        --file) files+=("$2"); shift ;;
        --write-output) output_path="$2"; shift ;;
    esac
    shift
done
if [[ "$preview" == true ]]; then
    printf 'preview\n' >> "$APR_TRIM_CAPTURE/previews"
    printf '[preview] local render\n\nPreview JSON\n'
    if [[ "${APR_TEST_PREVIEW:-}" == malformed ]]; then echo '{"broken":'; exit 0; fi
    {
        printf '%s\n' "$(printf '%s' "$prompt" | jq -jRs 'sub("\\s+\\z";"")')"
        for path in "${files[@]}"; do
            printf '\n### File: %s\n' "$path"
            # Input fixtures have nonempty final lines and a final LF.
            awk '{lines[NR]=$0} END {
                print "Lines: 1-" NR; print "````md"
                for(i=1;i<=NR;i++) printf "%*d | %s\n",length(NR),i,lines[i]
                print "````"
            }' "$path"
        done
    } | jq -Rs --argjson count "${#files[@]}" --arg change "${APR_TEST_PREVIEW:-}" '
        {engine:"browser",attachments:[],inlineFileCount:$count,
         composerText:(rtrimstr("\n") | if $change=="changed" then sub("bound payload";"other payload") else . end)}
    ' | tee "$APR_TRIM_CAPTURE/preview.json"
    exit 0
fi
if [[ "$render" == true && ${#files[@]} -eq 0 ]]; then
    # A real capability probe occurs after lint and before retained capture.
    # Change only a discarded final byte, preserving the source byte count.
    if [[ -n "${APR_TRIM_MUTATE_FILE:-}" && ! -e "$APR_TRIM_CAPTURE/mutated" ]]; then
        size=$(LC_ALL=C wc -c < "$APR_TRIM_MUTATE_FILE")
        printf 'z' | dd of="$APR_TRIM_MUTATE_FILE" bs=1 seek="$((size-1))" conv=notrunc 2>/dev/null
        : > "$APR_TRIM_CAPTURE/mutated"
    fi
    printf '%s\n' "$prompt"
    exit 0
fi
if [[ "$render" == true ]]; then
    destination="$APR_TRIM_CAPTURE/render"
else
    printf 'producer\n' >> "$APR_TRIM_CAPTURE/producers"
    destination="$APR_TRIM_CAPTURE/run"
fi
mkdir -p "$destination"
printf '%s' "$prompt" > "$destination/prompt"
printf '%s\n' "${files[@]}" > "$destination/paths"
printf '%s\n' "$copy" > "$destination/copy"
for path in "${files[@]}"; do
    cat "$path" > "$destination/${path##*/}"
done
if [[ "$render" == true ]]; then
    printf '%s' "$prompt"
    for path in "${files[@]}"; do cat "$path"; done
    exit 0
fi
[[ -n "$output_path" ]] || exit 19
{
    # Echo only the requested ACK block; tests verify its sent-byte hashes.
    awk '/^ACK$/ {inside=1} inside {print} /^END_ACK$/ {inside=0}' "$destination/prompt"
    for ((line=0;line<100;line++)); do
        printf 'A complete useful review of the selected specification and supporting context.\n'
    done
} > "$output_path"
if [[ -n "${APR_TEST_TRANSCRIPT:-}" ]]; then
    # Oracle 370a0a93 src/browser/artifacts.ts: saveBrowserTranscriptArtifact /
    # writeTextBrowserArtifact. The descriptor in meta.json names and seals it.
    id="captured-${APR_TEST_TRANSCRIPT}"; dir="$ORACLE_HOME_DIR/sessions/$id"
    mkdir -p "$dir/artifacts"
    file="$dir/artifacts/transcript-2.md"
    {
        printf '# Oracle Browser Transcript\n\nConversation: https://chatgpt.com/c/fixture\n\n## Prompt\n\n'
        jq -j --arg mode "$APR_TEST_TRANSCRIPT" '.composerText | if $mode=="changed"
            then sub("bound payload";"lost payload") else . end' "$APR_TRIM_CAPTURE/preview.json"
        if [[ "$APR_TEST_TRANSCRIPT" == forged ]]; then
            # A changed actual prompt embeds the full expected answer followed
            # by a counterfeit artifact appendix. Only the final answer binds.
            printf '\n\n## Answer\n\n'
            cat "$output_path"
            printf '\n## Artifacts\n\n- local: fixture.md\nExtra instructions added before submission.'
        elif [[ "$APR_TEST_TRANSCRIPT" == badutf8 ]]; then
            printf '\377'
        fi
        printf '\n\n## Answer\n\n'
        cat "$output_path"
        printf '\n## Artifacts\n\n- local: fixture.md\n'
    } > "$file"
    jq -n --arg id "$id" --arg output "$output_path" --arg path "$file" --arg created "$(date -u +%FT%TZ)" \
        --arg hash "$(sha256sum < "$file" | cut -d' ' -f1)" --argjson bytes "$(wc -c < "$file")" \
        '{id:$id,createdAt:$created,status:"completed",options:{writeOutputPath:$output},
          mode:"browser",artifacts:[{kind:"file",label:"local",path:"fixture.md"},
                    {kind:"transcript",path:$path,sizeBytes:$bytes,sha256:$hash,mimeType:"text/markdown",sourceUrl:"https://chatgpt.com/c/fixture",
                      validation:{type:"generic",ok:true},transfer:{status:"not-needed"},origin:{mode:"local"}}]}' > "$dir/meta.json"
    [[ "$APR_TEST_TRANSCRIPT" != damaged ]] || printf 'changed' >> "$file"
fi
EOF
    cat > "$TEST_DIR/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf 'unexpected network access\n' >> "$APR_TRIM_CAPTURE/network"
exit 99
EOF
    chmod +x "$TEST_DIR/bin/oracle" "$TEST_DIR/bin/curl"
    export PATH="$TEST_DIR/bin:$PATH"
}

teardown() { teardown_test_environment; }

@test "large prompt transport: render, clipboard, composer, producer and offline replay agree" {
    export APR_MAX_PROMPT_BYTES=180000 APR_VERIFY_COMPOSER=1
    head -c 140000 /dev/zero | tr '\000' x > docs/long.txt
    printf 'Résumé.\n\n' >> docs/long.txt
    trim_template <<< 'Review [[APR:FILE docs/long.txt]]'
    bash "$APR_SCRIPT" robot render 1 --compact | jq -ej .data.prompt > "$TEST_DIR/expected"
    [[ $(wc -c < "$TEST_DIR/expected") -gt 131072 ]]
    bash "$APR_SCRIPT" run 1 --render --copy > "$TEST_DIR/render"
    cmp "$TEST_DIR/expected" "$APR_TRIM_CAPTURE/render/prompt"
    [[ $(cat "$APR_TRIM_CAPTURE/render/copy") == true ]]
    bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    cmp "$TEST_DIR/expected" "$APR_TRIM_CAPTURE/run/prompt"
    jq -e '.state=="finished" and .trust.composer_preview.status=="matched"' .apr/rounds/default/round_1.meta.json
    bash "$APR_SCRIPT" robot replay 1 --include-bytes --compact | jq -er .data.prompt.base64 | base64 --decode |
        cmp - "$TEST_DIR/expected"
    bash "$APR_SCRIPT" robot run 2 --compact > "$TEST_DIR/started"
    trim_wait_for_terminal 2
    jq -e '.state=="finished" and .trust.composer_preview.status=="matched"' .apr/rounds/default/round_2.meta.json
    [[ $(wc -l < "$APR_TRIM_CAPTURE/producers") == 2 ]]
}

@test "large prompt transport: incompatible Oracle refuses before submission while local preview remains available" {
    export APR_MAX_PROMPT_BYTES=180000 APR_TEST_DASH_PROMPT=unsupported
    # Platforms with room for this argument can still use the older Oracle.
    # Exercise hard refusal only when the kernel actually enforces this limit.
    local padding
    printf -v padding '%140000s' ''
    if command -p sh -c : "$padding" >/dev/null 2>&1; then skip "kernel permits 140 KB arguments"; fi
    head -c 140000 /dev/zero | tr '\000' x > docs/long.txt
    trim_template <<< 'Review [[APR:FILE docs/long.txt]]'
    bash "$APR_SCRIPT" robot render 1 --compact | jq -e '.ok and .data.prompt_bytes>131072'
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 3 ]]
    jq -e '.ok==false and .code=="dependency_missing" and .data.kind=="prompt_stdin_unsupported"' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" run 2 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 3 && "$CAPTURED_STDERR" == *'-p -'* && ! -e "$APR_TRIM_CAPTURE/producers" ]]
}

@test "large prompt transport: an older Oracle retains its working literal-argument path" {
    export APR_MAX_PROMPT_BYTES=130000 APR_TEST_DASH_PROMPT=unsupported
    local padding
    printf -v padding '%125000s' ''
    if ! command -p sh -c : "$padding" >/dev/null 2>&1; then skip "kernel requires stdin below 125 KB"; fi
    head -c 121000 /dev/zero | tr '\000' y > docs/long.txt
    trim_template <<< 'Review [[APR:FILE docs/long.txt]]'
    bash "$APR_SCRIPT" robot render 1 --compact | jq -ej .data.prompt > "$TEST_DIR/expected"
    bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    cmp "$TEST_DIR/expected" "$APR_TRIM_CAPTURE/run/prompt"
    [[ ! -e "$APR_TRIM_CAPTURE/transport" && $(wc -l < "$APR_TRIM_CAPTURE/producers") -eq 1 ]]
}

@test "redaction: render, clipboard, producer and offline replay agree on sanitized bytes" {
    export APR_REDACT=1 APR_REQUIRE_ACK=1 APR_VERIFY_COMPOSER=1
    local token='ghp_0123456789abcdef0123456789abcdef' key='sk-1234567890abcdefghijklmnopqrstuvwxyz'
    printf 'Résumé\nBearer %s.jwt-tail\n%s\n' "$token" "$token" > README.md
    printf 'Specification.\n-----BEGIN RSA PRIVATE KEY-----\nprivate-body\n-----END RSA PRIVATE KEY-----\nFinal.\n' > SPECIFICATION.md
    printf '%s\n' "$key" > docs/context
    trim_template <<EOF
Review these documents. Configured fixture: $token
Complete: [[APR:FILE docs/context]]
Excerpt: [[APR:EXCERPT docs/context 8]]
EOF
    cp README.md SPECIFICATION.md "$TEST_DIR/originals/"
    bash "$APR_SCRIPT" robot render 1 --compact > "$TEST_DIR/preview"
    jq -e '.data.prompt|contains("[REDACTED:github_token]") and contains("Complete: [REDACTED:api_key]") and contains("Excerpt: [REDACTE")' "$TEST_DIR/preview"
    bash "$APR_SCRIPT" run 1 --render --copy > "$TEST_DIR/clipboard"
    [[ $(cat "$APR_TRIM_CAPTURE/render/copy") == true ]]
    bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    cmp "$APR_TRIM_CAPTURE/render/README.md" "$APR_TRIM_CAPTURE/run/README.md"
    cmp "$APR_TRIM_CAPTURE/render/SPECIFICATION.md" "$APR_TRIM_CAPTURE/run/SPECIFICATION.md"
    cmp "$APR_TRIM_CAPTURE/render/prompt" "$APR_TRIM_CAPTURE/run/prompt"
    cmp README.md "$TEST_DIR/originals/README.md"
    cmp SPECIFICATION.md "$TEST_DIR/originals/SPECIFICATION.md"
    local ledger=.apr/rounds/default/round_1.meta.json id
    id=$(jq -r .run_id "$ledger")
    jq -e --arg hash "$(sha256sum "$APR_TRIM_CAPTURE/run/SPECIFICATION.md" | cut -d' ' -f1)" \
       '.state=="finished" and .trust.ack.ack_matches_manifest and .trust.composer_preview.status=="matched" and
        any(.inputs.files[]; .role=="spec" and .sha256==$hash and .redaction.counts.private_key==1 and .redaction.original_sha256!=$hash)' "$ledger"
    export APR_TRIM_BLOCK=1
    bash "$APR_SCRIPT" robot replay 1 --include-bytes --compact > "$TEST_DIR/replay"
    jq -jr '.data.files[]|select(.role=="readme")|.base64' "$TEST_DIR/replay" | base64 --decode |
        cmp - "$APR_TRIM_CAPTURE/run/README.md"
    trim_assert_captured_manifest "$TEST_DIR/preview" .data.manifest "$APR_TRIM_CAPTURE/run"
    if grep -rF -e "$token" -e "$key" -e private-body -e '.jwt-tail' "$APR_TRIM_CAPTURE/run" ".apr/runs/default/$id/inputs" \
            "$TEST_DIR/preview" "$TEST_DIR/clipboard" "$TEST_DIR/replay"; then return 1; fi
    bash "$APR_SCRIPT" robot run 1 --resume --compact | jq -e '.data.status=="completed"'
}

@test "redaction: unsupported policy or binary text fails before provider access" {
    export APR_REDACT=1
    trim_template <<< 'Review the attached documents.'
    printf 'before\0after\n' > SPECIFICATION.md
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" != 0 && ! -e "$APR_TRIM_CAPTURE/invocations" ]]
    printf 'Useful specification.\n' > SPECIFICATION.md
    capture_streams env APR_REDACT=typo bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" != 0 && ! -e "$APR_TRIM_CAPTURE/invocations" ]]
}

@test "redaction: trim and excerpt count sanitized bytes and refuse altered credentials" {
    export APR_REDACT=1 APR_SIZE_POLICY=auto-trim APR_MAX_BUNDLE_BYTES=16000
    local token='ghp_0123456789abcdef0123456789abcdef'
    printf '%s\n' "$token" > README.md
    printf 'Text %s\n' {1..5000} > SPECIFICATION.md
    trim_template <<< 'Review [[APR:FILE README.md]] and the attached specification.'
    bash "$APR_SCRIPT" robot render 1 --compact > "$TEST_DIR/preview"
    jq -e '.data.manifest.files|any(.role=="spec" and .trim!=null and .redaction.policy=="credentials-v1")' "$TEST_DIR/preview"
    bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ $(cat "$APR_TRIM_CAPTURE/run/README.md") == '[REDACTED:github_token]' ]]
    printf 'ghp_2223456789abcdef0123456789abcdef\n' > README.md
    export APR_TRIM_BLOCK=1
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" != 0 && $(wc -l < "$APR_TRIM_CAPTURE/producers") -eq 1 ]]
}

@test "composer transcript: verify the completed Oracle session artifact and hold an inconsistent review" {
    export APR_VERIFY_COMPOSER=1 ORACLE_HOME_DIR="$TEST_DIR/oracle"
    trim_template <<< 'Review the attached sources.'
    printf 'Résumé of the bound payload.\n\n## Answer\n\nEmbedded Markdown heading.\n\n## Artifacts\n\n- local: fixture.md\n' > README.md
    printf 'Useful specification.\n' > SPECIFICATION.md
    local mode round=0 id record
    for mode in matched forged badutf8 damaged changed; do
        export APR_TEST_TRANSCRIPT="$mode"
        round=$((round+1))
        bash "$APR_SCRIPT" run "$round" --wait --no-preflight --no-retry
        record=".apr/rounds/default/round_$round.meta.json"
        jq -e --arg mode "$mode" '.trust | .composer_preview.status=="matched" and
            (.composer_transcript.status==(if ($mode=="changed" or $mode=="forged") then "mismatch" elif $mode=="matched" then "matched" else "unverifiable" end))' "$record" ||
            { jq .trust "$record"; return 1; }
        id=$(jq -r .run_id "$record")
        bash "$APR_SCRIPT" robot run-status "run:default:$id" --compact |
            jq -e '.data.composer_transcript.status!=null'
    done
    capture_streams bash "$APR_SCRIPT" robot integrate 5 --compact
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    export APR_TRIM_BLOCK=1
    bash "$APR_SCRIPT" robot stats --compact | jq -e '.data.convergence |
        .detected==false and .reason=="composer_transcript_mismatch" and .unverified_round==5'
    capture_streams bash "$APR_SCRIPT" robot run 5 --resume --compact
    [[ "$CAPTURED_STATUS" -ne 0 && $(wc -l < "$APR_TRIM_CAPTURE/producers") -eq 5 ]]
}

@test "composer verification: checks numbered source sections and reuses verified evidence offline" {
    export APR_VERIFY_COMPOSER=1
    trim_template <<< 'Review the attached sources.'
    printf 'Résumé of the bound payload.\n### File: internal example\n```md\nExample code.\n```\n' > README.md
    printf 'Specification line %s.\n' {1..15} > SPECIFICATION.md
    bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    local record=.apr/rounds/default/round_1.meta.json id
    jq -e '.trust.composer_preview | .status=="matched" and .inline_file_count==2 and .composer_bytes>0' "$record"
    id=$(jq -r .run_id "$record")
    bash "$APR_SCRIPT" robot run-status "run:default:$id" --compact |
        jq -e '.data.composer_preview.status=="matched"'
    export APR_TRIM_BLOCK=1
    bash "$APR_SCRIPT" robot run 1 --resume --compact | jq -e '.data.reused'
    [[ $(wc -l < "$APR_TRIM_CAPTURE/producers") -eq 1 && $(wc -l < "$APR_TRIM_CAPTURE/previews") -eq 1 ]]
}

@test "composer verification: changed content and unreadable preview refuse a producer with structured evidence" {
    export APR_VERIFY_COMPOSER=1
    trim_template <<< 'Review the attached sources.'
    printf 'Résumé of the bound payload.\n' > README.md
    printf 'Useful specification.\n' > SPECIFICATION.md
    local mode round=1
    for mode in changed malformed; do
        export APR_TEST_PREVIEW="$mode"
        capture_streams bash "$APR_SCRIPT" robot run "$round" --compact
        [[ "$CAPTURED_STATUS" == 4 && ! -e "$APR_TRIM_CAPTURE/producers" ]]
        jq -e --arg mode "$mode" '.code=="attachment_mismatch" and
            (.data.composer_preview | if $mode=="changed" then .reason=="file_section" and .role=="readme" else .status=="unverifiable" end)' <<< "$CAPTURED_STDOUT"
        jq -e '.execution.attempts_count==0 and .state=="failed" and .trust.composer_preview.status!="matched"' ".apr/rounds/default/round_$round.meta.json"
        round=$((round+1))
    done
}

@test "composer verification: measured UTF-8 payload enforces the budget before browser launch" {
    export APR_VERIFY_COMPOSER=1 APR_MAX_BUNDLE_BYTES=30000
    trim_template <<< 'Review the selected sources.'
    printf 'x\n%.0s' {1..7000} > SPECIFICATION.md
    printf 'Useful README.\n' > README.md
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" == 4 && ! -e "$APR_TRIM_CAPTURE/producers" ]]
    jq -e '.data.composer_preview | .reason=="composer_budget" and .composer_bytes>30000' <<< "$CAPTURED_STDOUT"
}

@test "composer evidence: retained failures, successful reruns and unchecked runs stay distinct in reports" {
    export APR_VERIFY_COMPOSER=1 APR_TEST_PREVIEW=changed
    trim_template <<< 'Review the attached sources.'
    printf 'Résumé of the bound payload.\n' > README.md
    printf 'Useful specification.\n' > SPECIFICATION.md
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" == 4 ]]
    local refused
    refused=$(jq -r .run_id .apr/rounds/default/round_1.meta.json)

    unset APR_TEST_PREVIEW
    bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    export APR_TEST_PREVIEW=malformed
    capture_streams bash "$APR_SCRIPT" robot run 2 --compact
    [[ "$CAPTURED_STATUS" == 4 ]]
    unset APR_VERIFY_COMPOSER
    bash "$APR_SCRIPT" run 3 --wait --no-preflight --no-retry
    export APR_TRIM_BLOCK=1

    bash "$APR_SCRIPT" stats --json > "$TEST_DIR/report"
    jq -e --arg refused "$refused" '
      .execution.summary.composer_previews=={matched:1,mismatch:1,unverifiable:1,unrecorded:1} and
      any(.execution.runs[];.run_id==$refused and .execution.attempts_count==0 and
          .composer_preview.reason=="file_section" and .composer_preview.role=="readme") and
      any(.execution.runs[];.round==1 and .outcome.ok and .composer_preview.composer_bytes>0) and
      any(.execution.runs[];.round==2 and .composer_preview.reason=="preview_format") and
      any(.execution.runs[];.round==3 and .composer_preview==null)
    ' "$TEST_DIR/report"
    ! grep -Fq 'bound payload' "$TEST_DIR/report"
    bash "$APR_SCRIPT" stats --export json --rounds 1-1 |
        jq -e '.execution.summary.composer_previews=={matched:1,mismatch:1,unverifiable:0,unrecorded:0}'
    capture_streams bash "$APR_SCRIPT" stats
    [[ "$CAPTURED_STATUS" == 0 && "$CAPTURED_STDERR" == *"file_section (readme)"* ]]
    bash "$APR_SCRIPT" stats --export csv | grep -F '"mismatch","file_section","readme"'
    bash "$APR_SCRIPT" stats --export md | grep -F 'mismatch: file_section (readme)'
}

@test "composer verification: an ordinary completed round cannot satisfy a verified resume" {
    trim_template <<< 'Review the attached sources.'
    printf 'Complete project README.\n' > README.md
    printf 'Complete project specification.\n' > SPECIFICATION.md
    bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    export APR_VERIFY_COMPOSER=1 APR_TRIM_BLOCK=1
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 && $(wc -l < "$APR_TRIM_CAPTURE/producers") -eq 1 && ! -e "$APR_TRIM_CAPTURE/previews" ]]
    jq -e '.ok==false' <<< "$CAPTURED_STDOUT"
}

@test "composer evidence: a refused preview preserves exact replay and diagnostic inputs before any producer" {
    export APR_VERIFY_COMPOSER=1 APR_TEST_PREVIEW=changed
    trim_template <<< 'Review the attached sources.'
    printf 'Résumé of the bound payload.\n' > README.md
    printf 'Original specification bytes.\n' > SPECIFICATION.md
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" == 4 && ! -e "$APR_TRIM_CAPTURE/producers" ]]
    local reference directory retained
    reference="run:default:$(jq -r .run_id .apr/rounds/default/round_1.meta.json)"
    local record=.apr/rounds/default/round_1.meta.json
    jq -e '.state=="failed" and .inputs.status=="complete" and .inputs.prompt_hash!=null and
           .execution.attempts_count==0 and .invocation.oracle_args==[] and .trust.composer_preview.role=="readme"' "$record"

    printf 'Current specification has moved on.\n' > SPECIFICATION.md
    unset APR_TEST_PREVIEW
    bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ $(wc -l < "$APR_TRIM_CAPTURE/producers") -eq 1 ]]
    record=".apr/runs/default/${reference##*:}/terminal.meta.json"
    export APR_TRIM_BLOCK=1
    bash "$APR_SCRIPT" robot replay "$record" --compact > "$TEST_DIR/replay"
    jq -e '.ok and (.data.files|length)==2' "$TEST_DIR/replay"
    bash "$APR_SCRIPT" robot bundle "$reference" --compact > "$TEST_DIR/bundle"
    jq -e '.ok and .data.input_snapshot=="complete"' "$TEST_DIR/bundle"
    directory=$(jq -r .data.path "$TEST_DIR/bundle")
    printf 'Original specification bytes.\n' | cmp - "$directory/documents/spec"
    jq -e '.composer_preview.reason=="file_section" and .execution.attempts_count==0' "$directory/result.meta.json"

    retained=$(jq -r '.data.files[]|select(.role=="spec")|.snapshot_path' "$TEST_DIR/replay")
    chmod u+w "$retained"
    printf 'Altered retained specification.\n' > "$retained"
    capture_streams bash "$APR_SCRIPT" robot replay "$record" --compact
    [[ "$CAPTURED_STATUS" != 0 && $(wc -l < "$APR_TRIM_CAPTURE/producers") -eq 1 ]]
}

trim_document() {
    head -c "$2" /dev/zero | LC_ALL=C tr '\000' "$3" > "$1"
}

trim_template() {
    cat > .apr/workflows/default.yaml <<'EOF'
name: default
documents:
  readme: README.md
  spec: SPECIFICATION.md
  implementation: IMPLEMENTATION.md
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

trim_attachment_fixture() {
    trim_document README.md 50000 r
    trim_document SPECIFICATION.md 6000 s
    trim_template <<'EOF'
INSTRUCTION_BEGIN
Review the selected documents. Preserve these review instructions completely.
INSTRUCTION_END
EOF
    cp README.md SPECIFICATION.md IMPLEMENTATION.md "$TEST_DIR/originals/"
    cp .apr/workflows/default.yaml "$TEST_DIR/originals/workflow.yaml"
    export APR_SIZE_POLICY=auto-trim APR_MAX_BUNDLE_BYTES=24000
}

trim_hash() { sha256sum < "$1" | cut -d ' ' -f 1; }
trim_bytes() { LC_ALL=C wc -c < "$1" | tr -d '[:space:]'; }

trim_assert_sources_unchanged() {
    cmp README.md "$TEST_DIR/originals/README.md"
    cmp SPECIFICATION.md "$TEST_DIR/originals/SPECIFICATION.md"
    cmp IMPLEMENTATION.md "$TEST_DIR/originals/IMPLEMENTATION.md"
    cmp .apr/workflows/default.yaml "$TEST_DIR/originals/workflow.yaml"
}

# Independently hash/count every byte read by the fake provider and compare it
# to the public sent manifest, without using APR's metadata helper functions.
trim_assert_captured_manifest() {
    local json="$1" selector="$2" directory="$3" row path
    while IFS= read -r row; do
        path="$directory/$(jq -r .basename <<< "$row")"
        [[ -f "$path" ]]
        jq -ne --argjson row "$row" --arg digest "$(trim_hash "$path")" --argjson bytes "$(trim_bytes "$path")" \
            '$row.sha256==$digest and $row.bytes==$bytes'
    done < <(jq -c "$selector | .files[] | select(.included)" "$json")
}

trim_wait_for_terminal() {
    local round="$1" attempt
    for ((attempt=0;attempt<150;attempt++)); do
        if [[ -f ".apr/rounds/default/round_$round.meta.json" ]] &&
            jq -e '.state=="finished" or .state=="failed"' ".apr/rounds/default/round_$round.meta.json" >/dev/null; then
            return 0
        fi
        sleep 0.1
    done
    return 1
}

@test "size policies: strict refuses, warn-only sends untouched content, and an unknown policy never launches" {
    trim_attachment_fixture
    unset APR_SIZE_POLICY
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_TRIM_CAPTURE/invocations" ]]
    jq -e '.ok==false and .code=="validation_failed"' <<< "$CAPTURED_STDOUT"
    capture_streams env APR_SIZE_POLICY=automatic bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_TRIM_CAPTURE/invocations" ]]
    jq -e '.ok==false and .code=="config_error"' <<< "$CAPTURED_STDOUT"
    export APR_SIZE_POLICY=warn-only
    capture_streams bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.size_policy.mode=="warn-only" and
        .data.bundle_budget.total_bytes>.data.bundle_budget.max_bytes and
        (.data.warnings|length)>0 and all(.data.manifest.files[];.trim==null)' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_TRIM_CAPTURE/producers") -eq 1 ]]
    cmp README.md "$APR_TRIM_CAPTURE/run/README.md"
    cmp SPECIFICATION.md "$APR_TRIM_CAPTURE/run/SPECIFICATION.md"
    jq -e '.state=="finished" and .inputs.size_policy.mode=="warn-only" and
        all(.inputs.manifest.files[];.trim==null)' .apr/rounds/default/round_1.meta.json
    trim_assert_sources_unchanged
}

@test "auto trim: fitting documents stay byte-identical and no-lint cannot silently bypass the selected policy" {
    trim_attachment_fixture
    export APR_MAX_BUNDLE_BYTES=100000
    capture_streams bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.size_policy.mode=="auto-trim" and
        .data.manifest==.data.size_policy.source_manifest and
        all(.data.manifest.files[];.trim==null)' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    cmp README.md "$APR_TRIM_CAPTURE/run/README.md"
    cmp SPECIFICATION.md "$APR_TRIM_CAPTURE/run/SPECIFICATION.md"
    cp "$APR_TRIM_CAPTURE/invocations" "$TEST_DIR/calls-before-bypass"
    capture_streams bash "$APR_SCRIPT" run 2 --no-lint --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    cmp "$APR_TRIM_CAPTURE/invocations" "$TEST_DIR/calls-before-bypass"
    [[ $(wc -l < "$APR_TRIM_CAPTURE/producers") -eq 1 ]]
    trim_assert_sources_unchanged
}

@test "auto trim: previews are deterministic, account for every sent byte, and preserve source files" {
    trim_attachment_fixture
    capture_streams bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    printf '%s\n' "$CAPTURED_STDOUT" > "$TEST_DIR/first-preview.json"
    capture_streams bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    printf '%s\n' "$CAPTURED_STDOUT" > "$TEST_DIR/second-preview.json"
    cmp <(jq -S .data "$TEST_DIR/first-preview.json") <(jq -S .data "$TEST_DIR/second-preview.json")
    local prompt_bytes original_sha
    prompt_bytes=$(jq -j .data.prompt "$TEST_DIR/first-preview.json" | LC_ALL=C wc -c | tr -d '[:space:]')
    original_sha=$(trim_hash README.md)
    jq -e --argjson prompt "$prompt_bytes" --arg original "$original_sha" '
        .data as $data | .ok and $data.prompt_bytes==$prompt and
        $data.prompt_bytes<=$data.max_prompt_bytes and
        $data.bundle_budget.total_bytes<=$data.bundle_budget.max_bytes and
        $data.bundle_budget.attachment_bytes==([$data.manifest.files[]|select(.included)|.bytes]|add) and
        $data.bundle_budget.total_bytes==($prompt+$data.bundle_budget.attachment_bytes+$data.bundle_budget.framing_reserve_bytes) and
        any($data.manifest.files[];.role=="readme" and .trim.policy=="auto-trim" and
            .trim.original_bytes==50000 and .trim.original_sha256==$original and
            .bytes==(.trim.kept_bytes+.trim.marker_bytes) and .trim.kept_bytes<50000) and
        ($data.prompt|contains("INSTRUCTION_BEGIN") and contains("INSTRUCTION_END"))
    ' "$TEST_DIR/first-preview.json"
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --slurpfile preview "$TEST_DIR/first-preview.json" '
        .valid and .resolved.manifest==$preview[0].data.manifest and
        .resolved.size_policy==$preview[0].data.size_policy and
        .resolved.prompt_hash==$preview[0].data.prompt_hash
    ' <<< "$CAPTURED_STDOUT"
    trim_assert_sources_unchanged
    [[ ! -e "$APR_TRIM_CAPTURE/invocations" && ! -e "$APR_TRIM_CAPTURE/network" ]]
}

@test "auto trim: optional implementation is reduced before specification and README" {
    trim_document README.md 12000 r
    trim_document SPECIFICATION.md 12000 s
    trim_document IMPLEMENTATION.md 40000 i
    trim_template <<'EOF'
Preserve these instructions and review the selected documents in their declared roles.
EOF
    export APR_SIZE_POLICY=auto-trim APR_MAX_BUNDLE_BYTES=42000
    capture_streams bash "$APR_SCRIPT" robot render 1 --include-impl --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.include_impl_effective and
        any(.data.manifest.files[];.role=="implementation" and .trim.kept_bytes>0 and .trim.kept_bytes<40000) and
        all(.data.manifest.files[]|select(.role=="readme" or .role=="spec");.trim==null and .bytes==12000)
    ' <<< "$CAPTURED_STDOUT"
    capture_streams env APR_MAX_BUNDLE_BYTES=20000 bash "$APR_SCRIPT" robot render 1 --include-impl --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.bundle_budget.total_bytes<=20000 and
        all(.data.manifest.files[]|select(.role=="implementation" or .role=="spec");.trim.kept_bytes==0) and
        any(.data.manifest.files[];.role=="readme" and .trim.kept_bytes>0 and .trim.kept_bytes<12000)
    ' <<< "$CAPTURED_STDOUT"
    [[ $(trim_bytes README.md) -eq 12000 && $(trim_bytes SPECIFICATION.md) -eq 12000 && $(trim_bytes IMPLEMENTATION.md) -eq 40000 ]]
    [[ ! -e "$APR_TRIM_CAPTURE/invocations" ]]
}

@test "auto trim: repeated FILE and selected SHA/SIZE directives describe the exact transformed attachment" {
    trim_document README.md 50000 r
    trim_template <<'EOF'
INSTRUCTION_BEGIN
FIRST-BEGIN
[[APR:FILE README.md]]
FIRST-END
SECOND-BEGIN
[[APR:FILE README.md]]
SECOND-END
Digest: [[APR:SHA README.md]]
Bytes: [[APR:SIZE README.md]]
INSTRUCTION_END
EOF
    export APR_SIZE_POLICY=auto-trim APR_MAX_PROMPT_BYTES=16000 APR_MAX_BUNDLE_BYTES=40000
    bash "$APR_SCRIPT" robot render 1 --compact > "$TEST_DIR/preview.json"
    jq -e '.ok and .data.prompt_bytes<=16000 and .data.bundle_budget.total_bytes<=40000' "$TEST_DIR/preview.json"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local sent_sha sent_bytes
    sent_sha=$(trim_hash "$APR_TRIM_CAPTURE/run/README.md")
    sent_bytes=$(trim_bytes "$APR_TRIM_CAPTURE/run/README.md")
    jq -e --rawfile sent "$APR_TRIM_CAPTURE/run/README.md" --arg hash "$sent_sha" --arg bytes "$sent_bytes" '
        .data.prompt as $prompt |
        ($prompt|contains("FIRST-BEGIN\n"+$sent+"\nFIRST-END")) and
        ($prompt|contains("SECOND-BEGIN\n"+$sent+"\nSECOND-END")) and
        ($prompt|contains("Digest: "+$hash)) and ($prompt|contains("Bytes: "+$bytes)) and
        ($prompt|contains("INSTRUCTION_BEGIN") and contains("INSTRUCTION_END"))
    ' "$TEST_DIR/preview.json"
    cmp <(jq -j .data.prompt "$TEST_DIR/preview.json") "$APR_TRIM_CAPTURE/run/prompt"
    trim_assert_captured_manifest "$TEST_DIR/preview.json" .data.manifest "$APR_TRIM_CAPTURE/run"
}

@test "auto trim: UTF-8 prefixes end at complete characters and markers are counted as sent bytes" {
    local line
    for ((line=0;line<5000;line++)); do printf 'Caf\303\251 \360\237\214\215\n'; done > README.md
    trim_template <<'EOF'
Review the attached multilingual document without changing these instructions.
EOF
    export APR_SIZE_POLICY=auto-trim APR_MAX_BUNDLE_BYTES=16001
    bash "$APR_SCRIPT" robot render 1 --compact > "$TEST_DIR/preview.json"
    jq -e '.ok and any(.data.manifest.files[];.role=="readme" and .trim.kept_bytes>0 and .trim.marker_bytes>0)' "$TEST_DIR/preview.json"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local kept
    kept=$(jq -r '.data.manifest.files[]|select(.role=="readme")|.trim.kept_bytes' "$TEST_DIR/preview.json")
    cmp <(head -c "$kept" README.md) <(head -c "$kept" "$APR_TRIM_CAPTURE/run/README.md")
    [[ $(base64 < "$APR_TRIM_CAPTURE/run/README.md" | tr -d '\r\n') == "$(jq -Rrs '@base64' "$APR_TRIM_CAPTURE/run/README.md")" ]]
    [[ $(cat "$APR_TRIM_CAPTURE/run/README.md") == *TRUNCATED* ]]
    trim_assert_captured_manifest "$TEST_DIR/preview.json" .data.manifest "$APR_TRIM_CAPTURE/run"
    jq -e '.validation.bundle_budget.total_bytes<=16001' .apr/rounds/default/round_1.meta.json
}

@test "auto trim: immutable instructions and unselected FILE content can make a budget impossible before provider discovery" {
    trim_attachment_fixture
    capture_streams env APR_MAX_PROMPT_BYTES=100 bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="validation_failed"' <<< "$CAPTURED_STDOUT"
    trim_document docs/unselected.md 50000 u
    trim_template <<'EOF'
Do not silently shorten this unselected supporting file:
[[APR:FILE docs/unselected.md]]
EOF
    capture_streams env APR_MAX_PROMPT_BYTES=20000 bash "$APR_SCRIPT" robot run 2 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="validation_failed"' <<< "$CAPTURED_STDOUT"
    [[ $(trim_bytes docs/unselected.md) -eq 50000 && $(trim_bytes README.md) -eq 50000 ]]
    [[ ! -e "$APR_TRIM_CAPTURE/invocations" && ! -e "$APR_TRIM_CAPTURE/producers" ]]
}

@test "auto trim: an explicit EXCERPT keeps its authored original-byte selection" {
    trim_document README.md 50000 r
    trim_template <<'EOF'
EXCERPT-BEGIN
[[APR:EXCERPT README.md 12000]]
EXCERPT-END
EOF
    export APR_SIZE_POLICY=auto-trim APR_MAX_BUNDLE_BYTES=24000
    bash "$APR_SCRIPT" robot render 1 --compact > "$TEST_DIR/preview.json"
    head -c 12000 README.md > "$TEST_DIR/original-excerpt"
    jq -e --rawfile excerpt "$TEST_DIR/original-excerpt" '
        .ok and .data.bundle_budget.total_bytes<=24000 and
        (.data.prompt|contains("EXCERPT-BEGIN\n"+$excerpt+"\nEXCERPT-END")) and
        any(.data.manifest.files[];.role=="readme" and .trim.kept_bytes<12000)
    ' "$TEST_DIR/preview.json"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    cmp <(jq -j .data.prompt "$TEST_DIR/preview.json") "$APR_TRIM_CAPTURE/run/prompt"
    jq -e 'any(.inputs.template_expansion.directives[];.directive=="EXCERPT" and .emitted_bytes==12000 and .source_bytes==50000)' \
        .apr/rounds/default/round_1.meta.json
}

@test "auto trim: producer, retained replay, ledger and execution analytics agree on original and sent provenance" {
    trim_attachment_fixture
    bash "$APR_SCRIPT" robot render 1 --compact > "$TEST_DIR/preview.json"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local record=.apr/rounds/default/round_1.meta.json
    jq -e --slurpfile preview "$TEST_DIR/preview.json" '
        .state=="finished" and .inputs.manifest==$preview[0].data.manifest and
        .inputs.size_policy==$preview[0].data.size_policy and
        .inputs.prompt_hash==$preview[0].data.prompt_hash and
        .validation.bundle_budget==$preview[0].data.bundle_budget
    ' "$record"
    capture_streams bash "$APR_SCRIPT" replay 1 --json --include-bytes
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    printf '%s\n' "$CAPTURED_STDOUT" > "$TEST_DIR/replay.json"
    jq -e --slurpfile ledger "$record" '.manifest==$ledger[0].inputs.manifest and .size_policy==$ledger[0].inputs.size_policy' "$TEST_DIR/replay.json"
    jq -r .prompt.base64 "$TEST_DIR/replay.json" | base64 --decode > "$TEST_DIR/replayed-prompt"
    cmp "$APR_TRIM_CAPTURE/run/prompt" "$TEST_DIR/replayed-prompt"
    local role basename
    for role in readme spec; do
        basename=$(jq -r --arg role "$role" '.files[]|select(.role==$role)|.basename' "$TEST_DIR/replay.json")
        jq -r --arg role "$role" '.files[]|select(.role==$role)|.base64' "$TEST_DIR/replay.json" | base64 --decode > "$TEST_DIR/replayed-$role"
        cmp "$APR_TRIM_CAPTURE/run/$basename" "$TEST_DIR/replayed-$role"
    done
    trim_assert_captured_manifest "$record" .inputs.manifest "$APR_TRIM_CAPTURE/run"
    capture_streams bash "$APR_SCRIPT" stats --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --slurpfile preview "$TEST_DIR/preview.json" '
        any(..|objects;.size_policy?==$preview[0].data.size_policy)
    ' <<< "$CAPTURED_STDOUT"
    trim_assert_sources_unchanged
    [[ $(wc -l < "$APR_TRIM_CAPTURE/producers") -eq 1 && ! -e "$APR_TRIM_CAPTURE/network" ]]
}

@test "auto trim: changing only a discarded source byte before capture refuses the producer" {
    trim_attachment_fixture
    export APR_TRIM_MUTATE_FILE="$TEST_PROJECT/README.md"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ -e "$APR_TRIM_CAPTURE/mutated" && "$CAPTURED_STATUS" -eq 4 ]]
    [[ $(trim_bytes README.md) -eq 50000 && ! -e "$APR_TRIM_CAPTURE/producers" ]]
    [[ $(trim_hash README.md) != "$(trim_hash "$TEST_DIR/originals/README.md")" ]]
    jq -e '.state=="failed" and .outcome.code=="attachment_mismatch" and .execution.attempts_count==0' \
        .apr/rounds/default/round_1.meta.json
}

@test "auto trim: offline resume reuses exact inputs but rejects a changed discarded tail without another launch" {
    trim_attachment_fixture
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    cp "$APR_TRIM_CAPTURE/invocations" "$TEST_DIR/original-calls"
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/original-ledger"
    cp .apr/rounds/default/round_1.md "$TEST_DIR/original-answer"
    export APR_TRIM_BLOCK=1 APR_CHECK_UPDATES=1
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.reused' <<< "$CAPTURED_STDOUT"
    printf 'z' | dd of=README.md bs=1 seek=49999 conv=notrunc 2>/dev/null
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" replay 1 --json --include-bytes
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -r '.files[]|select(.role=="readme")|.base64' <<< "$CAPTURED_STDOUT" | base64 --decode > "$TEST_DIR/replayed-after-source-change"
    cmp "$APR_TRIM_CAPTURE/run/README.md" "$TEST_DIR/replayed-after-source-change"
    cmp "$APR_TRIM_CAPTURE/invocations" "$TEST_DIR/original-calls"
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/original-ledger"
    cmp .apr/rounds/default/round_1.md "$TEST_DIR/original-answer"
    [[ $(wc -l < "$APR_TRIM_CAPTURE/producers") -eq 1 && ! -e "$APR_TRIM_CAPTURE/network" ]]
}

@test "auto trim: ACK requests bind transformed hashes and byte counts" {
    trim_attachment_fixture
    export APR_REQUIRE_ACK=1
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local record=.apr/rounds/default/round_1.meta.json sent_sha sent_bytes original_sha
    sent_sha=$(trim_hash "$APR_TRIM_CAPTURE/run/README.md")
    original_sha=$(trim_hash README.md)
    sent_bytes=$(trim_bytes "$APR_TRIM_CAPTURE/run/README.md")
    [[ "$sent_sha" != "$original_sha" ]]
    awk '/^ACK$/ {inside=1} inside {print} /^END_ACK$/ {inside=0}' "$APR_TRIM_CAPTURE/run/prompt" > "$TEST_DIR/requested-ack"
    grep -F -- "- readme sha256=$sent_sha bytes=$sent_bytes" "$TEST_DIR/requested-ack"
    run grep -F "$original_sha" "$TEST_DIR/requested-ack"
    [[ "$status" -eq 1 ]]
    jq -e '.inputs.ack_requested and .trust.ack.ack_present and .trust.ack.ack_complete and .trust.ack.ack_matches_manifest' "$record"
}

@test "auto trim: human render and copy consume transformed snapshot paths with the previewed prompt" {
    trim_attachment_fixture
    bash "$APR_SCRIPT" robot render 1 --compact > "$TEST_DIR/preview.json"
    capture_streams bash "$APR_SCRIPT" run 1 --render --copy
    [[ "$CAPTURED_STATUS" -eq 0 && ! -e "$APR_TRIM_CAPTURE/producers" ]]
    [[ $(cat "$APR_TRIM_CAPTURE/render/copy") == true ]]
    cmp <(jq -j .data.prompt "$TEST_DIR/preview.json") "$APR_TRIM_CAPTURE/render/prompt"
    trim_assert_captured_manifest "$TEST_DIR/preview.json" .data.manifest "$APR_TRIM_CAPTURE/render"
    local path
    while IFS= read -r path; do
        [[ "$path" != README.md && "$path" != SPECIFICATION.md &&
           "$path" != "$TEST_PROJECT/README.md" && "$path" != "$TEST_PROJECT/SPECIFICATION.md" ]]
    done < "$APR_TRIM_CAPTURE/render/paths"
    [[ $(cat "$APR_TRIM_CAPTURE/render/README.md") == *TRUNCATED* ]]
    trim_assert_sources_unchanged
    [[ ! -e .apr/rounds/default/round_1.meta.json ]]
}

@test "Oracle receives literal paths for pattern-like names in render, run and replay" {
    local source='docs/plan [v2].md' decoy='docs/plan v.md'
    printf 'Intended selection with enough useful bytes.\n%.0s' {1..8} > "$source"
    printf 'Wrong selection matching the file pattern.\n' > "$decoy"
    sed 's|spec: SPECIFICATION.md|spec: "docs/plan [v2].md"|' .apr/workflows/default.yaml > "$TEST_DIR/selected.yaml"
    cp "$TEST_DIR/selected.yaml" .apr/workflows/default.yaml
    local mode argument
    for mode in render run; do
        if [[ "$mode" == render ]]; then
            bash "$APR_SCRIPT" run 1 --render > "$TEST_DIR/render.out"
        else
            bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
        fi
        argument=$(tail -n 1 "$APR_TRIM_CAPTURE/$mode/paths")
        # A bracket expression selects the decoy on the original path and
        # selects nothing inside the old private snapshot directory.
        [[ "$argument" != *'['* && -f "$argument" ]]
        cmp "$argument" "$source"
        cmp "$source" "$APR_TRIM_CAPTURE/$mode/${argument##*/}"
    done
    bash "$APR_SCRIPT" robot replay 1 --include-bytes --compact > "$TEST_DIR/replayed.json"
    jq -e --arg path "$source" '.data.files[]|select(.role=="spec")|
        .basename=="plan [v2].md" and .source_path==$path' "$TEST_DIR/replayed.json"
    jq -jr '.data.files[]|select(.role=="spec")|.base64' "$TEST_DIR/replayed.json" |
        base64 --decode | cmp - "$source"
}

@test "auto trim: detached robot and queued reviews retain the same transformed input policy" {
    trim_attachment_fixture
    bash "$APR_SCRIPT" robot render 1 --compact > "$TEST_DIR/preview.json"
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    trim_wait_for_terminal 1
    jq -e '.state=="finished" and .inputs.size_policy.mode=="auto-trim" and .execution.attempts_count==1' \
        .apr/rounds/default/round_1.meta.json
    trim_assert_captured_manifest "$TEST_DIR/preview.json" .data.manifest "$APR_TRIM_CAPTURE/run"
    capture_streams bash "$APR_SCRIPT" robot queue add 2 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    if [[ "$CAPTURED_STATUS" -ne 0 ]]; then
        printf 'Queue stdout:\n%s\nQueue stderr:\n%s\n' "$CAPTURED_STDOUT" "$CAPTURED_STDERR" >&2
        if [[ -f .apr/rounds/default/round_2.meta.json ]]; then
            jq '{state,outcome,validation,execution}' .apr/rounds/default/round_2.meta.json >&2
        fi
    fi
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.counts.done==1 and .data.counts.failed==0' <<< "$CAPTURED_STDOUT"
    jq -e --slurpfile preview "$TEST_DIR/preview.json" '.state=="finished" and
        .inputs.manifest==$preview[0].data.manifest and .inputs.size_policy==$preview[0].data.size_policy and
        .execution.attempts_count==1' .apr/rounds/default/round_2.meta.json
    trim_assert_captured_manifest "$TEST_DIR/preview.json" .data.manifest "$APR_TRIM_CAPTURE/run"
    [[ $(wc -l < "$APR_TRIM_CAPTURE/producers") -eq 2 ]]
    trim_assert_sources_unchanged
}

@test "auto trim: aliases can remain untouched but cannot acquire conflicting transformed role content" {
    trim_document README.md 50000 r
    ln README.md docs/shared-spec.md
    cat > .apr/workflows/shared.yaml <<'EOF'
readme: README.md
spec: docs/shared-spec.md
model: "5.2 Thinking"
thinking_time: heavy
output_dir: .apr/rounds/shared
template: |
  Review the selected source material.
EOF
    export APR_SIZE_POLICY=auto-trim
    capture_streams env APR_MAX_BUNDLE_BYTES=200000 bash "$APR_SCRIPT" robot render 1 -w shared --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and all(.data.manifest.files[];.trim==null)' <<< "$CAPTURED_STDOUT"
    capture_streams env APR_MAX_BUNDLE_BYTES=24000 bash "$APR_SCRIPT" robot run 1 -w shared --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false' <<< "$CAPTURED_STDOUT"
    [[ README.md -ef docs/shared-spec.md && $(trim_bytes README.md) -eq 50000 ]]
    [[ ! -e "$APR_TRIM_CAPTURE/invocations" && ! -e "$APR_TRIM_CAPTURE/producers" ]]
}
