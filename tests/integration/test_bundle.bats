#!/usr/bin/env bats
# Public CLI diagnostics: exact retained inputs, private publication, honest
# partial evidence, and no provider/network work while exporting a run.
load '../helpers/test_helper.bash'

setup() {
    setup_test_environment
    setup_test_workflow default
    cd "$TEST_PROJECT" || return
    export APR_NO_NPX=1 APR_MAX_RETRIES=1 APR_INITIAL_BACKOFF=0 APR_RECOVERY_WAIT_SECS=0 APR_BUSY_WAIT_SECONDS=0
    unset APR_BUNDLE_ON_FAIL
    mkdir -p "$TEST_DIR/bin" "$TEST_DIR/capture"
    export APR_BUNDLE_CAPTURE="$TEST_DIR/capture" APR_BUNDLE_TEST_MODE=success
    printf '\000\377Original README with binary prefix and trailing newlines.\n%.0s' {1..8} > README.md
    cp README.md "$TEST_DIR/original-readme"
    cp SPECIFICATION.md "$TEST_DIR/original-spec"
    cat >> .apr/workflows/default.yaml <<'EOF'
remote_token: PRIVATE_CONFIGURATION_SECRET
credentials:
  api_key: PRIVATE_CONFIGURATION_SECRET
EOF
    cat > "$TEST_DIR/bin/oracle" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "${1:-}" >> "$APR_BUNDLE_CAPTURE/invocations"
case "${1:-}" in
    --version) printf 'oracle 1.0.0\n'; exit 0 ;;
    --help) printf '%s\n' '--notify --browser-attachments --write-output --browser-thinking-time'; exit 0 ;;
    status) exit 0 ;;
    session) exit 19 ;;
esac
for argument in "$@"; do [[ "$argument" != --render ]] || exit 0; done
printf 'producer\n' >> "$APR_BUNDLE_CAPTURE/producers"
output=''
while [[ "$#" -gt 0 ]]; do
    case "$1" in
        --write-output) output="$2"; shift ;;
        --file) cat "$2" > "$APR_BUNDLE_CAPTURE/${2##*/}"; shift ;;
        -p) printf '%s' "$2" > "$APR_BUNDLE_CAPTURE/prompt"; shift ;;
    esac
    shift
done
[[ -n "$output" ]] || exit 93
if [[ "$APR_BUNDLE_TEST_MODE" == fail ]]; then
    printf 'Review incomplete.\n' > "$output"
    printf '%s\n' 'Provider connection failed.' \
        "accounting detail: $(printf 'github_pat_%082d' 29)" \
        "accounting detail: $(printf 'AKIA%016d' 29)" \
        'Authorization: Bearer PRIVATE_BEARER_SECRET' \
        '--remote-token PRIVATE_ORIGINAL_TOKEN' \
        'cookie: PRIVATE_COOKIE_SECRET' \
        '-----BEGIN PRIVATE KEY-----' 'PRIVATE_KEY_CONTENT' '-----END PRIVATE KEY-----' \
        'The provider exited with diagnostic code 7.' >&2
    exit 7
fi
for ((line=0;line<100;line++)); do printf 'Useful review recommendation %s with enough context for successful publication.\n' "$line"; done > "$output"
printf 'Provider completed the review.\n' >&2
EOF
    cat > "$TEST_DIR/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf 'network\n' >> "$APR_BUNDLE_CAPTURE/network"
exit 94
EOF
    chmod +x "$TEST_DIR/bin/oracle" "$TEST_DIR/bin/curl"
    export PATH="$TEST_DIR/bin:$PATH"
}

teardown() { teardown_test_environment; }

bundle_run() {
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry "$@"
    [[ "$CAPTURED_STATUS" -eq 0 ]]
}

bundle_reference() { jq -r '"run:"+.workflow+":"+.run_id' .apr/rounds/default/round_1.meta.json; }

@test "bundle: exact prompt and binary documents export offline after live files disappear" {
    bundle_run -i
    local reference count path
    reference=$(bundle_reference); count=$(wc -l < "$APR_BUNDLE_CAPTURE/invocations")
    mkdir "$TEST_DIR/live-sources"
    mv README.md SPECIFICATION.md IMPLEMENTATION.md "$TEST_DIR/live-sources/"
    mv .apr/workflows "$TEST_DIR/live-sources/workflows"
    export APR_CHECK_UPDATES=1
    capture_streams bash "$APR_SCRIPT" robot bundle "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_BUNDLE_CAPTURE/invocations") -eq "$count" &&
        ! -e "$APR_BUNDLE_CAPTURE/network" ]]
    jq -e '.ok and .data.private and (.data.reused|not) and .data.input_snapshot=="complete" and .data.file_count==15' <<< "$CAPTURED_STDOUT"
    path=$(jq -r .data.path <<< "$CAPTURED_STDOUT")
    cmp "$TEST_DIR/original-readme" "$path/documents/readme"
    cmp "$TEST_DIR/original-spec" "$path/documents/spec"
    cmp "$APR_BUNDLE_CAPTURE/prompt" "$path/prompt.txt"
    jq -e '.model=="5.2 Thinking" and .readme=="README.md"' "$path/config.resolved.json"
    jq -e '.inputs.status=="complete" and .outcome.ok' "$path/ledger.meta.json"
    run grep -R -F PRIVATE_CONFIGURATION_SECRET "$path"
    [[ "$status" -eq 1 ]]
    [[ $(stat -c %a "$path") == 700 && $(stat -c %a "$path/prompt.txt") == 400 ]]
}

@test "bundle: native failure and useful stderr remain while credential lines are redacted" {
    export APR_BUNDLE_TEST_MODE=fail
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 7 ]]
    local reference path count
    reference=$(bundle_reference); count=$(wc -l < "$APR_BUNDLE_CAPTURE/invocations")
    capture_streams bash "$APR_SCRIPT" bundle "$reference" --json
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_BUNDLE_CAPTURE/invocations") -eq "$count" ]]
    path=$(jq -r .path <<< "$CAPTURED_STDOUT")
    jq -e '.outcome.ok==false and .outcome.oracle_exit_code==7 and .state=="failed"' "$path/result.meta.json"
    grep -q 'diagnostic code 7' "$path/stderr.log"
    grep -q 'redacted credential-bearing diagnostic' "$path/stderr.log"
    grep -q 'redacted private key block' "$path/stderr.log"
    run grep -F -e "$(printf 'github_pat_%082d' 29)" -e "$(printf 'AKIA%016d' 29)" "$path/stderr.log"
    [[ "$status" -eq 1 ]]
    run grep -R -E 'PRIVATE_(BEARER_SECRET|ORIGINAL_TOKEN|COOKIE_SECRET|KEY_CONTENT|CONFIGURATION_SECRET)' "$path"
    [[ "$status" -eq 1 ]]
    jq -e '(.sources|length)>0 and .stdout=="not separately captured" and all(.sources[];.transformed and .included)' "$path/logs.meta.json"
}

@test "bundle: repeated export verifies and reuses the same immutable snapshot" {
    bundle_run
    local reference path digest
    reference=$(bundle_reference)
    capture_streams bash "$APR_SCRIPT" bundle "$reference" --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    path=$(jq -r .path <<< "$CAPTURED_STDOUT")
    digest=$(sha256sum "$path/bundle.json")
    capture_streams bash "$APR_SCRIPT" robot bundle "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(jq -r .data.path <<< "$CAPTURED_STDOUT") == "$path" ]]
    jq -e '.ok and .data.reused' <<< "$CAPTURED_STDOUT"
    [[ $(sha256sum "$path/bundle.json") == "$digest" && $(wc -l < "$APR_BUNDLE_CAPTURE/producers") -eq 1 ]]
}

@test "bundle: tampered published payload is refused without replacing evidence" {
    bundle_run
    local reference path
    reference=$(bundle_reference)
    capture_streams bash "$APR_SCRIPT" bundle "$reference" --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    path=$(jq -r .path <<< "$CAPTURED_STDOUT")
    chmod 600 "$path/prompt.txt"
    printf 'Changed bundle evidence.\n' > "$path/prompt.txt"
    capture_streams bash "$APR_SCRIPT" robot bundle "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="config_error"' <<< "$CAPTURED_STDOUT"
    grep -q 'Changed bundle evidence' "$path/prompt.txt"
    [[ $(wc -l < "$APR_BUNDLE_CAPTURE/producers") -eq 1 ]]
}

@test "bundle: extra unlisted files and symlinked export parents are refused" {
    bundle_run
    local reference path
    reference=$(bundle_reference)
    capture_streams bash "$APR_SCRIPT" bundle "$reference" --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    path=$(jq -r .path <<< "$CAPTURED_STDOUT")
    printf 'Do not silently include me.\n' > "$path/extra.txt"
    capture_streams bash "$APR_SCRIPT" robot bundle "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    mv .apr/bundles "$TEST_DIR/retained-bundles"
    mkdir "$TEST_DIR/outside"
    ln -s "$TEST_DIR/outside" .apr/bundles
    capture_streams bash "$APR_SCRIPT" robot bundle "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$TEST_DIR/outside/default" ]]
    [[ -f "$TEST_DIR/retained-bundles/default/${reference##*:}/${path##*/}/extra.txt" ]]
}

@test "bundle: corrupt retained inputs produce honest metadata without copying live sources" {
    bundle_run
    local reference run_id snapshot path
    reference=$(bundle_reference); run_id="${reference##*:}"
    snapshot=".apr/runs/default/$run_id/inputs/readme/README.md"
    chmod 600 "$snapshot"
    printf 'Tampered retained source.\n' > "$snapshot"
    capture_streams bash "$APR_SCRIPT" robot bundle "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.input_snapshot=="unverified"' <<< "$CAPTURED_STDOUT"
    path=$(jq -r .data.path <<< "$CAPTURED_STDOUT")
    [[ ! -e "$path/prompt.txt" && ! -e "$path/documents" ]]
    jq -e '.status=="unverified"' "$path/inputs.meta.json"
    cmp "$TEST_DIR/original-readme" README.md
    [[ $(wc -l < "$APR_BUNDLE_CAPTURE/producers") -eq 1 ]]
}

@test "bundle: failed pre-run validation exports metadata and no fabricated prompt" {
    sed 's/Please analyze and provide feedback./Review {{UNKNOWN}}./' .apr/workflows/default.yaml > "$TEST_DIR/bad-workflow.yaml"
    cp "$TEST_DIR/bad-workflow.yaml" .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    local reference path
    reference=$(bundle_reference)
    capture_streams bash "$APR_SCRIPT" robot bundle "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.input_snapshot=="unavailable"' <<< "$CAPTURED_STDOUT"
    path=$(jq -r .data.path <<< "$CAPTURED_STDOUT")
    [[ ! -e "$path/prompt.txt" && ! -e "$path/documents" && ! -e "$APR_BUNDLE_CAPTURE/producers" ]]
    jq -e '.outcome.ok==false and .inputs.status=="failed"' "$path/ledger.meta.json"
}

@test "bundle: historical generation exports its own original inputs after a forced rerun" {
    bundle_run
    local original path
    original=$(bundle_reference)
    printf 'Later revised README.\n' >> README.md
    bundle_run --force
    [[ $(bundle_reference) != "$original" ]]
    capture_streams bash "$APR_SCRIPT" robot bundle "$original" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_BUNDLE_CAPTURE/producers") -eq 2 ]]
    path=$(jq -r .data.path <<< "$CAPTURED_STDOUT")
    cmp "$TEST_DIR/original-readme" "$path/documents/readme"
    jq -e '.current==false and .terminal and .status=="completed"' "$path/result.meta.json"
}

@test "bundle: unknown run and malformed reference fail offline with stable error codes" {
    export APR_CHECK_UPDATES=1
    capture_streams bash "$APR_SCRIPT" robot bundle 'run:default:round_99.Missing' --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="config_error"' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot bundle 'run:../default:round_1.Bad' --compact
    [[ "$CAPTURED_STATUS" -eq 2 ]]
    jq -e '.ok==false and .code=="usage_error"' <<< "$CAPTURED_STDOUT"
    [[ ! -e .apr/bundles && ! -e "$APR_BUNDLE_CAPTURE/invocations" && ! -e "$APR_BUNDLE_CAPTURE/network" ]]
}

@test "bundle: opted-in failure capture preserves native exit and successful runs stay unchanged" {
    export APR_BUNDLE_ON_FAIL=1 APR_BUNDLE_TEST_MODE=fail
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 7 && "$CAPTURED_STDERR" == *"Private diagnostic bundle:"* ]]
    local reference snapshot
    reference=$(bundle_reference)
    snapshot=(.apr/bundles/default/"${reference##*:}"/*/bundle.json)
    [[ "${#snapshot[@]}" -eq 1 && -f "${snapshot[0]}" ]]
    jq -e '.record_state=="failed" and .input_snapshot=="complete"' "${snapshot[0]}"
    export APR_BUNDLE_TEST_MODE=success
    capture_streams bash "$APR_SCRIPT" run 2 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local success_id
    success_id=$(jq -r .run_id .apr/rounds/default/round_2.meta.json)
    [[ ! -e ".apr/bundles/default/$success_id" ]]
}

@test "bundle: automatic export failure cannot replace the original producer failure" {
    mkdir "$TEST_DIR/outside"
    ln -s "$TEST_DIR/outside" .apr/bundles
    export APR_BUNDLE_ON_FAIL=1 APR_BUNDLE_TEST_MODE=fail
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 7 && "$CAPTURED_STDERR" == *"Could not create a diagnostic bundle"* ]]
    [[ ! -e "$TEST_DIR/outside/default" ]]
    jq -e '.outcome.oracle_exit_code==7 and .state=="failed"' .apr/rounds/default/round_1.meta.json
}

@test "bundle: arbitrary run files and unsafe diagnostic symlinks are never copied" {
    bundle_run
    local reference run_id path
    reference=$(bundle_reference); run_id="${reference##*:}"
    printf 'PRIVATE_BROWSER_COOKIE_FILE\n' > ".apr/runs/default/$run_id/cookies.json"
    printf 'PRIVATE_EXTERNAL_LOG_FILE\n' > "$TEST_DIR/private.log"
    ln -s "$TEST_DIR/private.log" ".apr/runs/default/$run_id/apr-oracle-stderr.Link12"
    capture_streams bash "$APR_SCRIPT" robot bundle "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    path=$(jq -r .data.path <<< "$CAPTURED_STDOUT")
    run grep -R -E 'PRIVATE_BROWSER_COOKIE_FILE|PRIVATE_EXTERNAL_LOG_FILE' "$path"
    [[ "$status" -eq 1 ]]
    jq -e 'any(.sources[];.source=="apr-oracle-stderr.Link12" and (.included|not) and .reason=="unsafe_or_unreadable")' "$path/logs.meta.json"
}
