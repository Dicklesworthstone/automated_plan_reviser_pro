#!/usr/bin/env bats
# Pool probes are deterministic local fixtures; no remote review is submitted.
load '../helpers/test_helper'

setup() {
    setup_test_environment
    cd "$TEST_PROJECT" || return
    setup_test_workflow default
    mkdir -p "$TEST_DIR/bin"
    export APR_NO_NPX=1 APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=1
    export APR_BUSY_WAIT_SECONDS=0 APR_INITIAL_BACKOFF=0
    export APR_POOL_STATE="$TEST_DIR/hosts.json" APR_POOL_PROBES="$TEST_DIR/probes"
    export APR_POOL_REVIEWS="$TEST_DIR/reviews" APR_POOL_PROVIDER_CALLS="$TEST_DIR/provider-calls"
    export ORACLE_REMOTE_POOL='first.test:9333,second.test:9333'
    export ORACLE_REMOTE_TOKEN='fixture-pool-token-do-not-persist'
    unset ORACLE_REMOTE_HOST APR_POOL_RETRY APR_POOL_BUSY APR_POOL_ADVANCE APR_POOL_BLOCK APR_POOL_DIRECT
    printf '%s\n' '{"first.test:9333":"busy","second.test:9333":"available"}' > "$APR_POOL_STATE"
    cat > "$TEST_DIR/bin/curl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ "${APR_POOL_BLOCK:-0}" != 1 ]] || exit 95
host=''
for argument in "$@"; do
    [[ "$argument" != *"$ORACLE_REMOTE_TOKEN"* ]] || exit 96
    case "$argument" in http://*/health) host="${argument#http://}"; host="${host%/health}" ;; esac
done
IFS= read -r header
[[ "$header" == "Authorization: Bearer $ORACLE_REMOTE_TOKEN" && -n "$host" ]] || exit 97
printf '%s\n' "$host" >> "$APR_POOL_PROBES"
state=$(jq -r --arg host "$host" '.[$host] // "down"' "$APR_POOL_STATE")
case "$state" in
    down) exit 7 ;;
    auth) printf '%s\n401' "$ORACLE_REMOTE_TOKEN"; exit 0 ;;
    invalid) printf '%s\n200' '{"ok":true}'; exit 0 ;;
    unknown) printf '%s\n200' '{"ok":true,"version":"0.20.0","uptimeSeconds":12}'; exit 0 ;;
    busy) active=1 ;;
    available) active=0 ;;
    *) exit 99 ;;
esac
printf '{"ok":true,"version":"0.20.0","uptimeSeconds":12,"activeRuns":%s,"maxConcurrentRuns":1}\n200' "$active"
SH
    cat > "$TEST_DIR/bin/oracle" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ "${APR_POOL_BLOCK:-0}" != 1 ]] || exit 95
printf '%s\n' "${1:-}" >> "$APR_POOL_PROVIDER_CALLS"
case "${1:-}" in
    --version) printf 'oracle 0.20.0\n'; exit 0 ;;
    --help) printf '%s\n' '--engine --notify --browser-attachments --write-output'; exit 0 ;;
    status) exit 0 ;;
    session) exit 19 ;;
esac
for argument in "$@"; do [[ "$argument" != --render ]] || exit 0; done
# Model a conflicting Oracle config: only explicit CLI routing can override it.
host='wrong-config.test:9333' token='wrong-config-token' output=''
if [[ "${APR_POOL_DIRECT:-0}" == 1 ]]; then host="$ORACLE_REMOTE_HOST"; token="$ORACLE_REMOTE_TOKEN"; fi
while [[ $# -gt 0 ]]; do
    case "$1" in
        --remote-host) [[ "${APR_POOL_DIRECT:-0}" != 1 ]] || exit 94; host="$2"; shift ;;
        --remote-token) token="$2"; shift ;;
        --write-output) output="$2"; shift ;;
    esac
    shift
done
[[ "$token" == "$ORACLE_REMOTE_TOKEN" && "$host" != wrong-config.test:9333 && -n "$output" ]] || exit 94
printf '%s\n' "$host" >> "$APR_POOL_REVIEWS"
if [[ "${APR_POOL_BUSY:-0}" == 1 ]]; then
    printf 'ERROR: busy\n' >&2
    exit 1
fi
if [[ "${APR_POOL_RETRY:-0}" == 1 && $(wc -l < "$APR_POOL_REVIEWS") -eq 1 ]]; then
    printf '%s\n' '{"first.test:9333":"available","second.test:9333":"down"}' > "$APR_POOL_STATE"
    printf 'Temporary provider failure\n' >&2
    exit 1
fi
for ((line=0;line<100;line++)); do
    printf 'A complete useful review with architecture and integration feedback.\n'
done > "$output"
if [[ "${APR_POOL_ADVANCE:-0}" == 1 ]]; then
    printf '%s\n' '{"first.test:9333":"available","second.test:9333":"busy"}' > "$APR_POOL_STATE"
fi
SH
    chmod +x "$TEST_DIR/bin/curl" "$TEST_DIR/bin/oracle"
    export PATH="$TEST_DIR/bin:$PATH"
}

pool_run() {
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    if [[ "$CAPTURED_STATUS" -ne 0 ]]; then
        printf '%s\n' "$CAPTURED_STDERR" >&2
        return 1
    fi
}

@test "remote pool: selects available host and explicitly overrides Oracle config routing" {
    pool_run
    [[ $(cat "$APR_POOL_REVIEWS") == second.test:9333 ]]
    jq -e '
      .state=="finished" and .execution.attempts_count==1 and
      .invocation.remote_host=="second.test:9333" and
      .invocation.remote_pool.hosts==["first.test:9333","second.test:9333"] and
      .invocation.remote_pool.selection_reason=="available" and
      (.invocation.remote_pool.observations|map(.capacity))==["busy","available"] and
      (.invocation.oracle_flags_used|index("--remote-host"))!=null and
      (.invocation.oracle_flags_used|index("--remote-token"))!=null
    ' .apr/rounds/default/round_1.meta.json
    [[ "$CAPTURED_STDOUT$CAPTURED_STDERR" != *"$ORACLE_REMOTE_TOKEN"* ]]
    ! grep -rF -- "$ORACLE_REMOTE_TOKEN" .apr
}

@test "remote pool: unavailable and unknown first hosts do not hide an available later host" {
    printf '%s\n' '{"first.test:9333":"down","second.test:9333":"available"}' > "$APR_POOL_STATE"
    pool_run
    jq -e '.invocation.remote_pool.observations[0].code=="network_error"' .apr/rounds/default/round_1.meta.json
    printf '%s\n' '{"first.test:9333":"unknown","second.test:9333":"available"}' > "$APR_POOL_STATE"
    capture_streams bash "$APR_SCRIPT" run 2 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.invocation.remote_pool.selected_host=="second.test:9333" and .invocation.remote_pool.observations[0].capacity=="unknown"' .apr/rounds/default/round_2.meta.json
}

@test "remote pool: authenticated unknown capacity is an explicit fallback" {
    printf '%s\n' '{"first.test:9333":"unknown","second.test:9333":"busy"}' > "$APR_POOL_STATE"
    pool_run
    [[ $(cat "$APR_POOL_REVIEWS") == first.test:9333 ]]
    jq -e '.invocation.remote_pool.selection_reason=="unknown"' .apr/rounds/default/round_1.meta.json
    capture_streams bash "$APR_SCRIPT" doctor --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.checks|any(.id=="remote_capacity" and .status=="warning")' <<< "$CAPTURED_STDOUT"
}

@test "remote pool: all unreachable hosts fail before production and retain probe evidence" {
    printf '%s\n' '{"first.test:9333":"down","second.test:9333":"down"}' > "$APR_POOL_STATE"
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 10 && ! -e "$APR_POOL_REVIEWS" ]]
    jq -e '.code=="network_error" and .data.remote_pool.selected_host==null and (.data.remote_pool.observations|length)==2' <<< "$CAPTURED_STDOUT"
    jq -e '.state=="failed" and .outcome.code=="network_error" and .outcome.oracle_exit_code==null and .execution.attempts_count==0 and .invocation.remote_pool.selection_reason=="unavailable"' .apr/rounds/default/round_1.meta.json
}

@test "remote pool: auth and malformed health fail with sanitized configuration errors" {
    printf '%s\n' '{"first.test:9333":"auth","second.test:9333":"invalid"}' > "$APR_POOL_STATE"
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_POOL_REVIEWS" ]]
    jq -e '.code=="config_error" and (.data.remote_pool.observations|all(.code=="config_error"))' <<< "$CAPTURED_STDOUT"
    [[ "$CAPTURED_STDOUT$CAPTURED_STDERR" != *"$ORACLE_REMOTE_TOKEN"* ]]
    ! grep -rF -- "$ORACLE_REMOTE_TOKEN" .apr
}

@test "remote pool: invalid configuration and missing token never probe a host" {
    local pool
    for pool in 'first.test:9333,' ',first.test:9333' 'first.test:9333,,second.test:9333' \
        'first.test:9333,first.test:9333' 'user:secret@first.test:9333' 'first.test:0' 'first.test:65536' \
        'first.test:9333/path' 'münchen.test:9333' $'first.test:9333\n'; do
        capture_streams env ORACLE_REMOTE_POOL="$pool" bash "$APR_SCRIPT" doctor --json
        [[ "$CAPTURED_STATUS" -eq 4 ]]
    done
    capture_streams env ORACLE_REMOTE_HOST=explicit.test:9333 bash "$APR_SCRIPT" doctor --json
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    capture_streams env ORACLE_REMOTE_TOKEN= bash "$APR_SCRIPT" doctor --json
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_POOL_PROBES" && ! -e "$APR_POOL_REVIEWS" ]]
    local index oversized=''
    for ((index=0;index<17;index++)); do oversized+="host$index.test:9333,"; done
    capture_streams env ORACLE_REMOTE_POOL="${oversized%,}" bash "$APR_SCRIPT" doctor --json
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_POOL_PROBES" ]]
}

@test "remote pool: ordered IPv6 and surrounding spaces normalize without exposing tokens" {
    export ORACLE_REMOTE_POOL=' [::1]:9333 , second.test:9333 '
    printf '%s\n' '{"[::1]:9333":"available","second.test:9333":"busy"}' > "$APR_POOL_STATE"
    pool_run
    [[ $(cat "$APR_POOL_REVIEWS") == '[::1]:9333' ]]
    jq -e '.invocation.remote_pool.hosts==["[::1]:9333","second.test:9333"]' .apr/rounds/default/round_1.meta.json
}

@test "remote pool: completed work resumes offline with token absent and preserved routing" {
    pool_run
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/ledger.before"
    cp "$APR_POOL_PROVIDER_CALLS" "$TEST_DIR/calls.before"
    cp "$APR_POOL_PROBES" "$TEST_DIR/probes.before"
    export APR_POOL_BLOCK=1
    unset ORACLE_REMOTE_TOKEN
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.reused and .data.execution.attempts_count==0 and .data.remote_pool.selected_host=="second.test:9333"' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/ledger.before" .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/calls.before" "$APR_POOL_PROVIDER_CALLS"
    cmp "$TEST_DIR/probes.before" "$APR_POOL_PROBES"
    capture_streams env ORACLE_REMOTE_POOL='second.test:9333,first.test:9333' bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.data.kind=="resume_mismatch"' <<< "$CAPTURED_STDOUT"
    capture_streams env ORACLE_REMOTE_POOL= ORACLE_REMOTE_HOST=second.test:9333 bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    cmp "$TEST_DIR/calls.before" "$APR_POOL_PROVIDER_CALLS"
}

@test "remote pool: retry never reselects after a producer may have accepted work" {
    export APR_POOL_RETRY=1 APR_MAX_RETRIES=2
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    [[ $(wc -l < "$APR_POOL_PROBES") -eq 2 && $(wc -l < "$APR_POOL_REVIEWS") -eq 2 ]]
    [[ $(sort -u "$APR_POOL_REVIEWS") == second.test:9333 ]]
    jq -e '.execution.attempts_count==2 and .execution.retries_count==1 and .invocation.remote_pool.selected_host=="second.test:9333"' .apr/rounds/default/round_1.meta.json
}

@test "remote pool: queue selects independently for each new round and reuses completed work offline" {
    export APR_POOL_ADVANCE=1
    capture_streams bash "$APR_SCRIPT" robot queue add 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot queue add 2 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot queue run --until-empty --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.counts.done==2' <<< "$CAPTURED_STDOUT"
    [[ $(sed -n '1p' "$APR_POOL_REVIEWS") == second.test:9333 ]]
    [[ $(sed -n '2p' "$APR_POOL_REVIEWS") == first.test:9333 ]]
    cp "$APR_POOL_PROBES" "$TEST_DIR/probes.before"
    export APR_POOL_BLOCK=1
    unset ORACLE_REMOTE_TOKEN
    capture_streams bash "$APR_SCRIPT" robot queue add 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.entries|any(.round==1 and .reused==true)' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/probes.before" "$APR_POOL_PROBES"
    [[ $(wc -l < "$APR_POOL_REVIEWS") -eq 2 ]]
}

@test "remote pool: enqueue reserves a FIFO place without launching on a fully occupied pool" {
    printf '%s\n' '{"first.test:9333":"busy","second.test:9333":"busy"}' > "$APR_POOL_STATE"
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.status=="queued" and .data.reason=="remote_pool_busy" and .data.oracle_exit==null' <<< "$CAPTURED_STDOUT"
    local id run_id
    id=$(jq -r .data.queue_entry_id <<< "$CAPTURED_STDOUT")
    run_id=$(jq -r .data.run_id <<< "$CAPTURED_STDOUT")
    [[ ! -e "$APR_POOL_REVIEWS" ]]
    jq -e --arg id "$id" '.inputs.status=="complete" and .outcome.code=="busy" and .outcome.oracle_exit_code==null and
        .oracle_failure_kind=="remote_pool_busy" and .execution.attempts_count==0 and .deferred_queue_entry_id==$id and
        (.invocation.remote_pool.observations|length)==2' ".apr/runs/default/$run_id/terminal.meta.json"
    capture_streams bash "$APR_SCRIPT" robot queue status --compact
    jq -e --arg id "$id" '.data.entries|length==1 and .[0].entry_id==$id and .[0].status=="queued"' <<< "$CAPTURED_STDOUT"
    printf '%s\n' '{"first.test:9333":"busy","second.test:9333":"available"}' > "$APR_POOL_STATE"
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.counts.done==1' <<< "$CAPTURED_STDOUT"
    [[ $(cat "$APR_POOL_REVIEWS") == second.test:9333 ]]
}

@test "remote pool: unknown capacity still tries the eligible host before deferring" {
    printf '%s\n' '{"first.test:9333":"busy","second.test:9333":"unknown"}' > "$APR_POOL_STATE"
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and (.data.status=="running" or .data.status=="completed")' <<< "$CAPTURED_STDOUT"
    [[ $(cat "$APR_POOL_REVIEWS") == second.test:9333 ]]
}

@test "remote pool: all busy hosts preserve existing queue busy behavior" {
    printf '%s\n' '{"first.test:9333":"busy","second.test:9333":"busy"}' > "$APR_POOL_STATE"
    export APR_POOL_BUSY=1
    capture_streams bash "$APR_SCRIPT" robot queue add 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e '.code=="busy" and .data.counts.running==1 and .data.counts.queued==0 and .data.counts.failed==0 and any(.data.entries[];.waiting_code=="busy")' <<< "$CAPTURED_STDOUT"
    jq -e '.outcome.code=="busy" and .oracle_failure_kind=="busy" and .execution.attempts_count==1 and .invocation.remote_pool.selection_reason=="busy"' .apr/rounds/default/round_1.meta.json
    [[ $(cat "$APR_POOL_REVIEWS") == first.test:9333 ]]
}

@test "remote pool: replay and execution stats report retained selection without network probes" {
    pool_run
    cp "$APR_POOL_PROBES" "$TEST_DIR/probes.before"
    export APR_POOL_BLOCK=1 ORACLE_REMOTE_POOL='elsewhere.test:9333'
    unset ORACLE_REMOTE_TOKEN
    capture_streams bash "$APR_SCRIPT" robot replay 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.remote_pool.selected_host=="second.test:9333" and .data.remote_pool.hosts==["first.test:9333","second.test:9333"]' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" stats --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '..|objects|select(.remote_pool?.selected_host=="second.test:9333")' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/probes.before" "$APR_POOL_PROBES"
}

@test "remote pool: singular remote configuration retains its existing unprobed path" {
    unset ORACLE_REMOTE_POOL
    export ORACLE_REMOTE_HOST=first.test:9333 APR_POOL_DIRECT=1
    pool_run
    [[ $(cat "$APR_POOL_REVIEWS") == first.test:9333 && ! -e "$APR_POOL_PROBES" ]]
    jq -e '.invocation.remote_host=="first.test:9333" and
        (.invocation|has("remote_pool")|not) and
        (.invocation.oracle_flags_used|index("--remote-host"))==null' .apr/rounds/default/round_1.meta.json
    cp "$APR_POOL_PROVIDER_CALLS" "$TEST_DIR/calls.before"
    export APR_POOL_BLOCK=1
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.reused and .data.remote_pool==null' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/calls.before" "$APR_POOL_PROVIDER_CALLS"
}
