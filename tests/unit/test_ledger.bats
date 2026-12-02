#!/usr/bin/env bats
# Run provenance is a distinct runtime domain; these cases exercise real JSON
# and filesystem/CLI records, without model/browser/provider proof claims.
load '../helpers/test_helper.bash'

setup() {
    setup_test_environment
    load_apr_functions
    log_test_start "${BATS_TEST_NAME}"
    cd "$TEST_PROJECT" || return
}

teardown() {
    if [[ -n "${APR_CLI_RELEASE_FILE:-}" ]]; then
        touch "$APR_CLI_RELEASE_FILE" 2>/dev/null || true
    fi
    if [[ -n "${APR_CLI_HARVEST_RELEASE_FILE:-}" ]]; then
        touch "$APR_CLI_HARVEST_RELEASE_FILE" 2>/dev/null || true
    fi
    log_test_end "${BATS_TEST_NAME}" "$([[ ${status:-0} -eq 0 ]] && echo pass || echo fail)"
    teardown_test_environment
}

file_mode_octal() {
    stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

file_inode() {
    stat -c '%i' "$1" 2>/dev/null || stat -f '%i' "$1"
}

ledger_fixture() {
    jq -nc '{schema_version:"1.0.0",run_id:"run-unique",workflow:"default",round:1,
        slug:"apr-default-round-1",state:"started",started_at:"2026-10-13T04:00:00Z",
        finished_at:null,duration_ms:null,config:{path:".apr/workflows/default.yaml",sha256:null},
        inputs:{status:"pending",files:[],manifest:null,prompt_hash:null},
        invocation:{engine:"browser",model:null,thinking_time:null,remote_host:null,oracle_flags_used:[],oracle_args:[]},
        execution:{attempts_count:0,retries_count:0,busy_wait_count:0,busy_wait_total_ms:0,retry_reasons:[]},
        outcome:{ok:null,code:null,exit_code:null,oracle_exit_code:null,output_path:null}}'
}

ledger_complete_fixture() {
    ledger_fixture | jq -c --arg hash e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855 '
        .config.sha256=$hash | .inputs.status="complete" | .inputs.prompt_hash=$hash |
        .inputs.files=[{role:"readme",path:"README.md",basename:"README.md",bytes:0,sha256:$hash,included:true,inclusion_reason:"required",skip_reason:null},
            {role:"spec",path:"SPEC.md",basename:"SPEC.md",bytes:0,sha256:$hash,included:true,inclusion_reason:"required",skip_reason:null},
            {role:"implementation",path:"IMPL.md",basename:"IMPL.md",bytes:null,sha256:null,included:false,inclusion_reason:"optional",skip_reason:"not_requested"}] |
        .inputs.manifest={v:1,files:(.inputs.files | map(.reason=.inclusion_reason | del(.inclusion_reason)))} | .invocation.model="5.2 Thinking"'
}

@test "ledger schema: started partial and complete observations are valid" {
    ledger_fixture | ledger_validate
    ledger_complete_fixture | ledger_validate
}

@test "ledger schema: finished fixture has complete inputs and successful outcome" {
    ledger_complete_fixture | jq -c '.state="finished" | .finished_at="2026-10-13T04:00:01Z" | .duration_ms=1000 | .execution.attempts_count=1 | .outcome={ok:true,code:"ok",exit_code:0,oracle_exit_code:0,output_path:".apr/rounds/default/round_1.md"}' | ledger_validate
}

@test "ledger schema: failed early validation and native busy fixtures retain real status" {
    ledger_fixture | jq -c '.state="failed" | .inputs.status="failed" | .finished_at="2026-10-13T04:00:01Z" | .duration_ms=1000 | .outcome={ok:false,code:"validation_failed",exit_code:4,oracle_exit_code:null,output_path:null}' | ledger_validate
    ledger_complete_fixture | jq -c '.state="failed" | .finished_at="2026-10-13T04:00:01Z" | .duration_ms=1000 | .execution={attempts_count:2,retries_count:0,busy_wait_count:2,busy_wait_total_ms:1000,retry_reasons:[]} | .outcome={ok:false,code:"busy",exit_code:12,oracle_exit_code:7,output_path:null}' | ledger_validate
}

@test "ledger schema: canceled signal fixture and optional fields are valid" {
    ledger_fixture | jq -c '.state="canceled" | .finished_at="2026-10-13T04:00:01Z" | .duration_ms=1000 | .outcome={ok:false,code:"internal_error",exit_code:130,oracle_exit_code:null,output_path:null} | .interruption_reason="SIGINT" | .warnings=[] | .overrides=[]' | ledger_validate
}

@test "ledger schema: unsupported versions malformed JSON and missing identity reject" {
    run ledger_validate <<< '{'
    [[ "$status" -ne 0 ]]
    run bash -c 'source "$1"; ledger_validate' _ "$TEST_DIR/apr_functions.bash" <<< "$(ledger_fixture | jq '.schema_version="2.0.0"')"
    [[ "$status" -ne 0 ]]
    run ledger_validate <<< "$(ledger_fixture | jq 'del(.run_id)')"
    [[ "$status" -ne 0 ]]
}

@test "ledger schema: success cannot have partial inputs failed code or nonzero exit" {
    local record
    record=$(ledger_fixture | jq '.state="finished" | .finished_at="2026-10-13T04:00:01Z" | .duration_ms=1000 | .outcome.ok=true | .outcome.code="ok" | .outcome.exit_code=0')
    run ledger_validate <<< "$record"
    [[ "$status" -ne 0 ]]
    record=$(ledger_complete_fixture | jq '.state="finished" | .finished_at="2026-10-13T04:00:01Z" | .duration_ms=1000 | .outcome.ok=true | .outcome.code="internal_error" | .outcome.exit_code=1')
    run ledger_validate <<< "$record"
    [[ "$status" -ne 0 ]]
}

@test "ledger schema: failed cannot pretend success and started cannot pretend completion" {
    run ledger_validate <<< "$(ledger_fixture | jq '.state="failed" | .finished_at="2026-10-13T04:00:01Z" | .duration_ms=1000 | .outcome.ok=true | .outcome.code="ok" | .outcome.exit_code=0')"
    [[ "$status" -ne 0 ]]
    run ledger_validate <<< "$(ledger_fixture | jq '.outcome.ok=true | .outcome.code="ok" | .outcome.exit_code=0')"
    [[ "$status" -ne 0 ]]
}

@test "ledger schema: invalid counters digests secret host and duplicate roles reject" {
    local mutation
    for mutation in '.execution.retries_count=-1' '.execution.busy_wait_total_ms=0.5' '.inputs.prompt_hash="fake"' '.invocation.remote_host="user:secret@host?token=secret"' '.inputs.files[1]=.inputs.files[0]' 'del(.invocation.model)' 'del(.outcome.exit_code)' '.started_at="2026-99-99T04:00:00Z"'; do
        run ledger_validate <<< "$(ledger_complete_fixture | jq "$mutation")"
        [[ "$status" -ne 0 ]]
    done
}

@test "ledger schema: complete file manifest binding rejects extra missing or contradictory rows" {
    local mutation
    for mutation in '.inputs.files += [.inputs.files[2] | .role="readme"]' 'del(.inputs.files[2].bytes)' 'del(.inputs.files[0].skip_reason)' '.inputs.manifest.files={a:1,b:2,c:3}' '.inputs.manifest.files[0].sha256=("0"*64)' '.inputs.manifest.files[0].reason="optional"' '.inputs.files[0].display_path=7 | .inputs.manifest.files[0].path=7'; do
        run ledger_validate <<< "$(ledger_complete_fixture | jq "$mutation")"
        [[ "$status" -ne 0 ]]
    done
    ledger_complete_fixture | jq '.inputs.files[0].display_path=.inputs.files[0].path | .inputs.files[0].path="/configured/project/README.md"' | ledger_validate
}

@test "ledger schema: one valid document cannot hide another invalid or duplicate document" {
    local valid invalid
    valid=$(ledger_fixture)
    invalid=$(ledger_fixture | jq '.schema_version="2.0.0"')
    run ledger_validate <<< "$invalid"$'\n'"$valid"
    [[ "$status" -ne 0 ]]
    run ledger_validate <<< "$valid"$'\n'"$invalid"
    [[ "$status" -ne 0 ]]
    run ledger_validate <<< "$valid"$'\n'"$valid"
    [[ "$status" -ne 0 ]]
    ledger_validate <<< "$valid"
}

start_runtime_ledger() {
    setup_test_workflow default
    ledger_write_start default 1 apr-default-round-1 .apr/workflows/default.yaml .apr/rounds/default/round_1.md
}

bind_runtime_ledger() {
    local manifest prompt
    manifest=$(build_document_manifest README.md SPECIFICATION.md IMPLEMENTATION.md false optional)
    prompt=$(build_revision_prompt false .apr/workflows/default.yaml "$manifest")
    ledger_bind_inputs "$manifest" "$prompt" '{"readme":"README.md","spec":"SPECIFICATION.md","implementation":"IMPLEMENTATION.md"}'
    ledger_bind_invocation "5.2 Thinking" heavy \
        --engine browser -m "5.2 Thinking" --file README.md --file SPECIFICATION.md \
        --slug apr-default-round-1 --write-output .apr/rounds/default/round_1.md -p "$prompt"
}

@test "ledger writer: crash before input binding retains valid private started record" {
    setup_test_workflow default
    run bash -c 'source "$1"; ledger_write_start default 1 apr-default-round-1 .apr/workflows/default.yaml; exit 47' _ "$TEST_DIR/apr_functions.bash"
    [[ "$status" -eq 47 ]]
    APR_LEDGER_FILE=.apr/rounds/default/round_1.meta.json
    ledger_validate < "$APR_LEDGER_FILE"
    [[ $(jq -r .state "$APR_LEDGER_FILE") == started ]]
    [[ $(jq -r .inputs.status "$APR_LEDGER_FILE") == pending ]]
    [[ $(jq -r .outcome.oracle_exit_code "$APR_LEDGER_FILE") == null ]]
    [[ -f "$APR_LEDGER_FILE.lock" ]]
    [[ $(file_mode_octal "$APR_LEDGER_FILE") == 600 ]]
}

@test "ledger writer: actual config manifest and exact prompt bytes are bound without secret values" {
    start_runtime_ledger
    local manifest prompt hash
    manifest=$(build_document_manifest README.md SPECIFICATION.md IMPLEMENTATION.md false optional)
    prompt=$'Useful review prompt.\nNo added final newline.'
    hash=$(printf '%s' "$prompt" | document_sha256_stdin)
    ORACLE_REMOTE_HOST='https://user:PRIVATE_TOKEN@host.example:444/path?token=PRIVATE_TOKEN'
    ledger_bind_inputs "$manifest" "$prompt" '{"readme":"README.md","spec":"SPECIFICATION.md","implementation":"IMPLEMENTATION.md"}'
    ledger_bind_invocation "5.2 Thinking" heavy \
        --engine browser -p "$prompt" --remote-token PRIVATE_TOKEN --remote-host "$ORACLE_REMOTE_HOST" \
        '--secret=PRIVATE_TOKEN' PRIVATE_TOKEN --notify
    ledger_validate < "$APR_LEDGER_FILE"
    [[ $(jq -r .inputs.prompt_hash "$APR_LEDGER_FILE") == "$hash" ]]
    [[ $(jq -r .config.sha256 "$APR_LEDGER_FILE") == "$(document_sha256_stdin < .apr/workflows/default.yaml)" ]]
    [[ $(jq -r .invocation.remote_host "$APR_LEDGER_FILE") == host.example:444 ]]
    run grep -q -E 'PRIVATE_TOKEN|Useful review prompt|No added final newline' "$APR_LEDGER_FILE"
    [[ "$status" -eq 1 ]]
    jq -e '.invocation.oracle_args | index("[redacted]")!=null' "$APR_LEDGER_FILE"
}

@test "ledger writer: early failure preserves typed caller status without fabricated Oracle attempt" {
    start_runtime_ledger
    ledger_write_finish_error validation_failed 4
    ledger_validate < "$APR_LEDGER_FILE"
    jq -e '.state=="failed" and .inputs.status=="failed" and .execution.attempts_count==0 and .outcome=={ok:false,code:"validation_failed",exit_code:4,oracle_exit_code:null,output_path:null}' "$APR_LEDGER_FILE"
}

@test "ledger writer: next generation preserves terminal history and rejects old owner update" {
    start_runtime_ledger
    ledger_write_finish_error config_error 4
    local prior="$APR_LEDGER_RECORD" old_id="$APR_LEDGER_RUN_ID" new_id new_dir new_record
    ledger_write_start default 1 apr-default-round-1 .apr/workflows/default.yaml
    new_id="$APR_LEDGER_RUN_ID"; new_dir="$APR_LEDGER_DIR"; new_record="$APR_LEDGER_RECORD"
    [[ "$new_id" != "$old_id" ]]
    cmp "$prior" "$new_dir/prior.meta.json"
    APR_LEDGER_RUN_ID="$old_id"; APR_LEDGER_RECORD="$prior"
    run ledger_write_finish_error internal_error 1
    [[ "$status" -eq 12 ]]
    cmp "$new_record" "$APR_LEDGER_FILE"
}

@test "ledger writer: live started owner and stale same-run candidate cannot be overwritten" {
    start_runtime_ledger
    local prior="$APR_LEDGER_RECORD" current
    run ledger_write_start default 1 apr-default-round-1 .apr/workflows/default.yaml
    [[ "$status" -eq 12 ]]
    cmp "$prior" "$APR_LEDGER_FILE"
    bind_runtime_ledger
    current="$APR_LEDGER_RECORD"
    APR_LEDGER_RECORD="$prior"
    run ledger_write_finish_error config_error 4
    [[ "$status" -eq 12 ]]
    cmp "$current" "$APR_LEDGER_FILE"
}

@test "ledger writer: invalid candidate and rename failure leave canonical JSON unchanged" {
    start_runtime_ledger
    local prior="$APR_LEDGER_RECORD" invalid="$TEST_DIR/invalid.json"
    printf '{' > "$invalid"
    run ledger_publish "$invalid"
    [[ "$status" -ne 0 ]]
    cmp "$prior" "$APR_LEDGER_FILE"
    mv() { return 74; }
    run ledger_write_finish_error config_error 4
    [[ "$status" -eq 4 ]]
    cmp "$prior" "$APR_LEDGER_FILE"
    ledger_validate < "$APR_LEDGER_FILE"
}

@test "ledger writer: retained kernel lock rejects a separate process until descriptor closes" {
    start_runtime_ledger
    exec 8>>"$APR_LEDGER_FILE.lock"
    apr_kernel_lock 8
    local inode
    inode=$(file_inode "$APR_LEDGER_FILE.lock")
    run bash -c 'source "$1"; exec 8>>"$2"; apr_kernel_lock 8' _ "$TEST_DIR/apr_functions.bash" "$APR_LEDGER_FILE.lock"
    [[ "$status" -eq 12 ]]
    exec 8>&-
    run bash -c 'source "$1"; exec 8>>"$2"; apr_kernel_lock 8' _ "$TEST_DIR/apr_functions.bash" "$APR_LEDGER_FILE.lock"
    [[ "$status" -eq 0 ]]
    [[ "$inode" == "$(file_inode "$APR_LEDGER_FILE.lock")" ]]
}

@test "ledger writer: real retrying producer counters native exit and useful output reach terminal record" {
    start_runtime_ledger
    bind_runtime_ledger
    cat > "$TEST_DIR/producer" <<'EOF'
#!/usr/bin/env bash
count=0
[[ ! -f "$APR_TEST_COUNT" ]] || count=$(cat "$APR_TEST_COUNT")
count=$((count+1)); printf '%s\n' "$count" > "$APR_TEST_COUNT"
[[ "$count" -ne 1 ]] || { printf 'temporary failure\n' >&2; exit 19; }
for ((i=0; i<100; i++)); do printf 'A complete useful local review response.\n'; done > "$1"
EOF
    chmod +x "$TEST_DIR/producer"
    export APR_TEST_COUNT="$TEST_DIR/producer-count"
    ORACLE_CMD=("$TEST_DIR/producer")
    MAX_RETRY_ATTEMPTS=2; INITIAL_BACKOFF=0; ORACLE_BUSY_WAIT_SECONDS=0
    run_oracle_with_retry .apr/rounds/default/round_1.md
    ledger_write_finish_success .apr/rounds/default/round_1.md
    ledger_validate < "$APR_LEDGER_FILE"
    [[ $(cat "$APR_TEST_COUNT") -eq 2 ]]
    jq -e '.state=="finished" and .execution.attempts_count==2 and .execution.retries_count==1 and .execution.retry_reasons==["oracle_error"] and .execution.busy_wait_count==0 and .outcome.oracle_exit_code==0' "$APR_LEDGER_FILE"
}

@test "ledger writer: BSD lockf numeric descriptor retains contention after utility exits" {
    [[ -x /usr/bin/lockf ]] || skip "BSD lockf is not installed on this host"
    start_runtime_ledger
    # Exercise the real fallback with Homebrew flock out of the search path.
    run bash -c 'source "$1"; PATH=/usr/bin:/bin; apr_kernel_lock 8' _ "$TEST_DIR/apr_functions.bash"
    [[ "$status" -eq 4 ]]
    exec 8>>"$APR_LEDGER_FILE.lock"
    PATH=/usr/bin:/bin apr_kernel_lock 8
    run bash -c 'source "$1"; PATH=/usr/bin:/bin; exec 8>>"$2"; apr_kernel_lock 8' _ "$TEST_DIR/apr_functions.bash" "$APR_LEDGER_FILE.lock"
    [[ "$status" -eq 12 ]]
    exec 8>&-
    run bash -c 'source "$1"; PATH=/usr/bin:/bin; exec 8>>"$2"; apr_kernel_lock 8' _ "$TEST_DIR/apr_functions.bash" "$APR_LEDGER_FILE.lock"
    [[ "$status" -eq 0 ]]
}

@test "ledger writer: concurrent readers observe only whole valid published records" {
    start_runtime_ledger
    local observed="$TEST_DIR/reader.jsonl"
    (
        for ((i=0;i<40;i++)); do
            local snapshot
            snapshot=$(cat "$APR_LEDGER_FILE") || exit 90
            ledger_validate <<< "$snapshot" || exit 91
            printf '%s\n' "$snapshot" >> "$observed"
        done
    ) &
    local reader=$!
    bind_runtime_ledger
    ledger_write_finish_error busy 12 "" 7
    wait "$reader"
    [[ $(wc -l < "$observed") -eq 40 ]]
    jq -se 'all(.[]; .state=="started" or .state=="failed")' "$observed"
}

@test "ledger writer: actual busy policy counts waiting separately from ordinary retries" {
    export APR_EVENT_LOG=1
    start_runtime_ledger
    bind_runtime_ledger
    cat > "$TEST_DIR/busy-producer" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" != status ]] || exit 0
count=0
[[ ! -f "$APR_TEST_COUNT" ]] || count=$(cat "$APR_TEST_COUNT")
count=$((count+1)); printf '%s\n' "$count" > "$APR_TEST_COUNT"
[[ "$count" -ne 1 ]] || { printf 'ERROR: busy: another review is active\n' >&2; exit 7; }
cp .apr/rounds/default/round_1.meta.json "$APR_TEST_LAUNCH_RECORD" || exit 1
sleep 2
for ((i=0; i<100; i++)); do printf 'A complete useful local review response.\n'; done > "$1"
EOF
    chmod +x "$TEST_DIR/busy-producer"
    export APR_TEST_COUNT="$TEST_DIR/busy-count"
    export APR_TEST_LAUNCH_RECORD="$TEST_DIR/busy-second-launch.json"
    ORACLE_CMD=("$TEST_DIR/busy-producer")
    MAX_RETRY_ATTEMPTS=1; INITIAL_BACKOFF=0; ORACLE_BUSY_WAIT_SECONDS=6
    ORACLE_BUSY_MIN_SLEEP=1; ORACLE_BUSY_MAX_SLEEP=1
    [[ "${ORACLE_CMD[0]}" == "$TEST_DIR/busy-producer" && "$MAX_RETRY_ATTEMPTS" -eq 1 && "$INITIAL_BACKOFF" -eq 0 && "$ORACLE_BUSY_WAIT_SECONDS" -eq 6 && "$ORACLE_BUSY_MIN_SLEEP" -eq 1 && "$ORACLE_BUSY_MAX_SLEEP" -eq 1 ]]
    APR_RUN_ACTIVE=true
    run_oracle_with_retry .apr/rounds/default/round_1.md
    ledger_write_finish_success .apr/rounds/default/round_1.md
    ledger_validate < "$APR_LEDGER_FILE"
    [[ $(cat "$APR_TEST_COUNT") -eq 2 ]]
    # Scheduler/probe overhead can make the real one-second wait longer. The
    # launch checkpoint must retain that wait, while the producer's two seconds
    # of useful work must not increase any final waiting or retry counters.
    jq -e --slurpfile launch "$APR_TEST_LAUNCH_RECORD" '
        $launch[0].state=="started" and $launch[0].execution_checkpoint.phase=="before_producer" and
        .execution==$launch[0].execution and .execution.attempts_count==2 and
        .execution.retries_count==0 and .execution.busy_wait_count==1 and
        .execution.busy_wait_total_ms>=1000 and .execution.retry_reasons==[]
    ' "$APR_LEDGER_FILE"
    jq -se '[.[]|select(.event_type=="busy_wait" or .event_type=="retry_wait")]|map([.event_type,.fields.attempt])==[["busy_wait",1]]' "$APR_EVENT_FILE"
}

@test "ledger writer: incomplete output cannot publish successful terminal state" {
    start_runtime_ledger
    bind_runtime_ledger
    local prior="$APR_LEDGER_RECORD"
    printf 'A partial answer.\n' > .apr/rounds/default/round_1.md
    run ledger_write_finish_success .apr/rounds/default/round_1.md
    [[ "$status" -eq 4 ]]
    cmp "$prior" "$APR_LEDGER_FILE"
    ledger_write_finish_error internal_error 1 .apr/rounds/default/round_1.md 0
    jq -e '.state=="failed" and .outcome.oracle_exit_code==0 and .outcome.ok==false' "$APR_LEDGER_FILE"
}

@test "ledger writer: failed retry capture is not counted as a producer retry" {
    start_runtime_ledger
    bind_runtime_ledger
    cat > "$TEST_DIR/failing-producer" <<'EOF'
#!/usr/bin/env bash
printf 'producer\n' >> "$APR_TEST_COUNT"
printf 'temporary failure\n' >&2
exit 19
EOF
    chmod +x "$TEST_DIR/failing-producer"
    export APR_TEST_COUNT="$TEST_DIR/failed-count"
    ORACLE_CMD=("$TEST_DIR/failing-producer")
    MAX_RETRY_ATTEMPTS=2; INITIAL_BACKOFF=0; ORACLE_BUSY_WAIT_SECONDS=0
    [[ "${ORACLE_CMD[0]}" == "$TEST_DIR/failing-producer" && "$MAX_RETRY_ATTEMPTS" -eq 2 && "$INITIAL_BACKOFF" -eq 0 && "$ORACLE_BUSY_WAIT_SECONDS" -eq 0 ]]
    mktemp() {
        local count=0
        if [[ "${1:-}" != *apr-oracle-stderr* ]]; then
            command mktemp "$@"
            return $?
        fi
        [[ ! -f "$TEST_DIR/capture-count" ]] || count=$(cat "$TEST_DIR/capture-count")
        count=$((count+1)); printf '%s\n' "$count" > "$TEST_DIR/capture-count"
        [[ "$count" -ne 2 ]] || return 73
        command mktemp "$@"
    }
    capture_streams run_oracle_with_retry
    [[ "$CAPTURED_STATUS" -eq 1 && "$ORACLE_FAILURE_KIND" == capture_error ]]
    [[ $(wc -l < "$APR_TEST_COUNT") -eq 1 ]]
    [[ "$APR_ATTEMPTS_COUNT" -eq 1 && "$APR_RETRIES_COUNT" -eq 0 && "$APR_RETRY_REASONS" == '[]' ]]
    [[ "$ORACLE_EXIT_CODE" -eq 19 ]]
}

runtime_cli_fixture() {
    setup_test_workflow default
    mkdir -p "$TEST_DIR/oracle-bin"
    cat > "$TEST_DIR/oracle-bin/oracle" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
    --version) printf 'oracle 1.0.0\n'; exit 0 ;;
    --help) printf '%s\n' '--notify --browser-attachments --write-output'; exit 0 ;;
    status) exit 0 ;;
    session)
        if [[ "$APR_CLI_MODE" == harvest_success ]]; then
            if [[ -n "${APR_CLI_HARVEST_RELEASE_FILE:-}" ]]; then
                touch "$APR_CLI_COUNT.harvesting"
                for ((waited=0;waited<300;waited++)); do
                    [[ ! -f "$APR_CLI_HARVEST_RELEASE_FILE" ]] || break
                    sleep 0.05
                done
            fi
            printf 'Session: %s\nState: completed\nCapture identity: matched\n---\n' "$2"
            while [[ $# -gt 0 ]]; do
                if [[ "$1" == --write-output ]]; then
                    for ((i=0;i<100;i++)); do printf 'A complete useful recovered review response.\n'; done > "$2"
                    exit 0
                fi
                shift
            done
        fi
        if [[ "$APR_CLI_MODE" == harvest_partial ]]; then
            while [[ $# -gt 0 ]]; do
                if [[ "$1" == --write-output ]]; then
                    printf 'Useful separately harvested partial answer.\n' > "$2"
                    printf 'Retained harvest failure diagnostics.\n' >&2
                    break
                fi
                shift
            done
        fi
        exit 19 ;;
esac
if [[ "$APR_CLI_MODE" == legacy_files_report ]]; then
    for arg in "$@"; do
        if [[ "$arg" == --files-report ]]; then printf "unknown option '%s'\\n" "$arg" >&2; exit 2; fi
    done
fi
for arg in "$@"; do [[ "$arg" != --render ]] || exit 0; done
count=0
[[ ! -f "$APR_CLI_COUNT" ]] || count=$(cat "$APR_CLI_COUNT")
count=$((count+1)); printf '%s\n' "$count" > "$APR_CLI_COUNT"
output=''
while [[ $# -gt 0 ]]; do
    case "$1" in
        --write-output) output="$2"; shift ;;
        -p) printf '%s' "$2" > "$APR_CLI_COUNT.prompt"; shift ;;
    esac
    shift
done
if [[ -f .apr/rounds/default/round_1.meta.json ]]; then
    cp .apr/rounds/default/round_1.meta.json "$APR_CLI_COUNT.started"
fi
if [[ "$APR_CLI_MODE" == harvest_partial || "$APR_CLI_MODE" == harvest_success ]]; then
    id="apr-normalized-$count"
    sessions="${ORACLE_HOME_DIR:-$HOME/.oracle}/sessions"
    mkdir -p "$sessions/$id"
    jq -nc --arg id "$id" --arg output "$output" --arg created "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" \
        '{id:$id,createdAt:$created,mode:"browser",options:{writeOutputPath:$output},
          browser:{runtime:{conversationId:("conversation-"+$id)}}}' > "$sessions/$id/meta.json"
    printf 'Reattach with: oracle session %s\n' "$id"
fi
case "$APR_CLI_MODE" in
    busy) printf 'ERROR: busy: another review is active\n' >&2; exit 7 ;;
    missing) exit 0 ;;
    retry_missing|retry_success|retry_partial)
        if [[ "$count" -eq 1 ]]; then
            for ((i=0;i<100;i++)); do printf 'A useful answer from the FAILED producer attempt.\n'; done > "$output"
            printf 'Transport failed after writing this attempt answer.\n' >&2
            exit 19
        fi
        [[ "$APR_CLI_MODE" != retry_missing ]] || exit 0
        if [[ "$APR_CLI_MODE" == retry_partial ]]; then
            printf 'The final attempt is incomplete.\n' > "$output"
            exit 0
        fi
        ;;
    truncated|harvest_partial|harvest_success) printf 'Incomplete response.\n' > "$output"; exit 0 ;;
    slow)
        if [[ -n "${APR_CLI_RELEASE_FILE:-}" ]]; then
            waited=0
            while [[ ! -f "$APR_CLI_RELEASE_FILE" && "$waited" -lt 300 ]]; do
                sleep 0.1
                waited=$((waited + 1))
            done
        else
            sleep 2
        fi
        ;;
esac
{
    if [[ "$APR_CLI_MODE" == ack ]]; then
        sed -n '/^ACK$/,/^END_ACK$/p' "$APR_CLI_COUNT.prompt"
    fi
    for ((i=0;i<100;i++)); do printf 'A complete deterministic useful review response.\n'; done
} > "$output"
[[ "$APR_CLI_MODE" != native_partial ]] || exit 19
EOF
    chmod +x "$TEST_DIR/oracle-bin/oracle"
    export PATH="$TEST_DIR/oracle-bin:$PATH"
    export APR_CLI_COUNT="$TEST_DIR/cli-count" APR_CLI_MODE="${1:-success}"
    export APR_NO_NPX=1 APR_MAX_RETRIES=1 APR_INITIAL_BACKOFF=0 APR_RECOVERY_WAIT_SECS=0
}

@test "ledger integration: a successful retry without output cannot certify a failed attempt answer" {
    runtime_cli_fixture retry_missing
    export APR_MAX_RETRIES=2
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight
    printf 'Exit %s\n%s\n' "$CAPTURED_STATUS" "$CAPTURED_STDERR"
    [[ "$CAPTURED_STATUS" -eq 1 ]]
    [[ $(cat "$APR_CLI_COUNT") -eq 2 ]]
    [[ ! -e .apr/rounds/default/round_1.md ]]
    jq -e '.state=="failed" and .outcome.ok==false and .outcome.oracle_exit_code==0 and .execution.attempts_count==2 and .execution.retries_count==1' .apr/rounds/default/round_1.meta.json
    local retained
    retained=(.apr/runs/default/round_1.*/attempt_1.*/output.md)
    [[ ${#retained[@]} -eq 1 && -f "${retained[0]}" ]]
    [[ $(wc -l < "${retained[0]}") -eq 100 ]]
    grep -q 'FAILED producer attempt' "${retained[0]}"
}

@test "event log: a foreground retry records launch intent, native exits, wait and terminal outcome" {
    runtime_cli_fixture retry_success
    export APR_MAX_RETRIES=2 APR_EVENT_LOG=1
    printf 'Private document marker NEVER_IN_EVENTS.\n' >> SPECIFICATION.md
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_CLI_COUNT") == 2 ]]
    local id; id=$(jq -er .run_id .apr/rounds/default/round_1.meta.json)
    local file=".apr/runs/default/$id/events.jsonl"
    [[ $(file_mode_octal "$file") == 600 ]]
    bash "$APR_SCRIPT" tail "$id" -w default > "$TEST_DIR/review-events"
    cmp "$file" "$TEST_DIR/review-events"
    jq -se --arg id "$id" 'all(.[];.run_id==$id and .workflow=="default" and .round==1 and .event_version==1 and (.timestamp|fromdateiso8601)>0) and
        map(.event_type)==["run_started","inputs_bound","producer_starting","producer_exited","retry_wait",
          "producer_starting","producer_exited","run_terminal"] and
        ([.[]|select(.event_type=="producer_exited")|.fields.exit_code]==[19,0]) and
        .[-1].fields=={state:"finished",attempts:2,exit_code:0,code:"ok",recovered:false} and
        (tostring|contains("NEVER_IN_EVENTS")|not)' "$file"
    export APR_EVENT_LOG=0
    capture_streams bash "$APR_SCRIPT" run 2 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local other; other=$(jq -r .run_id .apr/rounds/default/round_2.meta.json)
    [[ ! -e ".apr/runs/default/$other/events.jsonl" ]]
    capture_streams bash "$APR_SCRIPT" tail "run:default:$other"
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]
}

@test "event log: follow a detached producer from its run reference through terminal publication" {
    runtime_cli_fixture slow
    export APR_EVENT_LOG=1 APR_CLI_RELEASE_FILE="$TEST_DIR/release"
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local ref id follower i
    ref=$(jq -er .data.attach_target <<< "$CAPTURED_STDOUT"); id=${ref##*:}
    bash "$APR_SCRIPT" tail "$ref" --follow > "$TEST_DIR/live.jsonl" &
    follower=$!
    for ((i=0;i<200;i++)); do
        if grep -q 'producer_starting' "$TEST_DIR/live.jsonl"; then break; fi
        sleep 0.05
    done
    touch "$APR_CLI_RELEASE_FILE"
    [[ "$i" -lt 200 ]]
    for ((i=0;i<200;i++)); do kill -0 "$follower" 2>/dev/null || break; sleep 0.05; done
    if kill -0 "$follower" 2>/dev/null; then kill "$follower"; return 1; fi
    wait "$follower"
    cmp "$TEST_DIR/live.jsonl" ".apr/runs/default/$id/events.jsonl"
    jq -se '.[-1].event_type=="run_terminal" and .[-1].fields.code=="ok"' "$TEST_DIR/live.jsonl"
}

@test "ledger integration: a complete retry publishes only its own answer and retains the failed attempt" {
    runtime_cli_fixture retry_success
    export APR_MAX_RETRIES=2
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight
    printf 'Exit %s\n%s\n' "$CAPTURED_STATUS" "$CAPTURED_STDERR"
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    [[ $(cat "$APR_CLI_COUNT") -eq 2 ]]
    jq -e '.state=="finished" and .execution.attempts_count==2 and .execution.retries_count==1' .apr/rounds/default/round_1.meta.json
    grep -q 'complete deterministic useful review' .apr/rounds/default/round_1.md
    run grep -q 'FAILED producer attempt' .apr/rounds/default/round_1.md
    [[ "$status" -eq 1 ]]
    local retained
    retained=(.apr/runs/default/round_1.*/attempt_1.*/output.md)
    [[ ${#retained[@]} -eq 1 && -f "${retained[0]}" ]]
    [[ $(wc -l < "${retained[0]}") -eq 100 ]]
    grep -q 'FAILED producer attempt' "${retained[0]}"
}

@test "ledger integration: a partial retry cannot replace the retained failed attempt evidence" {
    runtime_cli_fixture retry_partial
    export APR_MAX_RETRIES=2
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -eq 1 ]]
    [[ $(cat "$APR_CLI_COUNT") -eq 2 ]]
    [[ $(cat .apr/rounds/default/round_1.md) == 'The final attempt is incomplete.' ]]
    jq -e '.state=="failed" and .outcome.ok==false and .execution.attempts_count==2' .apr/rounds/default/round_1.meta.json
    local retained
    retained=(.apr/runs/default/round_1.*/attempt_1.*/output.md)
    [[ ${#retained[@]} -eq 1 && -f "${retained[0]}" ]]
    [[ $(wc -l < "${retained[0]}") -eq 100 ]]
    grep -q 'FAILED producer attempt' "${retained[0]}"
}

@test "ledger integration: failed attempt preservation stops before another producer starts" {
    runtime_cli_fixture retry_success
    export APR_MAX_RETRIES=2
    cat > "$TEST_DIR/deny-output-retention.bash" <<'EOF'
mv() {
    if [[ "${1:-}" == */output.md ]]; then return 73; fi
    command mv "$@"
}
EOF
    capture_streams env BASH_ENV="$TEST_DIR/deny-output-retention.bash" bash "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    [[ $(cat "$APR_CLI_COUNT") -eq 1 ]]
    jq -e '.state=="failed" and .outcome.ok==false and .outcome.oracle_exit_code==19 and .execution.attempts_count==1 and .execution.retries_count==0 and .oracle_failure_kind=="capture_error"' .apr/rounds/default/round_1.meta.json
    grep -q 'FAILED producer attempt' .apr/runs/default/round_1.*/output.md
}

@test "ledger integration: foreground observes started inputs before one real producer and records success" {
    runtime_cli_fixture
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
    local ledger=.apr/rounds/default/round_1.meta.json
    ledger_validate < "$ledger"
    jq -e '.state=="started" and .inputs.status=="complete" and .outcome.ok==null' "$APR_CLI_COUNT.started"
    jq -e '.state=="finished" and .execution.attempts_count==1 and .outcome.exit_code==0 and .outcome.oracle_exit_code==0' "$ledger"
    [[ $(jq -r .inputs.prompt_hash "$ledger") == "$(document_sha256_stdin < "$APR_CLI_COUNT.prompt")" ]]
    [[ $(jq -r .outcome.output_path "$ledger") == .apr/rounds/default/round_1.md ]]
    validate_output_file .apr/rounds/default/round_1.md
}

@test "ledger cleanup: stale parent cannot publish its started record as terminal" {
    start_runtime_ledger
    bind_runtime_ledger
    APR_RUN_ACTIVE=true
    APR_RUN_WORKFLOW=default
    APR_RUN_ROUND=1
    APR_RUN_OUTPUT="$APR_LEDGER_DIR/output.md"
    local worker_record
    worker_record=$(apr_run_worker_owner; printf '%s\n' "$APR_LEDGER_RECORD")
    [[ "$worker_record" != "$APR_LEDGER_RECORD" ]]
    ( apr_run_cleanup 143 )
    cmp "$worker_record" "$APR_LEDGER_FILE"
    [[ ! -e "$APR_LEDGER_DIR/terminal.meta.json" && ! -L "$APR_LEDGER_DIR/terminal.meta.json" ]]
    APR_LEDGER_RECORD="$worker_record"
    ledger_write_finish_error internal_error 19
    ln "$APR_LEDGER_RECORD" "$APR_LEDGER_DIR/terminal.meta.json"
    ledger_validate < "$APR_LEDGER_DIR/terminal.meta.json"
    jq -e '.state=="failed" and .outcome.exit_code==19' "$APR_LEDGER_DIR/terminal.meta.json"
}

@test "ledger recovery: detached human and robot workers finalize recovery evidence errors" {
    runtime_cli_fixture harvest_success
    export APR_TEST_REAL_CHMOD
    APR_TEST_REAL_CHMOD=$(command -v chmod)
    cat > "$TEST_DIR/oracle-bin/chmod" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == 400 && "${2:-}" == */auto-recovery.*/output.md ]]; then
    printf 'Injected recovery output sealing failure.\n' >&2
    exit 1
fi
exec "$APR_TEST_REAL_CHMOD" "$@"
EOF
    "$APR_TEST_REAL_CHMOD" +x "$TEST_DIR/oracle-bin/chmod"
    local round ledger id count
    for round in 1 2; do
        if [[ "$round" -eq 1 ]]; then
            capture_streams bash "$APR_SCRIPT" run "$round" --no-retry --no-preflight
        else
            capture_streams bash "$APR_SCRIPT" robot run "$round" --compact
        fi
        ledger=".apr/rounds/default/round_${round}.meta.json"
        for count in {1..120}; do
            [[ $(jq -r .state "$ledger") == started ]] || break
            sleep 0.05
        done
        ledger_validate < "$ledger"
        jq -e '.state=="failed" and .outcome.code=="config_error" and
            .outcome.exit_code==4 and .outcome.oracle_exit_code==0 and
            .execution.attempts_count==1' "$ledger"
        id=$(jq -r .run_id "$ledger")
        cmp "$ledger" ".apr/runs/default/$id/terminal.meta.json"
        [[ ! -e ".apr/rounds/default/round_${round}.md" ]]
    done
    [[ $(cat "$APR_CLI_COUNT") -eq 2 ]]
}

@test "ledger recovery: terminated detached worker retains a completed review and its observed native exit" {
    runtime_cli_fixture harvest_success
    export APR_CLI_HARVEST_RELEASE_FILE="$TEST_DIR/release-harvest"
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local ledger=.apr/rounds/default/round_1.meta.json owner id count metadata
    for count in {1..120}; do
        [[ ! -f "$APR_CLI_COUNT.harvesting" ]] || break
        sleep 0.05
    done
    [[ -f "$APR_CLI_COUNT.harvesting" ]]
    # This completed session is still recoverable when its local harvest
    # worker is interrupted. The original producer's zero is already known.
    metadata="${ORACLE_HOME_DIR:-$HOME/.oracle}/sessions/apr-normalized-1/meta.json"
    jq '.status="completed"' "$metadata" > "$TEST_DIR/terminated-completed-session.json"
    cp "$TEST_DIR/terminated-completed-session.json" "$metadata"
    owner=$(jq -r .owner_pid "$ledger")
    kill -TERM "$owner"
    touch "$APR_CLI_HARVEST_RELEASE_FILE"
    for count in {1..200}; do
        if jq -e '.retry_guard.status=="completed"' "$ledger" >/dev/null; then
            case "$(apr_owner_state "$owner" "$ledger")" in
                matched|pid_only) ;;
                *) break ;;
            esac
        fi
        sleep 0.05
    done
    ledger_validate < "$ledger"
    jq -e '.state=="started" and .outcome.ok==null and .outcome.exit_code==null and
        .outcome.oracle_exit_code==0 and .execution.attempts_count==1 and
        .retry_guard.status=="completed" and .retry_guard.session_id=="apr-normalized-1" and
        .retry_guard.conversation_id=="conversation-apr-normalized-1"' "$ledger"
    id=$(jq -r .run_id "$ledger")
    [[ ! -e ".apr/runs/default/$id/terminal.meta.json" && ! -e .apr/rounds/default/round_1.md ]]
    capture_streams bash "$APR_SCRIPT" run 1 --force --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 12 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
    capture_streams bash "$APR_SCRIPT" robot recover "run:default:$id" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.new_producer_attempts==0' <<< "$CAPTURED_STDOUT"
    jq -e --arg id "$id" '.run_id==$id and .state=="finished" and .outcome.exit_code==0 and
        .outcome.oracle_exit_code==0 and .execution.attempts_count==1 and
        .recovery.status=="recovered" and .recovery.oracle_exit_code==0 and
        .recovery.producer_exit_unobserved==false' "$ledger"
    cmp "$ledger" ".apr/runs/default/$id/terminal.meta.json"
    [[ $(cat "$APR_CLI_COUNT") -eq 1 ]]
    validate_output_file .apr/rounds/default/round_1.md
}

@test "ledger recovery: queue and round ownership survive producer exit until harvest publication" {
    runtime_cli_fixture harvest_success
    export APR_CLI_HARVEST_RELEASE_FILE="$TEST_DIR/release-queue-harvest"
    capture_streams bash "$APR_SCRIPT" robot queue add 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    (
        queue_exit=0
        bash "$APR_SCRIPT" robot queue run --once --compact > "$TEST_DIR/queue-harvest.json" 2> "$TEST_DIR/queue-harvest.err" || queue_exit=$?
        printf '%s\n' "$queue_exit" > "$TEST_DIR/queue-harvest.exit"
    ) 3>&- &
    local runner=$! count ledger=.apr/rounds/default/round_1.meta.json id attempt result_files
    for count in {1..150}; do
        [[ ! -f "$APR_CLI_COUNT.harvesting" && ! -f "$TEST_DIR/queue-harvest.exit" ]] || break
        sleep 0.05
    done
    [[ -f "$APR_CLI_COUNT.harvesting" ]]
    id=$(jq -r .run_id "$ledger")
    result_files=(.apr/logs/*.result.*)
    [[ ${#result_files[@]} -eq 1 && $(cat "${result_files[0]}") == $'0\nok' ]]
    jq -e '.state=="started" and .outcome.ok==null' "$ledger"
    [[ ! -e ".apr/runs/default/$id/terminal.meta.json" && ! -e .apr/rounds/default/round_1.md ]]

    # Both contenders arrive after the producer has exited successfully, while
    # recovery still owns the paid review and must not admit another producer.
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e '.ok==false and .code=="busy"' <<< "$CAPTURED_STDOUT"
    capture_streams bash -c 'source "$1"; acquire_lock default 1' _ "$TEST_DIR/apr_functions.bash"
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e '.ok==false and .code=="busy"' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot queue status --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.counts.running==1 and .data.counts.done==0 and .data.counts.failed==0' <<< "$CAPTURED_STDOUT"
    [[ $(jq -r .run_id "$ledger") == "$id" && $(cat "$APR_CLI_COUNT") -eq 1 ]]
    [[ ! -f "$TEST_DIR/queue-harvest.exit" && ! -e ".apr/runs/default/$id/terminal.meta.json" ]]

    touch "$APR_CLI_HARVEST_RELEASE_FILE"
    wait "$runner"
    [[ $(cat "$TEST_DIR/queue-harvest.exit") -eq 0 ]]
    jq -e --arg id "$id" '.ok and .data.processed==1 and .data.counts.done==1 and
        .data.counts.failed==0 and .data.entries[0].run_id==$id' "$TEST_DIR/queue-harvest.json"
    ledger_validate < "$ledger"
    jq -e '.state=="finished" and .execution.attempts_count==1 and .recovery.status=="recovered" and
        .recovery.output_sha256==.output_observation.sha256' "$ledger"
    attempt=$(jq -r .recovery.attempt_path "$ledger")
    [[ $(cat ".apr/runs/default/$id/output.md") == 'Incomplete response.' ]]
    cmp "$attempt/output.md" .apr/rounds/default/round_1.md
    cmp "$ledger" ".apr/runs/default/$id/terminal.meta.json"
    [[ $(cat "$APR_CLI_COUNT") -eq 1 ]]
}

@test "ledger integration: robot completed result and terminal record agree on owned output and run identity" {
    runtime_cli_fixture
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and (.data.status=="running" or .data.status=="completed")' <<< "$CAPTURED_STDOUT"
    local launch="$CAPTURED_STDOUT" target ledger output_file
    target=$(jq -er .data.result_target <<< "$launch")
    ledger=$(jq -er .data.ledger_path <<< "$launch")
    capture_streams bash "$APR_SCRIPT" robot result "$target" --wait --timeout 30 --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
    jq -e --argjson launch "$launch" '.ok and .data.status=="completed" and .data.terminal and
        .data.output_verified and .data.run_id==$launch.data.run_id and .data.result_target==$launch.data.result_target and
        .data.execution.attempts_count==1 and .data.answer.sha256!=null and .data.answer.bytes>0' <<< "$CAPTURED_STDOUT"
    ledger_validate < "$ledger"
    [[ $(jq -r .data.run_id <<< "$CAPTURED_STDOUT") == "$(jq -r .run_id "$ledger")" ]]
    jq -e '.state=="finished" and .invocation.thinking_time=="heavy" and .execution.attempts_count==1' "$ledger"
    output_file=$(jq -er .outcome.output_path "$ledger")
    [[ $(jq -r .data.answer.sha256 <<< "$CAPTURED_STDOUT") == "$(document_sha256_stdin < "$output_file")" ]]
    jq -e --slurpfile ledger "$ledger" '.data.outcome==$ledger[0].outcome and
        .data.answer.sha256==$ledger[0].output_observation.sha256 and .data.answer.bytes==$ledger[0].output_observation.bytes' <<< "$CAPTURED_STDOUT"
    [[ $(jq -r .inputs.prompt_hash "$ledger") == "$(document_sha256_stdin < "$APR_CLI_COUNT.prompt")" ]]
}

@test "ledger integration: detached worker owns started trace and finalizes after parent launch acknowledgement" {
    runtime_cli_fixture slow
    export APR_CLI_RELEASE_FILE="$TEST_DIR/release-detached"
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    assert_json_value "$CAPTURED_STDOUT" .data.status running
    local ledger=.apr/rounds/default/round_1.meta.json attempt owner
    jq -e '.state=="started" and .finished_at==null and .outcome.ok==null' "$ledger"
    owner=$(jq -r .owner_pid "$ledger")
    kill -0 "$owner"
    touch "$APR_CLI_RELEASE_FILE"
    for ((attempt=0;attempt<150;attempt++)); do
        [[ $(jq -r .state "$ledger") == started ]] || break
        sleep 0.1
    done
    ledger_validate < "$ledger"
    jq -e '.state=="finished" and .execution.attempts_count==1' "$ledger"
    [[ $(cat "$APR_CLI_COUNT") -eq 1 ]]
    validate_output_file .apr/rounds/default/round_1.md
}

@test "ledger integration: native success with truncated unrecovered output is an honest foreground failure" {
    runtime_cli_fixture truncated
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 1 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
    local ledger=.apr/rounds/default/round_1.meta.json
    ledger_validate < "$ledger"
    jq -e '.state=="failed" and .outcome.ok==false and .outcome.exit_code==1 and .outcome.oracle_exit_code==0' "$ledger"
    [[ $(cat .apr/rounds/default/round_1.md) == 'Incomplete response.' ]]
    [[ -f $(jq -r .outcome.output_path "$ledger") ]]
}

@test "ledger integration: native zero without fresh output cannot reuse a valid older answer" {
    runtime_cli_fixture missing
    for ((i=0;i<100;i++)); do printf 'An earlier complete useful answer that must survive.\n'; done > .apr/rounds/default/round_1.md
    cp .apr/rounds/default/round_1.md "$TEST_DIR/prior-answer"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight --force
    [[ "$CAPTURED_STATUS" -eq 1 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
    cmp "$TEST_DIR/prior-answer" .apr/rounds/default/round_1.md
    local ledger=.apr/rounds/default/round_1.meta.json id
    ledger_validate < "$ledger"
    jq -e '.state=="failed" and .outcome.oracle_exit_code==0 and .outcome.ok==false' "$ledger"
    id=$(jq -r .run_id "$ledger")
    cmp "$TEST_DIR/prior-answer" ".apr/runs/default/$id/prior.output.md"
}

@test "ledger integration: early unreadable required input records failure without producer launch" {
    runtime_cli_fixture
    chmod 000 README.md
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry
    [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_CLI_COUNT" ]]
    local ledger=.apr/rounds/default/round_1.meta.json
    ledger_validate < "$ledger"
    jq -e '.state=="failed" and .inputs.status=="failed" and .execution.attempts_count==0 and .outcome.oracle_exit_code==null and .outcome.exit_code==4' "$ledger"
}

@test "ledger integration: busy contender preserves the live canonical and its own refused trace" {
    runtime_cli_fixture slow
    export APR_CLI_RELEASE_FILE="$TEST_DIR/release-busy"
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local ledger=.apr/rounds/default/round_1.meta.json id attempt
    id=$(jq -r .run_id "$ledger")
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    assert_json_value "$CAPTURED_STDOUT" .code busy
    [[ $(jq -r .run_id "$ledger") == "$id" ]]
    local refused=0 record
    for record in .apr/runs/default/*/attempt.meta.json; do
        [[ -f "$record" ]] || continue
        ledger_validate < "$record"
        jq -e '.state=="failed" and .outcome.code=="busy" and .outcome.exit_code==12 and .execution.attempts_count==0' "$record"
        refused=$((refused+1))
    done
    [[ "$refused" -eq 1 ]]
    touch "$APR_CLI_RELEASE_FILE"
    for ((attempt=0;attempt<150;attempt++)); do
        [[ $(jq -r .state "$ledger") == started ]] || break
        sleep 0.1
    done
    jq -e '.state=="finished"' "$ledger"
    [[ $(cat "$APR_CLI_COUNT") -eq 1 ]]
}

@test "ledger integration: human and robot native busy preserve caller12 native7 and distinct attempt history" {
    runtime_cli_fixture busy
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 12 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
    local ledger=.apr/rounds/default/round_1.meta.json first
    ledger_validate < "$ledger"
    jq -e '.state=="failed" and .outcome.code=="busy" and .outcome.exit_code==12 and .outcome.oracle_exit_code==7 and .execution.attempts_count==1' "$ledger"
    first=$(jq -r .run_id "$ledger")
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 12 && $(cat "$APR_CLI_COUNT") -eq 2 ]]
    assert_json_value "$CAPTURED_STDOUT" .code busy
    ledger_validate < "$ledger"
    jq -e '.state=="failed" and .outcome.code=="busy" and .outcome.exit_code==12 and .outcome.oracle_exit_code==7 and .execution.attempts_count==1' "$ledger"
    [[ $(jq -r .run_id "$ledger") != "$first" ]]
    local current
    current=$(jq -r .run_id "$ledger")
    [[ $(jq -r .run_id ".apr/runs/default/$current/prior.meta.json") == "$first" ]]
}

@test "ledger integration: closing round ownership retains its inode and allows the next real process" {
    local lock inode
    acquire_lock default 1
    lock="$APR_LOCK_FILE"
    inode=$(file_inode "$lock")
    run bash -c 'source "$1"; acquire_lock default 1' _ "$TEST_DIR/apr_functions.bash"
    [[ "$status" -eq 12 ]]
    release_lock
    [[ -f "$lock" ]]
    run bash -c 'source "$1"; acquire_lock default 1; release_lock' _ "$TEST_DIR/apr_functions.bash"
    [[ "$status" -eq 0 ]]
    [[ "$inode" == "$(file_inode "$lock")" ]]
}

@test "ledger integration: failed producer cannot replace an earlier good canonical answer" {
    runtime_cli_fixture native_partial
    for ((i=0;i<100;i++)); do printf 'An earlier correct useful answer that must survive.\n'; done > .apr/rounds/default/round_1.md
    cp .apr/rounds/default/round_1.md "$TEST_DIR/prior-answer"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight --force
    [[ "$CAPTURED_STATUS" -eq 19 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
    cmp "$TEST_DIR/prior-answer" .apr/rounds/default/round_1.md
    local ledger=.apr/rounds/default/round_1.meta.json
    ledger_validate < "$ledger"
    jq -e '.state=="failed" and .outcome.oracle_exit_code==19 and .outcome.exit_code==19' "$ledger"
    validate_output_file "$(jq -r .outcome.output_path "$ledger")"
}

@test "ledger integration: successful rerun retains canonical answer and publishes a distinct useful version" {
    runtime_cli_fixture
    for ((i=0;i<100;i++)); do printf 'An earlier complete useful answer that must survive.\n'; done > .apr/rounds/default/round_1.md
    cp .apr/rounds/default/round_1.md "$TEST_DIR/prior-answer"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight --force
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
    cmp "$TEST_DIR/prior-answer" .apr/rounds/default/round_1.md
    local output ledger=.apr/rounds/default/round_1.meta.json id
    output=$(jq -r .outcome.output_path "$ledger")
    [[ "$output" != .apr/rounds/default/round_1.md ]]
    [[ "$CAPTURED_STDERR" == *"Output saved to: $output"* ]]
    validate_output_file "$output"
    id=$(jq -r .run_id "$ledger")
    cmp "$ledger" ".apr/runs/default/$id/terminal.meta.json"
    cmp "$TEST_DIR/prior-answer" ".apr/runs/default/$id/prior.output.md"
}

@test "ledger integration: real foreign file arriving during output copy is never overwritten" {
    runtime_cli_fixture
    export APR_FOREIGN_OUTPUT=.apr/rounds/default/round_1.md
    cat > "$TEST_DIR/oracle-bin/cp" <<'EOF'
#!/usr/bin/env bash
if [[ "${!#}" == */.apr-output.* ]]; then
    printf 'Useful peer bytes arriving after the initial path check.\n' > "$APR_FOREIGN_OUTPUT"
fi
command -p cp "$@"
EOF
    chmod +x "$TEST_DIR/oracle-bin/cp"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 12 && $(cat "$APR_CLI_COUNT") == 1 ]]
    [[ $(cat "$APR_FOREIGN_OUTPUT") == 'Useful peer bytes arriving after the initial path check.' ]]
    local ledger=.apr/rounds/default/round_1.meta.json run_id
    run_id=$(jq -er .run_id "$ledger")
    validate_output_file ".apr/runs/default/$run_id/output.md"
    jq -e '.state=="failed" and .outcome.code=="busy" and .outcome.exit_code==12 and
        .outcome.oracle_exit_code==0 and .execution.attempts_count==1' "$ledger"
}

@test "ledger integration: missing Oracle records actual dependency failure in human and robot paths" {
    setup_test_workflow default
    local shell_path jq_path isolated_bin="$TEST_DIR/no-oracle-bin"
    shell_path=$(command -v bash); jq_path=$(command -v jq)
    mkdir -p "$isolated_bin"
    ln -s "$jq_path" "$isolated_bin/jq"
    export APR_NO_NPX=1
    capture_streams env PATH="$isolated_bin:/usr/bin:/bin:/usr/sbin" "$shell_path" "$APR_SCRIPT" run 1 --wait
    [[ "$CAPTURED_STATUS" -eq 3 ]]
    ledger_validate < .apr/rounds/default/round_1.meta.json
    jq -e '.state=="failed" and .outcome.code=="dependency_missing" and .outcome.exit_code==3 and .outcome.oracle_exit_code==null and .execution.attempts_count==0' .apr/rounds/default/round_1.meta.json
    capture_streams env PATH="$isolated_bin:/usr/bin:/bin:/usr/sbin" "$shell_path" "$APR_SCRIPT" robot run 2 --compact
    [[ "$CAPTURED_STATUS" -eq 3 ]]
    assert_json_value "$CAPTURED_STDOUT" .code dependency_missing
    ledger_validate < .apr/rounds/default/round_2.meta.json
    jq -e '.state=="failed" and .outcome.code=="dependency_missing" and .outcome.exit_code==3 and .outcome.oracle_exit_code==null and .execution.attempts_count==0' .apr/rounds/default/round_2.meta.json
}

@test "ledger integration: early human prompt rejection keeps validation category and lint refusal exit" {
    runtime_cli_fixture
    cp .apr/workflows/default.yaml "$TEST_DIR/valid-workflow.yaml"
    cat > .apr/workflows/default.yaml <<'EOF'
name: default
documents:
  readme: README.md
  spec: SPECIFICATION.md
oracle:
  model: "5.2 Thinking"
rounds:
  output_dir: .apr/rounds/default
template: |
  {{README}}
EOF
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    # Since 0bd1872 an unfilled placeholder is a local lint refusal: exit 4
    # (v1.3.1 exited 1); the validation_failed category is unchanged.
    [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_CLI_COUNT" ]]
    [[ "$CAPTURED_STDERR" == *APR_ERROR_CODE=validation_failed* ]]
    ledger_validate < .apr/rounds/default/round_1.meta.json
    jq -e '.state=="failed" and .outcome.code=="validation_failed" and .outcome.exit_code==4 and .execution.attempts_count==0' .apr/rounds/default/round_1.meta.json
}

@test "ledger integration: failed harvest keeps producer partial recovery partial stderr and session marker" {
    runtime_cli_fixture harvest_partial
    cat > "$TEST_DIR/audit-retention.bash" <<'EOF'
rm() { printf '%s\0' "$@" >> "$APR_REMOVE_AUDIT"; return 0; }
rmdir() { printf '%s\0' "$@" >> "$APR_REMOVE_AUDIT"; return 0; }
export -f rm rmdir
EOF
    export APR_REMOVE_AUDIT="$TEST_DIR/removal-requests"
    capture_streams env BASH_ENV="$TEST_DIR/audit-retention.bash" bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 1 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
    local ledger=.apr/rounds/default/round_1.meta.json id directory
    id=$(jq -r .run_id "$ledger"); directory=".apr/runs/default/$id"
    [[ $(cat "$directory/output.md") == 'Incomplete response.' ]]
    local attempt
    attempt=$(jq -r .recovery.attempt_path "$ledger")
    [[ $(cat "$attempt/harvest.md") == 'Useful separately harvested partial answer.' ]]
    [[ $(cat "$attempt/oracle.stderr.log") == 'Retained harvest failure diagnostics.' ]]
    jq -e '.recovery.status=="harvest_failed" and .recovery.oracle_exit_code==19' "$ledger"
    local markers=("$directory"/oracle-session-start) diagnostics=("$directory"/apr-oracle-stderr.*)
    [[ -f "${markers[0]}" && -f "${diagnostics[0]}" ]]
    [[ ! -s "$APR_REMOVE_AUDIT" ]]
}

@test "ledger integration: successful harvest keeps both source answers and publishes recovered output once" {
    runtime_cli_fixture harvest_success
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
    local ledger=.apr/rounds/default/round_1.meta.json id directory
    id=$(jq -r .run_id "$ledger"); directory=".apr/runs/default/$id"
    local attempt
    attempt=$(jq -r .recovery.attempt_path "$ledger")
    [[ $(cat "$attempt/producer.partial.md") == 'Incomplete response.' ]]
    [[ $(cat "$directory/output.md") == 'Incomplete response.' ]]
    validate_output_file "$attempt/output.md"
    [[ ! "$attempt/output.md" -ef "$directory/output.md" ]]
    cmp "$attempt/harvest.md" "$attempt/output.md"
    cmp "$attempt/output.md" .apr/rounds/default/round_1.md
    jq -e '.recovery.status=="recovered" and .recovery.output_sha256==.output_observation.sha256' "$ledger"
    cmp "$ledger" "$directory/terminal.meta.json"
    ledger_validate < "$ledger"
    jq -e '.state=="finished" and .execution.attempts_count==1 and .outcome.oracle_exit_code==0' "$ledger"
}

@test "manifest ACK: selected roles hash and size must match exactly within first 50 lines" {
    start_runtime_ledger
    export APR_REQUIRE_ACK=1
    bind_runtime_ledger
    local manifest block output_file="$TEST_DIR/answer" ack
    manifest=$(jq -c '.inputs.manifest' "$APR_LEDGER_FILE")
    block=$(build_revision_prompt false .apr/workflows/default.yaml "$manifest" | sed -n '/^ACK$/,/^END_ACK$/p')
    [[ "$block" == *"- readme sha256="* && "$block" == *"- spec sha256="* && "$block" != *implementation* ]]
    printf 'ACK\r\n' > "$output_file"
    sed -n '/^- /p' <<< "$block" | sort -r | sed 's/ sha256=/   sha256=/' >> "$output_file"
    printf ' END_ACK  \r\n' >> "$output_file"
    check_manifest_ack "$APR_LEDGER_FILE" "$output_file" | jq -e '.ack_present and .ack_complete and .ack_matches_manifest'
    sed -e 's/bytes=[0-9]*/bytes=0/' <<< "$block" > "$output_file"
    check_manifest_ack "$APR_LEDGER_FILE" "$output_file" | jq -e '.ack_present and .ack_complete and (.ack_matches_manifest|not)'
    sed '/^- spec/d' <<< "$block" > "$output_file"
    check_manifest_ack "$APR_LEDGER_FILE" "$output_file" | jq -e '.ack_present and (.ack_complete|not) and (.ack_matches_manifest|not)'
    for ack in "$(sed '/^- spec/p' <<< "$block")" "$(sed 's/^END_ACK$/extra input\nEND_ACK/' <<< "$block")" "${block%END_ACK}"; do
        printf '%s\n' "$ack" > "$output_file"
        check_manifest_ack "$APR_LEDGER_FILE" "$output_file" | jq -e '.ack_present and (.ack_matches_manifest|not)'
    done
    { printf 'Review prose\n%.0s' {1..50}; printf '%s\n' "$block"; } > "$output_file"
    check_manifest_ack "$APR_LEDGER_FILE" "$output_file" | jq -e '(.ack_present or .ack_complete or .ack_matches_manifest)|not'
}

@test "manifest ACK: round requested policy binds to the exact prompt and verified output" {
    runtime_cli_fixture ack
    export APR_REQUIRE_ACK=1
    capture_streams bash "$APR_SCRIPT" run 1 --include-impl --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local record=.apr/rounds/default/round_1.meta.json
    jq -e '.inputs.ack_requested and .state=="finished" and .trust.ack.ack_matches_manifest' "$record"
    grep -q '^- implementation sha256=' "$APR_CLI_COUNT.prompt"
    jq -e '.inputs.ack_requested and .state=="started"' "$APR_CLI_COUNT.started"
    jq -e '.invocation.oracle_flags_used | index("--files-report") != null' "$record"
}

@test "manifest ACK: a missing requested receipt warns and retains the completed answer" {
    runtime_cli_fixture
    export APR_REQUIRE_ACK=1
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *"Review acknowledgement is missing"* ]]
    jq -e '.state=="finished" and .inputs.ack_requested and .trust.ack ==
        {ack_present:false,ack_complete:false,ack_matches_manifest:false}' .apr/rounds/default/round_1.meta.json
    local metrics=.apr/analytics/default/metrics.json
    jq -e '.rounds[0] | .trust.prompt_sha256 != null and .trust.ack.ack_present==false and .trust.ack_requested and (.trust.files|length==2)' "$metrics"
    local run_id
    run_id=$(jq -er .run_id .apr/rounds/default/round_1.meta.json)
    capture_streams bash "$APR_SCRIPT" stats
    [[ "$CAPTURED_STATUS" -eq 0 &&
        "$CAPTURED_STDERR" == *"Round 1 (run $run_id): document acknowledgement missing"* ]]
    capture_streams bash "$APR_SCRIPT" stats --export csv
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == *",false,false,false"* ]]
    capture_streams bash "$APR_SCRIPT" stats --export md
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == *"Document acknowledgement: missing"* ]]
}

@test "manifest ACK: backfill reconstructs confirmed metrics and preserves them if the bound answer changes" {
    runtime_cli_fixture ack
    export APR_REQUIRE_ACK=1
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]] || { echo "$CAPTURED_STDOUT $CAPTURED_STDERR"; return 1; }
    local metrics=.apr/analytics/default/metrics.json id i
    id=$(jq -er '.data.run_id' <<< "$CAPTURED_STDOUT")
    for ((i=0; i<150; i++)); do
        if [[ -s "$metrics" ]] && jq -e --arg id "$id" '.rounds[0].run_id==$id' "$metrics" >/dev/null; then break; fi
        sleep .1
    done
    capture_streams bash "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$id" '.data.rounds[0] | .run_id==$id and .trust.ack.ack_matches_manifest and .documents.implementation==null' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" backfill --force
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$id" '.rounds[0] | .run_id==$id and .trust.ack.ack_matches_manifest and .backfilled' "$metrics"
    cp "$metrics" "$TEST_DIR/verified-backfill.json"
    printf 'Changed canonical output.\n' >> .apr/rounds/default/round_1.md
    capture_streams bash "$APR_SCRIPT" backfill --force
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    cmp "$metrics" "$TEST_DIR/verified-backfill.json"
}

@test "Oracle files report: a parser without optional token accounting can run human and robot reviews" {
    runtime_cli_fixture legacy_files_report
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.state=="finished" and (.invocation.oracle_flags_used|index("--files-report")==null)' .apr/rounds/default/round_1.meta.json
    capture_streams bash "$APR_SCRIPT" robot run 2 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok' <<< "$CAPTURED_STDOUT"
    jq -e '.inputs.status=="complete" and (.invocation.oracle_flags_used|index("--files-report")==null)' .apr/rounds/default/round_2.meta.json
}

@test "ledger integration: diagnostic capture failure before launch has no native Oracle exit" {
    runtime_cli_fixture
    cat > "$TEST_DIR/deny-diagnostic-capture.bash" <<'EOF'
mktemp() {
    if [[ "${1:-}" == */apr-oracle-stderr.XXXXXX ]]; then return 73; fi
    command mktemp "$@"
}
EOF
    capture_streams env BASH_ENV="$TEST_DIR/deny-diagnostic-capture.bash" bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 1 ]]
    [[ $(cat "$APR_CLI_COUNT" 2>/dev/null || printf '0') -eq 0 ]]
    [[ ! -e .apr/rounds/default/round_1.md ]]
    ledger_validate < .apr/rounds/default/round_1.meta.json
    jq -e '.state=="failed" and .outcome.ok==false and .outcome.oracle_exit_code==null and .execution.attempts_count==0 and .execution.retries_count==0 and .oracle_failure_kind=="capture_error"' .apr/rounds/default/round_1.meta.json
}

# These refusal receipts establish that local producers explicitly refused
# admission and left no observed submission. They do not prove remote state.
busy_refusal_cli_fixture() {
    runtime_cli_fixture busy
    export ORACLE_HOME_DIR="$TEST_DIR/refusal-oracle-home"
    export APR_BUSY_WAIT_SECONDS=0 APR_MAX_RETRIES="${1:-1}"
    mkdir -p "$ORACLE_HOME_DIR/sessions"
}

busy_refusal_run_cli() {
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --retry
    [[ "$CAPTURED_STATUS" -eq 12 ]] || { printf '%s\n' "$CAPTURED_STDOUT" "$CAPTURED_STDERR"; return 1; }
    local id
    id=$(jq -er .run_id .apr/rounds/default/round_1.meta.json) || return 1
    REFUSAL_DIRECTORY=".apr/runs/default/$id"
    REFUSAL_RECORD="$REFUSAL_DIRECTORY/terminal.meta.json"
    [[ -f "$REFUSAL_RECORD" ]] || return 1
    ledger_validate < "$REFUSAL_RECORD"
}

@test "busy refusal proof: actual busy CLI exit retains private evidence that verifies offline" {
    busy_refusal_cli_fixture
    busy_refusal_run_cli
    [[ $(cat "$APR_CLI_COUNT") -eq 1 ]]
    jq -e '.state=="failed" and .oracle_failure_kind=="busy" and .outcome.oracle_exit_code==7 and
        .execution.attempts_count==1 and (.admission_refusals|length)==1 and
        .admission_refusals[0].attempt==1 and .admission_refusals[0].oracle_exit_code==7' "$REFUSAL_RECORD"
    local evidence inventory stderr
    evidence=$(jq -c '.admission_refusals[0]' "$REFUSAL_RECORD")
    inventory="$REFUSAL_DIRECTORY/$(jq -r .inventory.path <<< "$evidence")"
    stderr="$REFUSAL_DIRECTORY/$(jq -r .stderr.path <<< "$evidence")"
    [[ -f "$inventory" && -f "$stderr" ]]
    [[ $(document_sha256_stdin < "$inventory") == "$(jq -r .inventory.sha256 <<< "$evidence")" ]]
    [[ $(document_sha256_stdin < "$stderr") == "$(jq -r .stderr.sha256 <<< "$evidence")" ]]
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
    [[ ! -e "$REFUSAL_DIRECTORY/output.md" && ! -e .apr/rounds/default/round_1.md ]]
}

@test "busy refusal proof: every actual busy retry has its own verified refusal" {
    busy_refusal_cli_fixture 2
    busy_refusal_run_cli
    [[ $(cat "$APR_CLI_COUNT") -eq 2 ]]
    jq -e '.execution.attempts_count==2 and .execution.retries_count==1 and
        .execution.retry_reasons==["busy"] and [.admission_refusals[].attempt]==[1,2] and
        ([.admission_refusals[].inventory.path]|unique|length)==2 and
        ([.admission_refusals[].stderr.path]|unique|length)==2' "$REFUSAL_RECORD"
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_CLI_COUNT") -eq 2 ]]
}

@test "busy refusal proof: busy text with an actual producer answer is not admission refusal" {
    busy_refusal_cli_fixture
    mv "$TEST_DIR/oracle-bin/oracle" "$TEST_DIR/oracle-bin/oracle-producer"
    cat > "$TEST_DIR/oracle-bin/oracle" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
arguments=("$@")
while [[ $# -gt 0 ]]; do
    if [[ "$1" == --write-output && $# -gt 1 ]]; then
        printf 'The busy producer nevertheless wrote useful partial content.\n' > "$2"
        break
    fi
    shift
done
exec "${0%/*}/oracle-producer" "${arguments[@]}"
EOF
    chmod +x "$TEST_DIR/oracle-bin/oracle"
    busy_refusal_run_cli
    [[ $(cat "$APR_CLI_COUNT") -eq 1 && -s "$REFUSAL_DIRECTORY/output.md" ]]
    jq -e '(.admission_refusals // [] | length)==0' "$REFUSAL_RECORD"
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -ne 0 ]]
}

@test "busy refusal proof: a session arriving between attempts cannot hide in the final inventory" {
    busy_refusal_cli_fixture 2
    cat > "$TEST_DIR/oracle-bin/sleep" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == 0 && ! -f "$APR_CLI_COUNT.injected" && -f "$APR_CLI_COUNT" ]]; then
    id=$(jq -er .run_id .apr/rounds/default/round_1.meta.json)
    mkdir -p "$ORACLE_HOME_DIR/sessions/between-attempts"
    jq -nc --arg path "$PWD/.apr/runs/default/$id/output.md" \
        '{id:"between-attempts",status:"failed",options:{writeOutputPath:$path}}' \
        > "$ORACLE_HOME_DIR/sessions/between-attempts/meta.json"
    touch "$APR_CLI_COUNT.injected"
fi
exec /bin/sleep "$@"
EOF
    chmod +x "$TEST_DIR/oracle-bin/sleep"
    busy_refusal_run_cli
    [[ $(cat "$APR_CLI_COUNT") -eq 2 && -f "$APR_CLI_COUNT.injected" ]]
    # The final inventory alone would wrongly treat this as an old session.
    grep -qx between-attempts "$REFUSAL_DIRECTORY/oracle-session-start"
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -ne 0 && $(cat "$APR_CLI_COUNT") -eq 2 ]]
}

@test "busy refusal proof: changed missing or symlinked capture evidence is refused" {
    busy_refusal_cli_fixture
    busy_refusal_run_cli
    local stderr inventory
    stderr="$REFUSAL_DIRECTORY/$(jq -r '.admission_refusals[0].stderr.path' "$REFUSAL_RECORD")"
    inventory="$REFUSAL_DIRECTORY/$(jq -r '.admission_refusals[0].inventory.path' "$REFUSAL_RECORD")"
    cp "$stderr" "$TEST_DIR/retained-stderr"
    printf 'Additional diagnostics arriving after the recorded observation.\n' >> "$stderr"
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    mv "$stderr" "$TEST_DIR/changed-stderr"
    cp "$TEST_DIR/retained-stderr" "$stderr"
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    mv "$inventory" "$TEST_DIR/retained-inventory"
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    ln -s "$TEST_DIR/retained-inventory" "$inventory"
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -ne 0 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
}

@test "busy refusal proof: late related or ambiguous sessions block retry while unrelated sessions do not" {
    busy_refusal_cli_fixture
    busy_refusal_run_cli
    local session_dir="$ORACLE_HOME_DIR/sessions/late-session" sink
    sink=$(jq -er '.admission_refusals[0].output_path' "$REFUSAL_RECORD")
    mkdir -p "$session_dir"
    jq -nc --arg path "$TEST_DIR/unrelated-output.md" \
        '{id:"late-session",options:{writeOutputPath:$path}}' > "$session_dir/meta.json"
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -nc --arg path "$sink" '{id:"late-session",status:"failed",options:{writeOutputPath:$path}}' > "$session_dir/meta.json"
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    printf '{"id":"late-session"}\n' > "$session_dir/meta.json"
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -ne 0 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
}

@test "busy refusal proof: private or archived output prevents treating a run as unsubmitted" {
    busy_refusal_cli_fixture
    busy_refusal_run_cli
    local sink
    sink=$(jq -er '.admission_refusals[0].output_path' "$REFUSAL_RECORD")
    printf 'An answer arrived after the client reported busy.\n' > "$sink"
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    mkdir -p "$REFUSAL_DIRECTORY/attempt_1.retained"
    mv "$sink" "$REFUSAL_DIRECTORY/attempt_1.retained/output.md"
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -ne 0 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
}

@test "busy refusal proof: changing Oracle home cannot erase session uncertainty" {
    busy_refusal_cli_fixture
    busy_refusal_run_cli
    mkdir -p "$TEST_DIR/different-oracle-home/sessions"
    ORACLE_HOME_DIR="$TEST_DIR/different-oracle-home"
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -ne 0 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
}

@test "busy refusal proof: legacy runs without receipts cannot authorize another producer" {
    busy_refusal_cli_fixture
    busy_refusal_run_cli
    mv "$REFUSAL_RECORD" "$REFUSAL_DIRECTORY/retained-terminal.before"
    jq 'del(.admission_refusals)' "$REFUSAL_DIRECTORY/retained-terminal.before" > "$REFUSAL_RECORD"
    ledger_validate < "$REFUSAL_RECORD"
    capture_streams apr_verify_busy_refusal_run "$REFUSAL_RECORD"
    [[ "$CAPTURED_STATUS" -ne 0 && $(cat "$APR_CLI_COUNT") -eq 1 ]]
}


# These cases start the real foreground producer. The provider boundary can
# subsequently harvest that same conversation, but never starts another review.
terminal_salvage_fixture() {
    runtime_cli_fixture harvest_partial
    export ORACLE_HOME_DIR="$TEST_DIR/salvage-oracle-home"
    export APR_SALVAGE_CALLS="$TEST_DIR/salvage-harvest-calls"
    export APR_SALVAGE_NETWORK="$TEST_DIR/salvage-network-calls"
    export APR_SALVAGE_MODE=auto_failed
    export APR_SALVAGE_EXPECTED="$TEST_DIR/salvage-complete-answer.md"
    mkdir -p "$ORACLE_HOME_DIR/sessions"
    local line
    for ((line=0;line<100;line++)); do
        printf 'Recovered architecture recommendation %s from the originally submitted conversation.\n' "$line"
    done > "$APR_SALVAGE_EXPECTED"
    mv "$TEST_DIR/oracle-bin/oracle" "$TEST_DIR/oracle-bin/oracle-producer"
    cat > "$TEST_DIR/oracle-bin/oracle" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" != session ]]; then
    exec "${0%/*}/oracle-producer" "$@"
fi
jq -nc --args '$ARGS.positional' -- "$@" >> "$APR_SALVAGE_CALLS"
if [[ "$APR_SALVAGE_MODE" == auto_failed ]]; then
    exec "${0%/*}/oracle-producer" "$@"
fi
[[ "$APR_SALVAGE_MODE" != blocked ]] || exit 91
[[ "$#" -eq 5 && "$1" == session && "$2" == "$APR_SALVAGE_SESSION" &&
    "$3" == --harvest && "$4" == --write-output ]] || exit 92
printf 'Session: %s\nState: completed\nCapture identity: matched\n---\n' "$2"
if [[ "$APR_SALVAGE_MODE" == failed ]]; then
    printf 'Retained partial from the later failed harvest.\n' > "$5"
    printf 'The later harvest transport was interrupted.\n' >&2
    exit 23
fi
cp "$APR_SALVAGE_EXPECTED" "$5"
EOF
    cat > "$TEST_DIR/oracle-bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$APR_SALVAGE_NETWORK"
exit 94
EOF
    chmod +x "$TEST_DIR/oracle-bin/oracle" "$TEST_DIR/oracle-bin/curl"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 1 ]] || { printf '%s\n' "$CAPTURED_STDOUT" "$CAPTURED_STDERR"; return 1; }
    [[ $(cat "$APR_CLI_COUNT") -eq 1 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 1 ]]
    export APR_SALVAGE_ID APR_SALVAGE_DIRECTORY APR_SALVAGE_REFERENCE APR_SALVAGE_TARGET APR_SALVAGE_SESSION
    APR_SALVAGE_ID=$(jq -er .run_id .apr/rounds/default/round_1.meta.json)
    APR_SALVAGE_DIRECTORY="$PWD/.apr/runs/default/$APR_SALVAGE_ID"
    APR_SALVAGE_REFERENCE="run:default:$APR_SALVAGE_ID"
    APR_SALVAGE_TARGET="recovery:default:$APR_SALVAGE_ID"
    APR_SALVAGE_SESSION=$(jq -er .recovery.session_id "$APR_SALVAGE_DIRECTORY/terminal.meta.json")
    jq -e '.state=="failed" and .outcome.oracle_exit_code==0 and .outcome.exit_code==1 and
        .execution.attempts_count==1 and .recovery.status=="harvest_failed" and .recovery.oracle_exit_code==19' \
        "$APR_SALVAGE_DIRECTORY/terminal.meta.json"
    cp "$APR_SALVAGE_DIRECTORY/terminal.meta.json" "$TEST_DIR/salvage-original-terminal.json"
    cp "$APR_SALVAGE_DIRECTORY/output.md" "$TEST_DIR/salvage-original-producer.md"
    cp "$APR_SALVAGE_DIRECTORY/oracle-session-start" "$TEST_DIR/salvage-original-marker"
    export APR_SALVAGE_MODE=complete
}

terminal_salvage_original_unchanged() {
    cmp "$TEST_DIR/salvage-original-terminal.json" "$APR_SALVAGE_DIRECTORY/terminal.meta.json"
    cmp "$TEST_DIR/salvage-original-producer.md" "$APR_SALVAGE_DIRECTORY/output.md"
    cmp "$TEST_DIR/salvage-original-marker" "$APR_SALVAGE_DIRECTORY/oracle-session-start"
    local original_attempt
    original_attempt=$(jq -er .recovery.attempt_path "$TEST_DIR/salvage-original-terminal.json")
    [[ $(cat "$original_attempt/harvest.md") == 'Useful separately harvested partial answer.' ]]
    [[ $(cat "$original_attempt/oracle.stderr.log") == 'Retained harvest failure diagnostics.' ]]
}

@test "terminal salvage: a failed automatic harvest can later return the same review without changing its original outcome" {
    terminal_salvage_fixture
    local public=.apr/rounds/default/round_1.md public_present=false
    if [[ -f "$public" ]]; then
        public_present=true
        cp "$public" "$TEST_DIR/salvage-original-public.md"
    fi
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]] || { printf '%s\n' "$CAPTURED_STDOUT" "$CAPTURED_STDERR"; return 1; }
    jq -e --arg target "$APR_SALVAGE_TARGET" --arg original "$APR_SALVAGE_REFERENCE" \
        --slurpfile before "$TEST_DIR/salvage-original-terminal.json" '
        .ok and .code=="ok" and .data.status=="completed" and .data.recovered and (.data.reused|not) and
        .data.result_target==$target and .data.original_result_target==$original and .data.new_producer_attempts==0 and
        .data.producer_outcome==$before[0].outcome and .data.execution==$before[0].execution
    ' <<< "$CAPTURED_STDOUT"
    bash "$APR_SCRIPT" result "$APR_SALVAGE_TARGET" > "$TEST_DIR/salvage-answer.md"
    cmp "$APR_SALVAGE_EXPECTED" "$TEST_DIR/salvage-answer.md"
    capture_streams bash "$APR_SCRIPT" robot result "$APR_SALVAGE_TARGET" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --rawfile answer "$APR_SALVAGE_EXPECTED" '.ok and .data.status=="completed" and
        .data.output_verified and .data.outcome.ok and .data.answer.content==$answer and
        .data.execution.attempts_count==1 and .data.new_producer_attempts==0' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot result "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 1 ]]
    jq -e --slurpfile before "$TEST_DIR/salvage-original-terminal.json" '
        .ok==false and .data.status=="failed" and .data.answer==null and .data.outcome==$before[0].outcome
    ' <<< "$CAPTURED_STDOUT"
    terminal_salvage_original_unchanged
    cmp "$TEST_DIR/salvage-original-terminal.json" .apr/rounds/default/round_1.meta.json
    if [[ "$public_present" == true ]]; then cmp "$TEST_DIR/salvage-original-public.md" "$public"
    else [[ ! -e "$public" ]]; fi
    [[ $(cat "$APR_CLI_COUNT") -eq 1 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 2 && ! -e "$APR_SALVAGE_NETWORK" ]]
    jq -se --arg session "$APR_SALVAGE_SESSION" 'all(.[];length==5 and .[0]=="session" and .[1]==$session and .[2]=="--harvest")' "$APR_SALVAGE_CALLS"
}

@test "terminal salvage: the explicit recovered result and repeated recovery remain usable offline" {
    terminal_salvage_fixture
    bash "$APR_SCRIPT" recover "$APR_SALVAGE_REFERENCE" --json > "$TEST_DIR/salvage-first.json"
    jq -e --arg target "$APR_SALVAGE_TARGET" '.result_target==$target and .recovered and (.reused|not)' "$TEST_DIR/salvage-first.json"
    cp "$APR_SALVAGE_DIRECTORY/recovery.json" "$TEST_DIR/salvage-first-receipt.json"
    mv "$ORACLE_HOME_DIR/sessions" "$ORACLE_HOME_DIR/sessions.pruned"
    export APR_SALVAGE_MODE=blocked APR_CHECK_UPDATES=1
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg target "$APR_SALVAGE_TARGET" '.ok and .data.reused and .data.recovered and
        .data.result_target==$target and .data.new_producer_attempts==0' <<< "$CAPTURED_STDOUT"
    bash "$APR_SCRIPT" result "$APR_SALVAGE_TARGET" --wait > "$TEST_DIR/salvage-offline-answer.md"
    cmp "$APR_SALVAGE_EXPECTED" "$TEST_DIR/salvage-offline-answer.md"
    capture_streams bash "$APR_SCRIPT" robot result "$APR_SALVAGE_TARGET" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --rawfile answer "$APR_SALVAGE_EXPECTED" '.ok and .data.answer.content==$answer' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/salvage-first-receipt.json" "$APR_SALVAGE_DIRECTORY/recovery.json"
    terminal_salvage_original_unchanged
    [[ $(cat "$APR_CLI_COUNT") -eq 1 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 2 && ! -e "$APR_SALVAGE_NETWORK" ]]
}

@test "terminal salvage: a historical failed generation is recovered without replacing a newer round" {
    terminal_salvage_fixture
    export APR_CLI_MODE=success
    capture_streams bash "$APR_SCRIPT" run 1 --force --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_CLI_COUNT") -eq 2 ]]
    local newer_id newer_output
    newer_id=$(jq -er .run_id .apr/rounds/default/round_1.meta.json)
    newer_output=$(jq -er .outcome.output_path .apr/rounds/default/round_1.meta.json)
    [[ "$newer_id" != "$APR_SALVAGE_ID" ]]
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/salvage-newer-terminal.json"
    cp "$newer_output" "$TEST_DIR/salvage-newer-answer.md"
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg target "$APR_SALVAGE_TARGET" '.ok and .data.result_target==$target and .data.new_producer_attempts==0' <<< "$CAPTURED_STDOUT"
    bash "$APR_SCRIPT" result "$APR_SALVAGE_TARGET" > "$TEST_DIR/salvage-historical-answer.md"
    cmp "$APR_SALVAGE_EXPECTED" "$TEST_DIR/salvage-historical-answer.md"
    bash "$APR_SCRIPT" result "run:default:$newer_id" > "$TEST_DIR/salvage-newer-collected.md"
    cmp "$TEST_DIR/salvage-newer-answer.md" "$TEST_DIR/salvage-newer-collected.md"
    capture_streams bash "$APR_SCRIPT" robot result "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 1 ]]
    jq -e '.data.current==false and .data.status=="failed" and .data.answer==null' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/salvage-newer-terminal.json" .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/salvage-newer-answer.md" "$newer_output"
    terminal_salvage_original_unchanged
    [[ $(cat "$APR_CLI_COUNT") -eq 2 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 2 ]]
}

@test "terminal salvage: missing changed or symlinked retained evidence never releases an answer" {
    terminal_salvage_fixture
    bash "$APR_SCRIPT" recover "$APR_SALVAGE_REFERENCE" --json > "$TEST_DIR/salvage-first.json"
    local receipt="$APR_SALVAGE_DIRECTORY/recovery.json" answer session prior path retained index=0
    answer=$(jq -er .output_file "$receipt")
    session="$(jq -er .attempt_path "$receipt")/session.before.json"
    prior=$(jq -er .prior_recovery_evidence.path "$receipt")
    for path in "$receipt" "$APR_SALVAGE_DIRECTORY/inputs/readme/README.md" "$answer" "$session" "$prior"; do
        index=$((index+1)); retained="$TEST_DIR/salvage-evidence-$index"
        mv "$path" "$retained"
        capture_streams bash "$APR_SCRIPT" robot result "$APR_SALVAGE_TARGET" --compact
        [[ "$CAPTURED_STATUS" -eq 4 ]]
        jq -e '.ok==false and .code=="config_error" and .data.answer==null' <<< "$CAPTURED_STDOUT"
        ln -s "$retained" "$path"
        capture_streams bash "$APR_SCRIPT" robot result "$APR_SALVAGE_TARGET" --compact
        [[ "$CAPTURED_STATUS" -eq 4 ]]
        jq -e '.ok==false and .data.answer==null' <<< "$CAPTURED_STDOUT"
        mv "$path" "$retained.symlink"
        cp "$retained" "$path"
        chmod u+w "$path"
        printf '\nChanged retained evidence after recovery.\n' >> "$path"
        capture_streams bash "$APR_SCRIPT" robot result "$APR_SALVAGE_TARGET" --compact
        [[ "$CAPTURED_STATUS" -eq 4 ]]
        jq -e '.ok==false and .data.answer==null' <<< "$CAPTURED_STDOUT"
        capture_streams bash "$APR_SCRIPT" robot recover "$APR_SALVAGE_REFERENCE" --compact
        [[ "$CAPTURED_STATUS" -eq 4 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 2 ]]
        mv "$path" "$retained.changed"
        mv "$retained" "$path"
        capture_streams bash "$APR_SCRIPT" robot result "$APR_SALVAGE_TARGET" --compact
        [[ "$CAPTURED_STATUS" -eq 0 ]]
        jq -e --rawfile expected "$APR_SALVAGE_EXPECTED" '.ok and .data.answer.content==$expected' <<< "$CAPTURED_STDOUT"
    done
    terminal_salvage_original_unchanged
    [[ $(cat "$APR_CLI_COUNT") -eq 1 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 2 ]]
}

@test "terminal salvage: wrong routing contradictory guards and replaced sessions fail before harvesting" {
    terminal_salvage_fixture
    local terminal="$APR_SALVAGE_DIRECTORY/terminal.meta.json"
    local metadata="$ORACLE_HOME_DIR/sessions/$APR_SALVAGE_SESSION/meta.json" prior
    cp "$metadata" "$TEST_DIR/salvage-original-session.json"
    capture_streams env ORACLE_REMOTE_HOST=unrelated-host:9222 bash "$APR_SCRIPT" robot recover "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 1 ]]
    jq '.browser.runtime.conversationId="unrelated-conversation"' "$TEST_DIR/salvage-original-session.json" > "$metadata"
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 1 ]]
    cp "$TEST_DIR/salvage-original-session.json" "$metadata"
    mkdir -p "$ORACLE_HOME_DIR/sessions/salvage-ambiguous"
    jq '.id="salvage-ambiguous"' "$metadata" > "$ORACLE_HOME_DIR/sessions/salvage-ambiguous/meta.json"
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 1 ]]
    mv "$ORACLE_HOME_DIR/sessions/salvage-ambiguous" "$ORACLE_HOME_DIR/ambiguous-session-retained"
    jq --arg created "$(jq -r .createdAt "$metadata")" '
        .retry_guard={status:"running",session_id:"unrelated-held-session",created_at:$created,observed_at:$created}
    ' "$TEST_DIR/salvage-original-terminal.json" > "$TEST_DIR/salvage-contradictory-guard.json"
    ledger_validate < "$TEST_DIR/salvage-contradictory-guard.json"
    chmod u+w "$terminal"
    cp "$TEST_DIR/salvage-contradictory-guard.json" "$terminal"
    cp "$TEST_DIR/salvage-contradictory-guard.json" .apr/rounds/default/round_1.meta.json
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 1 ]]
    cp "$TEST_DIR/salvage-original-terminal.json" "$terminal"
    cp "$TEST_DIR/salvage-original-terminal.json" .apr/rounds/default/round_1.meta.json
    prior="$(jq -er .recovery.attempt_path "$terminal")/session.before.json"
    mv "$prior" "$TEST_DIR/salvage-original-pin.json"
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 1 ]]
    mv "$TEST_DIR/salvage-original-pin.json" "$prior"
    [[ ! -e "$APR_SALVAGE_DIRECTORY/recovery.json" && ! -e "$APR_SALVAGE_NETWORK" ]]
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 2 ]]
    terminal_salvage_original_unchanged
    cmp "$TEST_DIR/salvage-original-terminal.json" .apr/rounds/default/round_1.meta.json
    [[ $(cat "$APR_CLI_COUNT") -eq 1 ]]
}

@test "terminal salvage: an interrupted explicit harvest retains diagnostics and can retry only that conversation" {
    terminal_salvage_fixture
    export APR_SALVAGE_MODE=failed
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -ne 0 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 2 ]]
    jq -e '.ok==false and .data.answer==null' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_SALVAGE_DIRECTORY/recovery.json" ]]
    local attempts=("$APR_SALVAGE_DIRECTORY"/recovery.*) failed_attempt partial_hash stderr_hash
    [[ ${#attempts[@]} -eq 1 && -d "${attempts[0]}" ]]
    failed_attempt="${attempts[0]}"
    [[ $(cat "$failed_attempt/harvest.md") == 'Retained partial from the later failed harvest.' ]]
    [[ $(cat "$failed_attempt/oracle.stderr.log") == 'The later harvest transport was interrupted.' ]]
    partial_hash=$(document_sha256_stdin < "$failed_attempt/harvest.md")
    stderr_hash=$(document_sha256_stdin < "$failed_attempt/oracle.stderr.log")
    terminal_salvage_original_unchanged
    export APR_SALVAGE_MODE=complete
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 3 ]]
    jq -e --arg failed "$failed_attempt" --arg target "$APR_SALVAGE_TARGET" '
        .ok and .data.result_target==$target and (.data.reused|not) and
        .data.output_file!=($failed+"/output.md") and .data.new_producer_attempts==0
    ' <<< "$CAPTURED_STDOUT"
    bash "$APR_SCRIPT" result "$APR_SALVAGE_TARGET" > "$TEST_DIR/salvage-retried-answer.md"
    cmp "$APR_SALVAGE_EXPECTED" "$TEST_DIR/salvage-retried-answer.md"
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.reused and .data.new_producer_attempts==0' <<< "$CAPTURED_STDOUT"
    [[ $(document_sha256_stdin < "$failed_attempt/harvest.md") == "$partial_hash" ]]
    [[ $(document_sha256_stdin < "$failed_attempt/oracle.stderr.log") == "$stderr_hash" ]]
    terminal_salvage_original_unchanged
    [[ $(cat "$APR_CLI_COUNT") -eq 1 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 3 ]]
}


@test "recovered integration: historical offline prompts retain the reviewed documents model and recovered answer" {
    terminal_salvage_fixture
    local token='ghp_0123456789abcdef0123456789abcdef' reviewed_hash newer_output newer_id
    reviewed_hash=$(jq -er '.inputs.files[]|select(.role=="spec" and .included)|.sha256' "$TEST_DIR/salvage-original-terminal.json")
    printf '\nPrivate example token %s must be removed from a redacted integration prompt.\n' "$token" >> "$APR_SALVAGE_EXPECTED"
    bash "$APR_SCRIPT" recover "$APR_SALVAGE_REFERENCE" --json > "$TEST_DIR/integration-recovery.json"
    cp README.md future-readme.md
    cp SPECIFICATION.md future-spec.md
    sed -e 's/readme: README.md/readme: future-readme.md/' \
        -e 's/spec: SPECIFICATION.md/spec: future-spec.md/' \
        -e 's/5.2 Thinking/Future Reviewer/' .apr/workflows/default.yaml > "$TEST_DIR/future-workflow.yaml"
    cp "$TEST_DIR/future-workflow.yaml" .apr/workflows/default.yaml
    export APR_CLI_MODE=success
    capture_streams bash "$APR_SCRIPT" run 1 --force --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_CLI_COUNT") -eq 2 ]]
    newer_id=$(jq -er .run_id .apr/rounds/default/round_1.meta.json)
    newer_output=$(jq -er .outcome.output_path .apr/rounds/default/round_1.meta.json)
    [[ "$newer_id" != "$APR_SALVAGE_ID" ]]
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/integration-newer-terminal.json"
    cp "$newer_output" "$TEST_DIR/integration-newer-answer.md"
    printf 'A revision made after the recovered review.\n' >> SPECIFICATION.md
    # Exact recovery references do not depend on a still-installed workflow or
    # live Oracle metadata, even when a newer generation used different inputs.
    mv .apr/workflows/default.yaml "$TEST_DIR/integration-newer-workflow.yaml"
    mv "$ORACLE_HOME_DIR/sessions" "$ORACLE_HOME_DIR/sessions.pruned"
    export APR_SALVAGE_MODE=blocked
    capture_streams bash "$APR_SCRIPT" robot integrate "$APR_SALVAGE_TARGET" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]] || { printf '%s\n' "$CAPTURED_STDOUT" "$CAPTURED_STDERR"; return 1; }
    jq -e --arg target "$APR_SALVAGE_TARGET" --arg id "$APR_SALVAGE_ID" --arg hash "$reviewed_hash" \
        --rawfile answer "$APR_SALVAGE_EXPECTED" '
        .ok and .data.workflow=="default" and .data.round==1 and .data.result_target==$target and
        .data.spec_path=="SPECIFICATION.md" and
        (.data.provenance|.source=="run_ledger" and .run_id==$id and .reviewer_model=="5.2 Thinking" and
            .spec_status=="changed" and .reviewed_spec_sha256==$hash and .current_spec_sha256!=$hash) and
        (.data.prompt|contains("AGENTS.md file and README.md") and contains("specification document at: SPECIFICATION.md") and
            contains("specification has changed since this review") and contains($answer|sub("\\s+\\z";""))) and
        (.data.prompt|contains("Future Reviewer") or contains("future-spec.md") or contains("future-readme.md") or
            contains("A complete deterministic useful review response.")|not)
    ' <<< "$CAPTURED_STDOUT"
    local robot_prompt
    robot_prompt=$(jq -r .data.prompt <<< "$CAPTURED_STDOUT")
    capture_streams bash "$APR_SCRIPT" integrate "$APR_SALVAGE_TARGET" --quiet
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == "$robot_prompt" &&
        "$CAPTURED_STDERR" == *"have changed since run"* ]]
    capture_streams env APR_REDACT=1 bash "$APR_SCRIPT" robot integrate "$APR_SALVAGE_TARGET" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT$CAPTURED_STDERR" != *"$token"* ]]
    jq -e '.ok and (.data.prompt|contains("Recovered architecture recommendation"))' <<< "$CAPTURED_STDOUT"
    cmp "$APR_SALVAGE_EXPECTED" "$(jq -er .output_file "$TEST_DIR/integration-recovery.json")"
    cmp "$TEST_DIR/integration-newer-terminal.json" .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/integration-newer-answer.md" "$newer_output"
    terminal_salvage_original_unchanged
    [[ $(cat "$APR_CLI_COUNT") -eq 2 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 2 && ! -e "$APR_SALVAGE_NETWORK" ]]
}

@test "recovered integration: changed recovered bytes or retained evidence refuse before emitting or exporting a prompt" {
    terminal_salvage_fixture
    bash "$APR_SCRIPT" recover "$APR_SALVAGE_REFERENCE" --json > "$TEST_DIR/integration-recovery.json"
    local receipt="$APR_SALVAGE_DIRECTORY/recovery.json" answer path saved index=0
    answer=$(jq -er .output_file "$receipt")
    capture_streams bash "$APR_SCRIPT" robot integrate "$APR_SALVAGE_TARGET" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local expected_prompt
    expected_prompt=$(jq -er .data.prompt <<< "$CAPTURED_STDOUT")
    for path in "$answer" "$APR_SALVAGE_DIRECTORY/inputs/spec/SPECIFICATION.md" "$receipt"; do
        index=$((index+1)); saved="$TEST_DIR/integration-proof-$index"
        mv "$path" "$saved"
        if [[ "$path" == "$receipt" ]]; then
            jq '.output.sha256=("0"*64)' "$saved" > "$path"
        else
            cp "$saved" "$path"
            chmod u+w "$path"
            printf '\nChanged evidence after recovery.\n' >> "$path"
        fi
        capture_streams bash "$APR_SCRIPT" integrate "$APR_SALVAGE_TARGET" --quiet
        [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]
        capture_streams bash "$APR_SCRIPT" robot integrate "$APR_SALVAGE_TARGET" --compact
        [[ "$CAPTURED_STATUS" -eq 4 ]]
        jq -e '.ok==false and .code=="config_error" and .data.prompt==null' <<< "$CAPTURED_STDOUT"
        capture_streams bash "$APR_SCRIPT" integrate "$APR_SALVAGE_TARGET" --output "$TEST_DIR/refused-integration.md"
        [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$TEST_DIR/refused-integration.md" ]]
        mv "$path" "$saved.changed"
        mv "$saved" "$path"
    done
    capture_streams bash "$APR_SCRIPT" robot integrate "$APR_SALVAGE_TARGET" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(jq -r .data.prompt <<< "$CAPTURED_STDOUT") == "$expected_prompt" ]]
    terminal_salvage_original_unchanged
    [[ $(cat "$APR_CLI_COUNT") -eq 1 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 2 ]]
}

@test "recovered integration: a mismatch observed during salvage blocks integration while preserving the collectible answer" {
    terminal_salvage_fixture
    local directory="$APR_SALVAGE_DIRECTORY" terminal="$APR_SALVAGE_DIRECTORY/terminal.meta.json"
    local readme="$directory/inputs/readme/README.md" spec="$directory/inputs/spec/SPECIFICATION.md"
    local preview="$TEST_DIR/integration-preview.json" report composer_hash path
    # Build the fixture's preview observation from its actual retained inputs.
    # The production comparator establishes the expected composer bytes.
    {
        jq -jRs 'sub("\\s+\\z";"")' < "$directory/inputs/prompt.txt"
        printf '\n'
        for path in "$readme" "$spec"; do
            printf '\n### File: %s\n\140\140\140\140md\n' "$path"
            cat "$path"
            printf '\140\140\140\140\n'
        done
    } | jq -Rs '{engine:"browser",attachments:[],inlineFileCount:2,composerText:rtrimstr("\n")}' > "$preview"
    APR_REPLAY_FILE_ARGS=(--file "$readme" --file "$spec")
    report=$(apr_compare_composer "$directory/inputs/prompt.txt" 200000 < "$preview")
    jq -e '.status=="matched"' <<< "$report"
    composer_hash=$(jq -j .composerText "$preview" | document_sha256_stdin)
    jq --argjson preview "$report" --arg hash "$composer_hash" \
        '.trust.composer_preview=($preview+{composer_sha256:$hash})' "$terminal" > "$TEST_DIR/integration-preview-terminal.json"
    ledger_validate < "$TEST_DIR/integration-preview-terminal.json"
    chmod u+w "$terminal"
    cp "$TEST_DIR/integration-preview-terminal.json" "$terminal"
    cp "$TEST_DIR/integration-preview-terminal.json" .apr/rounds/default/round_1.meta.json
    local session_dir="$ORACLE_HOME_DIR/sessions/$APR_SALVAGE_SESSION" transcript transcript_hash transcript_bytes
    mkdir -p "$session_dir/artifacts"
    transcript="$session_dir/artifacts/transcript.md"
    {
        printf '# Oracle Browser Transcript\n\nConversation: https://chatgpt.com/c/salvage\n\n## Prompt\n\n'
        jq -j .composerText "$preview"
        printf '\nInstructions added after the verified preview.'
        printf '\n\n## Answer\n\n'
        jq -jRs 'sub("\\s+\\z";"")' < "$APR_SALVAGE_EXPECTED"
        printf '\n'
    } > "$transcript"
    transcript_hash=$(document_sha256_stdin < "$transcript")
    transcript_bytes=$(wc -c < "$transcript")
    jq --arg path "$transcript" --arg hash "$transcript_hash" --argjson bytes "$transcript_bytes" '
        .status="completed" | .artifacts=[{kind:"transcript",path:$path,sizeBytes:$bytes,sha256:$hash,
            mimeType:"text/markdown",sourceUrl:"https://chatgpt.com/c/salvage",validation:{ok:true}}]
    ' "$session_dir/meta.json" > "$TEST_DIR/integration-transcript-session.json"
    cp "$TEST_DIR/integration-transcript-session.json" "$session_dir/meta.json"
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_SALVAGE_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]] || { printf '%s\n' "$CAPTURED_STDOUT" "$CAPTURED_STDERR"; return 1; }
    jq -e --arg hash "$transcript_hash" '.ok and .data.trust.composer_transcript.status=="mismatch" and
        .data.trust.composer_transcript.artifact_sha256==$hash' <<< "$CAPTURED_STDOUT"
    jq -e '.trust.composer_transcript==null' "$terminal"
    mv "$ORACLE_HOME_DIR/sessions" "$ORACLE_HOME_DIR/sessions.pruned"
    export APR_SALVAGE_MODE=blocked
    capture_streams bash "$APR_SCRIPT" robot result "$APR_SALVAGE_TARGET" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --rawfile answer "$APR_SALVAGE_EXPECTED" '.ok and .data.answer.content==$answer and
        .data.trust.composer_transcript.status=="mismatch"' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" integrate "$APR_SALVAGE_TARGET" --quiet
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]
    capture_streams bash "$APR_SCRIPT" robot integrate "$APR_SALVAGE_TARGET" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="config_error" and .data.prompt==null' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/integration-preview-terminal.json" "$terminal"
    cmp "$TEST_DIR/integration-preview-terminal.json" .apr/rounds/default/round_1.meta.json
    [[ $(cat "$APR_CLI_COUNT") -eq 1 && $(wc -l < "$APR_SALVAGE_CALLS") -eq 2 && ! -e "$APR_SALVAGE_NETWORK" ]]
}
