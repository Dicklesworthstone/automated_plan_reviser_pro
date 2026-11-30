#!/usr/bin/env bats
# Expensive reviews must be resumed only from proven matching local evidence.
load '../helpers/test_helper.bash'

setup() {
    setup_test_environment
    load_apr_functions
    cd "$TEST_PROJECT" || return
    setup_test_workflow default
    export APR_NO_NPX=1 APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=1
    export APR_RESUME_CALLS="$TEST_DIR/oracle-calls" APR_RESUME_REVIEWS="$TEST_DIR/reviews"
    export APR_RESUME_NETWORK="$TEST_DIR/network-calls" APR_RESUME_BLOCK=0
    mkdir -p "$TEST_DIR/provider-bin"
    cat > "$TEST_DIR/provider-bin/oracle" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$APR_RESUME_CALLS"
[[ "$APR_RESUME_BLOCK" != 1 ]] || exit 91
case "${1:-}" in
    --version) printf 'oracle 1.0.0\n'; exit 0 ;;
    --help) printf '%s\n' '--notify --browser-attachments --write-output --browser-thinking-time'; exit 0 ;;
    status) exit 0 ;;
esac
output=''
while [[ $# -gt 0 ]]; do
    if [[ "$1" == --write-output ]]; then output="$2"; shift; fi
    shift
done
[[ -n "$output" ]] || exit 92
printf 'review\n' >> "$APR_RESUME_REVIEWS"
for ((line=0;line<100;line++)); do printf 'A complete review with meaningful architecture and integration feedback.\n'; done > "$output"
EOF
    cat > "$TEST_DIR/provider-bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$APR_RESUME_NETWORK"
exit 93
EOF
    chmod +x "$TEST_DIR/provider-bin/oracle" "$TEST_DIR/provider-bin/curl"
    export PATH="$TEST_DIR/provider-bin:$PATH"
}

resume_completed_fixture() {
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    if [[ "$CAPTURED_STATUS" -ne 0 ]]; then
        printf 'Initial review failed (exit %s):\n%s\n' "$CAPTURED_STATUS" "$CAPTURED_STDERR" >&2
        return 1
    fi
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/original-ledger"
    cp .apr/rounds/default/round_1.md "$TEST_DIR/original-answer"
    cp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
    export APR_RESUME_BLOCK=1
}

@test "resume: human and robot reuse identical completed work offline without replacing provenance" {
    resume_completed_fixture
    export APR_CHECK_UPDATES=1
    capture_streams bash "$APR_SCRIPT" run 01 --resume
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *'Reused completed round 1'* ]]
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.status=="completed" and .data.reused and .data.execution.attempts_count==0 and .data.slug==null and .data.session_id==null and (.data.attach_target|startswith("run:default:round_1."))' <<< "$CAPTURED_STDOUT"
    [[ $(jq -r .data.run_id <<< "$CAPTURED_STDOUT") == "$(jq -r .run_id "$TEST_DIR/original-ledger")" ]]
    cmp "$TEST_DIR/original-ledger" .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/original-answer" .apr/rounds/default/round_1.md
    cmp "$TEST_DIR/original-calls" "$APR_RESUME_CALLS"
    [[ ! -e "$APR_RESUME_NETWORK" && $(wc -l < "$APR_RESUME_REVIEWS") -eq 1 ]]
}

@test "resume: default direct runs refuse occupied output before provider discovery and retain the successful record" {
    resume_completed_fixture
    capture_streams bash "$APR_SCRIPT" run 1 --wait
    [[ "$CAPTURED_STATUS" -eq 4 && "$CAPTURED_STDERR" == *'APR_ERROR_CODE=validation_failed'* ]]
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="validation_failed" and .data.kind=="output_exists"' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/original-ledger" .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/original-answer" .apr/rounds/default/round_1.md
    cmp "$TEST_DIR/original-calls" "$APR_RESUME_CALLS"
}

@test "resume: changed documents cannot reuse an older answer or launch a replacement" {
    resume_completed_fixture
    printf '\nA changed requirement needs a new architecture review.\n' >> SPECIFICATION.md
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.code=="validation_failed" and .data.kind=="resume_mismatch" and .data.reused==false' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/original-ledger" .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/original-answer" .apr/rounds/default/round_1.md
    cmp "$TEST_DIR/original-calls" "$APR_RESUME_CALLS"
}

@test "resume: changed prompt policy and tampered output are independently rejected offline" {
    resume_completed_fixture
    capture_streams env APR_REQUIRE_ACK=1 bash "$APR_SCRIPT" run 1 --resume
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    printf '\nUnexpected edited answer bytes.\n' >> .apr/rounds/default/round_1.md
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.data.kind=="resume_mismatch"' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/original-ledger" .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/original-calls" "$APR_RESUME_CALLS"
}

@test "resume: workflow changes and remote routing changes cannot silently reuse a review" {
    resume_completed_fixture
    capture_streams env ORACLE_REMOTE_HOST=other-host:9222 bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.data.kind=="resume_mismatch"' <<< "$CAPTURED_STDOUT"
    printf '\n# A distinct workflow revision.\n' >> .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" run 1 --resume
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    cmp "$TEST_DIR/original-ledger" .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/original-calls" "$APR_RESUME_CALLS"
}

@test "resume: active and unresolved started records return exact retained-run targets without duplicate work" {
    ledger_write_start default 1 apr-default-round-1 .apr/workflows/default.yaml .apr/rounds/default/round_1.md
    local id="$APR_LEDGER_RUN_ID" candidate
    cp "$APR_LEDGER_FILE" "$TEST_DIR/active-ledger"
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e --arg target "run:default:$id" '.code=="busy" and .data.busy and .data.attach_target==$target and .data.kind=="session_already_running"' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/active-ledger" "$APR_LEDGER_FILE"
    candidate="$TEST_DIR/stale-ledger"
    jq '.owner_pid=2147483647' "$APR_LEDGER_RECORD" > "$candidate"
    ledger_publish "$candidate"
    capture_streams bash "$APR_SCRIPT" robot run 1 --force --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e --arg target "run:default:$id" '.code=="busy" and .data.attach_target==$target and .data.kind=="run_unresolved"' <<< "$CAPTURED_STDOUT"
    cmp "$candidate" "$APR_LEDGER_FILE"
    [[ ! -e "$APR_RESUME_CALLS" && ! -e "$APR_RESUME_REVIEWS" ]]
}

@test "resume: stale unlocked PID metadata does not prevent a missing round from launching once" {
    mkdir -p .apr/.locks
    printf '2147483647\n' > .apr/.locks/default_round_1.lock
    capture_streams bash "$APR_SCRIPT" run 1 --resume --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_RESUME_REVIEWS") -eq 1 ]]
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_RESUME_REVIEWS") -eq 1 ]]
}

@test "resume: explicit robot force preserves the earlier answer and retains the new result" {
    resume_completed_fixture
    export APR_RESUME_BLOCK=0
    capture_streams bash "$APR_SCRIPT" robot run 1 --force --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local record output_file count
    record=$(jq -r .data.run_record_path <<< "$CAPTURED_STDOUT")
    output_file=$(jq -r .data.output_file <<< "$CAPTURED_STDOUT")
    for ((count=0;count<150;count++)); do [[ -s "$record" ]] && break; sleep 0.1; done
    jq -e '.state=="finished" and .outcome.ok' "$record"
    [[ "$output_file" != .apr/rounds/default/round_1.md && $(wc -l < "$APR_RESUME_REVIEWS") -eq 2 ]]
    validate_output_file "$output_file"
    cmp "$TEST_DIR/original-answer" .apr/rounds/default/round_1.md

    # The latest successful ledger names the forced answer, while the public
    # original remains intact. Resume and queue reuse must select that result.
    local forced_id
    forced_id=$(jq -r .run_id "$record")
    cp "$record" "$TEST_DIR/forced-ledger"
    cp "$APR_RESUME_CALLS" "$TEST_DIR/forced-calls"
    export APR_RESUME_BLOCK=1
    capture_streams bash "$APR_SCRIPT" run 1 --resume
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$forced_id" --arg output "$output_file" '.ok and .data.reused and .data.run_id==$id and .data.output_file==$output' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot queue add 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$forced_id" --arg output "$output_file" '.ok and .data.counts.done==1 and any(.data.entries[]; .run_id==$id and .output_path==$output)' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/forced-ledger" .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/forced-calls" "$APR_RESUME_CALLS"
    cmp "$TEST_DIR/original-answer" .apr/rounds/default/round_1.md
}

@test "resume: incompatible options and unrelated commands refuse before any review" {
    capture_streams bash "$APR_SCRIPT" run 1 --resume --force
    [[ "$CAPTURED_STATUS" -eq 2 ]]
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --no-lint --compact
    [[ "$CAPTURED_STATUS" -eq 2 ]]
    capture_streams bash "$APR_SCRIPT" run 1 --resume --dry-run
    [[ "$CAPTURED_STATUS" -eq 2 ]]
    capture_streams bash "$APR_SCRIPT" robot queue run --resume --compact
    [[ "$CAPTURED_STATUS" -eq 2 ]]
    [[ ! -e "$APR_RESUME_CALLS" && ! -d .apr/runs ]]
}

@test "resume: local validation failures preserve a completed ledger and allow later offline reuse" {
    resume_completed_fixture
    cp SPECIFICATION.md "$TEST_DIR/valid-specification"
    : > SPECIFICATION.md
    capture_streams bash "$APR_SCRIPT" run 1 --resume
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    cmp "$TEST_DIR/original-ledger" .apr/rounds/default/round_1.meta.json
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    cmp "$TEST_DIR/original-ledger" .apr/rounds/default/round_1.meta.json

    cp "$TEST_DIR/valid-specification" SPECIFICATION.md
    cp .apr/workflows/default.yaml "$TEST_DIR/valid-workflow"
    printf '\ntemplate: |\n  {{UNEXPANDED}}\n' >> .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" run 1 --resume
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    cmp "$TEST_DIR/original-ledger" .apr/rounds/default/round_1.meta.json
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    cmp "$TEST_DIR/original-ledger" .apr/rounds/default/round_1.meta.json

    cp "$TEST_DIR/valid-workflow" .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" run 1 --resume
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.reused' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/original-ledger" .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/original-answer" .apr/rounds/default/round_1.md
    cmp "$TEST_DIR/original-calls" "$APR_RESUME_CALLS"
}
