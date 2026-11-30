#!/usr/bin/env bats
# The standalone driver runs the complete recovery command and imports APR's
# production policies. Its isolated Oracle process never starts a model review.
load '../helpers/test_helper.bash'

setup() {
    setup_test_environment
    load_apr_functions
    setup_test_workflow default
    export APR_NO_NPX=1 APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=1
    export ORACLE_HOME_DIR="$TEST_DIR/oracle-home"
    export APR_ORPHAN_CALLS="$TEST_DIR/harvest-calls" APR_ORPHAN_MODE=complete APR_ORPHAN_BLOCK=0
    export APR_ORPHAN_NETWORK="$TEST_DIR/network-calls" APR_ORPHAN_SESSION=orphan-exact-session
    mkdir -p "$TEST_DIR/provider-bin" "$ORACLE_HOME_DIR/sessions"
    cat > "$TEST_DIR/provider-bin/oracle" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
jq -nc --args '$ARGS.positional' -- "$@" >> "$APR_ORPHAN_CALLS"
[[ "$APR_ORPHAN_BLOCK" != 1 ]] || exit 91
[[ "$#" -eq 5 && "$1" == session && "$2" == "$APR_ORPHAN_SESSION" && "$3" == --harvest && "$4" == --write-output ]] || exit 92
output="$5"
[[ "$output" == "$APR_ORPHAN_DIRECTORY"/orphan-recovery.*/harvest.md ]] || exit 93
session="$APR_ORPHAN_SESSION" state=completed identity=matched
case "$APR_ORPHAN_MODE" in
    wrong_session) session=another-session ;;
    running) state=running ;;
    unverified) identity=unverified ;;
esac
printf 'Session: %s\nState: %s\nCapture identity: %s\n---\n' "$session" "$state" "$identity"
case "$APR_ORPHAN_MODE" in
    failed) printf 'Transport interrupted.\n' >&2; exit 7 ;;
    partial) printf 'Incomplete captured answer' > "$output" ;;
    symlink) ln -s "$APR_ORPHAN_EXPECTED" "$output" ;;
    changed_session)
        jq '.browser.runtime.conversationId="different-conversation"' "$APR_ORPHAN_METADATA" > "$TEST_DIR/changed-session.json"
        cp "$TEST_DIR/changed-session.json" "$APR_ORPHAN_METADATA"
        cp "$APR_ORPHAN_EXPECTED" "$output" ;;
    changed_marker)
        printf 'another-producer\n' >> "$APR_ORPHAN_DIRECTORY/oracle-session-start"
        cp "$APR_ORPHAN_EXPECTED" "$output" ;;
    changed_inputs)
        chmod u+w "$APR_ORPHAN_DIRECTORY/inputs/readme/README.md"
        printf 'Changed retained inputs.\n' >> "$APR_ORPHAN_DIRECTORY/inputs/readme/README.md"
        cp "$APR_ORPHAN_EXPECTED" "$output" ;;
    changed_canonical)
        jq '.owner_pid=2147483646' .apr/rounds/default/round_1.meta.json > "$TEST_DIR/changed-canonical.json"
        cp "$TEST_DIR/changed-canonical.json" .apr/rounds/default/round_1.meta.json
        cp "$APR_ORPHAN_EXPECTED" "$output" ;;
    *) cp "$APR_ORPHAN_EXPECTED" "$output" ;;
esac
EOF
    cat > "$TEST_DIR/provider-bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$APR_ORPHAN_NETWORK"
exit 94
EOF
    chmod +x "$TEST_DIR/provider-bin/oracle" "$TEST_DIR/provider-bin/curl"
    export PATH="$TEST_DIR/provider-bin:$PATH"
}

teardown() {
    release_lock
    teardown_test_environment
}

# Build the exact started record/input bundle using production writers. The
# Oracle fixture permits harvest only, so any accidental new review fails.
orphan_fixture() {
    local validation manifest prompt expected candidate
    local -a oracle_arguments=()
    acquire_lock default 1
    validation=$(validate_workflow_local default 1 false)
    jq -e .valid <<< "$validation" >/dev/null
    APR_RUN_VALIDATION="$validation"; APR_RUN_WORKFLOW=default; APR_RUN_ROUND=1
    apr_run_begin default 1 apr-default-round-1 .apr/workflows/default.yaml .apr/rounds/default/round_1.md
    manifest=$(jq -c .resolved.manifest <<< "$validation")
    prompt=$(build_revision_prompt false .apr/workflows/default.yaml "$manifest")
    expected=$(jq -c '.resolved | {readme:.readme_path,spec:.spec_path,implementation:.implementation_path,
        model,thinking_time,output_dir,impl_every_n}' <<< "$validation")
    apr_capture_replay_bundle .apr/workflows/default.yaml "$manifest" "$prompt" "$expected"
    oracle_arguments=(--engine browser -m '5.2 Thinking' --write-output "$APR_RUN_OUTPUT")
    if [[ "${#APR_REMOTE_ARGS[@]}" -gt 0 ]]; then oracle_arguments+=("${APR_REMOTE_ARGS[@]}"); fi
    oracle_arguments+=(-p "$prompt")
    ledger_bind_inputs "$manifest" "$prompt" README.md SPECIFICATION.md IMPLEMENTATION.md '5.2 Thinking' heavy \
        "${oracle_arguments[@]}"
    APR_RUN_ACTIVE=true
    APR_ATTEMPTS_COUNT=2; APR_RETRIES_COUNT=1; APR_RETRY_REASONS='["oracle_error"]'
    APR_BUSY_WAIT_COUNT=1; APR_BUSY_WAIT_TOTAL_MS=1000
    ledger_checkpoint_execution
    candidate=$(mktemp "$APR_LEDGER_DIR/orphan-owner.XXXXXX")
    jq '.owner_pid=2147483647' "$APR_LEDGER_RECORD" > "$candidate"
    ledger_publish "$candidate"
    APR_LEDGER_RECORD="$candidate"; APR_RUN_ACTIVE=false
    export APR_ORPHAN_DIRECTORY="$APR_LEDGER_DIR" APR_ORPHAN_ID="$APR_LEDGER_RUN_ID"
    APR_ORPHAN_DIRECTORY=$(cd "$APR_ORPHAN_DIRECTORY" && pwd -P)
    export APR_ORPHAN_REFERENCE="run:default:$APR_ORPHAN_ID"
    oracle_session_snapshot "$APR_ORPHAN_DIRECTORY/oracle-session-start"
    export APR_ORPHAN_METADATA="$ORACLE_HOME_DIR/sessions/$APR_ORPHAN_SESSION/meta.json"
    mkdir -p "${APR_ORPHAN_METADATA%/*}"
    jq -nc --arg id "$APR_ORPHAN_SESSION" --arg destination "$APR_RUN_OUTPUT" --arg stamp "$(iso_timestamp)" '
        {id:$id,createdAt:$stamp,mode:"browser",status:"completed",options:{writeOutputPath:$destination},
         browser:{runtime:{conversationId:"bound-orphan-conversation",submittedPromptHash:"bound-prompt"}}}
    ' > "$APR_ORPHAN_METADATA"
    printf 'The producer had not yet captured the completed review' > "$APR_RUN_OUTPUT"
    export APR_ORPHAN_EXPECTED="$TEST_DIR/complete-answer.md"
    for ((line=0;line<100;line++)); do printf 'Completed architecture review recommendation %s from the bound conversation.\n' "$line"; done > "$APR_ORPHAN_EXPECTED"
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/original-started.json"
    release_lock
}

@test "retained-run recovery CLI preserves identity and artifacts" {
    run bash "$BATS_TEST_DIRNAME/../regression/recover_oracle_run.sh"
    printf '%s\n' "$output"
    [[ "$status" -eq 0 ]]
}

@test "orphan recovery: public command completes the original run and preserves input and retry provenance" {
    orphan_fixture
    # Submitted inputs remain authoritative even after the live requirements change.
    printf 'New live requirements.\n' > README.md
    export APR_CHECK_UPDATES=1
    capture_streams bash "$APR_SCRIPT" recover "$APR_ORPHAN_REFERENCE" --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$APR_ORPHAN_ID" '.status=="completed" and .run_id==$id and .recovered and (.reused|not) and
        .new_producer_attempts==0 and .execution.attempts_count==2 and .execution.retries_count==1 and
        .recovery.execution_counters_source=="launch_checkpoint"' <<< "$CAPTURED_STDOUT"
    cmp "$APR_ORPHAN_EXPECTED" .apr/rounds/default/round_1.md
    cmp "$APR_ORPHAN_DIRECTORY/terminal.meta.json" .apr/rounds/default/round_1.meta.json
    jq -e --slurpfile before "$TEST_DIR/original-started.json" '.state=="finished" and .outcome.ok and
        .outcome.oracle_exit_code==null and .recovery.oracle_exit_code==0 and .inputs==$before[0].inputs and
        .execution==$before[0].execution and .replay==$before[0].replay' "$APR_ORPHAN_DIRECTORY/terminal.meta.json"
    [[ $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 && ! -e "$APR_ORPHAN_NETWORK" ]]
    jq -e '.[0]=="session" and .[2]=="--harvest"' "$APR_ORPHAN_CALLS"
    jq -e '.rounds[0].run_id!=null and .rounds[0].documents.readme.char_count>25' .apr/analytics/default/metrics.json
}

@test "orphan recovery: completed recovery is idempotent offline after Oracle prunes its sessions" {
    orphan_fixture
    bash "$APR_SCRIPT" recover "$APR_ORPHAN_REFERENCE" --json > "$TEST_DIR/first.json"
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/finished.json"
    mv "$ORACLE_HOME_DIR/sessions" "$ORACLE_HOME_DIR/sessions.pruned"
    export APR_ORPHAN_BLOCK=1 APR_CHECK_UPDATES=1
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.reused and .data.recovered and .data.new_producer_attempts==0' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/finished.json" .apr/rounds/default/round_1.meta.json
    [[ $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 && ! -e "$APR_ORPHAN_NETWORK" ]]
}

@test "orphan recovery: verified completed retry restores missing analytics from saved inputs offline" {
    orphan_fixture
    bash "$APR_SCRIPT" recover "$APR_ORPHAN_REFERENCE" --json > "$TEST_DIR/first.json"
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/finished.json"
    mv .apr/analytics/default/metrics.json "$TEST_DIR/metrics-before-interruption.json"
    printf 'Changed live document.\n' > README.md
    export APR_ORPHAN_BLOCK=1
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 ]]
    jq -e '.ok and .data.reused' <<< "$CAPTURED_STDOUT"
    jq -e --arg id "$APR_ORPHAN_ID" --slurpfile before "$TEST_DIR/metrics-before-interruption.json" '
        .rounds[0].run_id==$id and .rounds[0].documents==$before[0].rounds[0].documents and
        .rounds[0].execution==$before[0].rounds[0].execution
    ' .apr/analytics/default/metrics.json
    cmp "$TEST_DIR/finished.json" .apr/rounds/default/round_1.meta.json
    cmp "$APR_ORPHAN_EXPECTED" .apr/rounds/default/round_1.md
}

@test "orphan recovery: a queue blocked by a dead worker reconciles the recovered original run" {
    queue_append_event default enqueue orphan-request '{"round":1,"include_impl":false}' >/dev/null
    queue_append_event default start orphan-request "$(jq -nc --arg stamp "$(iso_timestamp)" '{runner_id:"old-runner",started_at:$stamp}')" >/dev/null
    export APR_QUEUE_ENTRY_ID=orphan-request
    orphan_fixture
    unset APR_QUEUE_ENTRY_ID
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 12 && ! -e "$APR_ORPHAN_CALLS" ]]
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$APR_ORPHAN_ID" '.ok and .data.counts.done==1 and .data.entries[0].run_id==$id and
        .data.entries[0].execution.attempts_count==2' <<< "$CAPTURED_STDOUT"
    [[ $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 ]]
}

@test "orphan recovery: legacy records retain honest incomplete counters instead of inventing an exit" {
    orphan_fixture
    jq 'del(.execution_checkpoint) | .execution={attempts_count:0,retries_count:0,busy_wait_count:0,busy_wait_total_ms:0,retry_reasons:[]}' \
        "$TEST_DIR/original-started.json" > "$TEST_DIR/legacy-started.json"
    cp "$TEST_DIR/legacy-started.json" .apr/rounds/default/round_1.meta.json
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.recovery.execution_counters_source=="legacy_record" and
        .data.execution.attempts_count==0 and .data.recovery.producer_exit_unobserved' <<< "$CAPTURED_STDOUT"
    jq -e '.outcome.oracle_exit_code==null' .apr/rounds/default/round_1.meta.json
}

@test "orphan recovery: live worker and held round lock both refuse without contacting Oracle" {
    orphan_fixture
    jq --argjson pid "${BASHPID:-$$}" '.owner_pid=$pid' "$TEST_DIR/original-started.json" > "$TEST_DIR/live-started.json"
    cp "$TEST_DIR/live-started.json" .apr/rounds/default/round_1.meta.json
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 12 && ! -e "$APR_ORPHAN_CALLS" ]]
    jq -e '.code=="busy"' <<< "$CAPTURED_STDOUT"
    cp "$TEST_DIR/original-started.json" .apr/rounds/default/round_1.meta.json
    acquire_lock default 1
    capture_streams bash "$APR_SCRIPT" recover "$APR_ORPHAN_REFERENCE" --json
    [[ "$CAPTURED_STATUS" -eq 12 && ! -e "$APR_ORPHAN_CALLS" ]]
    release_lock
    cmp "$TEST_DIR/original-started.json" .apr/rounds/default/round_1.meta.json
}

@test "orphan recovery: invalid references and preview flags never harvest" {
    orphan_fixture
    local reference
    for reference in 'run:../default:round_1.ABC123' 'run:default:round_01.ABC123' 'default' 'run:default:round_1.ABC123:extra'; do
        capture_streams bash "$APR_SCRIPT" robot recover "$reference" --compact
        [[ "$CAPTURED_STATUS" -eq 2 ]]
    done
    capture_streams bash "$APR_SCRIPT" recover "$APR_ORPHAN_REFERENCE" --dry-run
    [[ "$CAPTURED_STATUS" -eq 2 && ! -e "$APR_ORPHAN_CALLS" ]]
}

@test "orphan recovery: ambiguous session binding and changed saved inputs fail before harvesting" {
    orphan_fixture
    mkdir -p "$ORACLE_HOME_DIR/sessions/another-session"
    jq '.id="another-session"' "$APR_ORPHAN_METADATA" > "$ORACLE_HOME_DIR/sessions/another-session/meta.json"
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_ORPHAN_CALLS" ]]
    mv "$ORACLE_HOME_DIR/sessions/another-session" "$ORACLE_HOME_DIR/ambiguous-session-retained"
    chmod u+w "$APR_ORPHAN_DIRECTORY/inputs/readme/README.md"
    printf 'Changed captured requirement.\n' >> "$APR_ORPHAN_DIRECTORY/inputs/readme/README.md"
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_ORPHAN_CALLS" ]]
    cmp "$TEST_DIR/original-started.json" .apr/rounds/default/round_1.meta.json
}

@test "orphan recovery: wrong remote authority and unrelated occupied output are refused before harvesting" {
    orphan_fixture
    capture_streams env ORACLE_REMOTE_HOST=another-host:9222 bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_ORPHAN_CALLS" ]]
    printf 'A separately-owned answer.\n' > .apr/rounds/default/round_1.md
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 12 && ! -e "$APR_ORPHAN_CALLS" ]]
    [[ $(cat .apr/rounds/default/round_1.md) == 'A separately-owned answer.' ]]
    cmp "$TEST_DIR/original-started.json" .apr/rounds/default/round_1.meta.json
}

@test "orphan recovery: pool routing survives checkpoints and recovery without reselection or credential persistence" {
    export ORACLE_REMOTE_POOL='first.test:9333,second.test:9333'
    export ORACLE_REMOTE_HOST=second.test:9333 ORACLE_REMOTE_TOKEN=fixture-original-pool-token
    APR_REMOTE_ARGS=(--remote-host "$ORACLE_REMOTE_HOST" --remote-token "$ORACLE_REMOTE_TOKEN")
    APR_REMOTE_ROUTING=$(jq -nc '
        {schema_version:"1.0.0",hosts:["first.test:9333","second.test:9333"],
         selected_host:"second.test:9333",selection_reason:"available",observations:[
           {host:"first.test:9333",code:"ok",detail:"Authenticated Oracle health response",hint:"",capacity:"busy",version:"0.20.0"},
           {host:"second.test:9333",code:"ok",detail:"Authenticated Oracle health response",hint:"",capacity:"available",version:"0.20.0"}]}
    ')
    orphan_fixture
    # Harvest uses Oracle's saved session transport, not a new service-pool
    # selection. A changed pool and current service config cannot reroute it.
    printf '%s\n' '{"browser":{"remoteHost":"wrong-config.test:9333","remoteToken":"wrong-config-token"}}' \
        > "$ORACLE_HOME_DIR/config.json"
    export ORACLE_REMOTE_POOL='another.test:9333' ORACLE_REMOTE_TOKEN=fixture-restored-pool-token
    capture_streams env ORACLE_REMOTE_HOST=first.test:9333 bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_ORPHAN_CALLS" && ! -e "$APR_ORPHAN_NETWORK" ]]
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 && ! -e "$APR_ORPHAN_NETWORK" ]]
    jq -e '.ok and .data.new_producer_attempts==0 and .data.execution.attempts_count==2' <<< "$CAPTURED_STDOUT"
    jq -e --slurpfile before "$TEST_DIR/original-started.json" '
        .state=="finished" and .invocation==$before[0].invocation and .execution==$before[0].execution and
        .invocation.remote_host=="second.test:9333" and .invocation.remote_pool.selected_host=="second.test:9333"
    ' .apr/rounds/default/round_1.meta.json
    jq -e 'length==5 and .[0]=="session" and .[2]=="--harvest"' "$APR_ORPHAN_CALLS"
    [[ "$CAPTURED_STDOUT$CAPTURED_STDERR" != *fixture-original-pool-token* &&
       "$CAPTURED_STDOUT$CAPTURED_STDERR" != *fixture-restored-pool-token* ]]
    ! grep -rE 'fixture-(original|restored)-pool-token' .apr
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/finished-pool.json"
    unset ORACLE_REMOTE_HOST ORACLE_REMOTE_TOKEN
    export APR_ORPHAN_BLOCK=1
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 && ! -e "$APR_ORPHAN_NETWORK" ]]
    jq -e '.ok and .data.reused' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/finished-pool.json" .apr/rounds/default/round_1.meta.json
}

@test "orphan recovery: incomplete wrong-session and unconfirmed captures never finish a run" {
    orphan_fixture
    local mode
    for mode in running unverified wrong_session partial symlink failed; do
        capture_streams env APR_ORPHAN_MODE="$mode" bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
        [[ "$CAPTURED_STATUS" -eq 4 && ! -e .apr/rounds/default/round_1.md && ! -e "$APR_ORPHAN_DIRECTORY/terminal.meta.json" ]]
        jq -e '.ok==false and .code=="validation_failed"' <<< "$CAPTURED_STDOUT"
        cmp "$TEST_DIR/original-started.json" .apr/rounds/default/round_1.meta.json
    done
}

@test "orphan recovery: session identity drift during a harvest preserves the started run" {
    orphan_fixture
    capture_streams env APR_ORPHAN_MODE=changed_session bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e .apr/rounds/default/round_1.md ]]
    cmp "$TEST_DIR/original-started.json" .apr/rounds/default/round_1.meta.json
}

@test "orphan recovery: creation evidence and saved inputs are rechecked after the harvest" {
    orphan_fixture
    cp "$APR_ORPHAN_DIRECTORY/oracle-session-start" "$TEST_DIR/original-marker"
    capture_streams env APR_ORPHAN_MODE=changed_marker bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e .apr/rounds/default/round_1.md ]]
    cp "$TEST_DIR/original-marker" "$APR_ORPHAN_DIRECTORY/oracle-session-start"
    capture_streams env APR_ORPHAN_MODE=changed_inputs bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e .apr/rounds/default/round_1.md ]]
    cmp "$TEST_DIR/original-started.json" .apr/rounds/default/round_1.meta.json
}

@test "orphan recovery: concurrent canonical changes are never overwritten by the recovery writer" {
    orphan_fixture
    capture_streams env APR_ORPHAN_MODE=changed_canonical bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 12 && ! -e .apr/rounds/default/round_1.md ]]
    cmp "$TEST_DIR/changed-canonical.json" .apr/rounds/default/round_1.meta.json
}

@test "orphan recovery: interruption after public output publication resumes offline from the retained capture" {
    orphan_fixture
    # Inject a failed final write after the prepared capture and public answer
    # exist. No fixture edits to authoritative state are needed for recovery.
    capture_streams bash -c '
        source "$1"
        ledger_write_finish_success() { return 4; }
        cmd_recover "$2"
    ' _ "$TEST_DIR/apr_functions.bash" "$APR_ORPHAN_REFERENCE"
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.state=="started" and .recovery.mode=="orphan"' .apr/rounds/default/round_1.meta.json
    cmp "$APR_ORPHAN_EXPECTED" .apr/rounds/default/round_1.md
    export APR_ORPHAN_BLOCK=1
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 ]]
    jq -e '.ok and .data.status=="completed"' <<< "$CAPTURED_STDOUT"
}

@test "orphan recovery: completed reuse rejects tampered recovery evidence and output bytes" {
    orphan_fixture
    bash "$APR_SCRIPT" recover "$APR_ORPHAN_REFERENCE" --json > "$TEST_DIR/first.json"
    cp .apr/rounds/default/round_1.md "$TEST_DIR/original-answer.md"
    printf 'Changed answer.\n' >> .apr/rounds/default/round_1.md
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    cp "$TEST_DIR/original-answer.md" .apr/rounds/default/round_1.md
    printf 'Changed creation inventory.\n' >> "$APR_ORPHAN_DIRECTORY/oracle-session-start"
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 ]]
}

@test "orphan recovery: a forced rerun retains the original answer and publishes its distinct result" {
    printf 'A prior complete answer.\n%.0s' {1..120} > .apr/rounds/default/round_1.md
    cp .apr/rounds/default/round_1.md "$TEST_DIR/prior-answer.md"
    orphan_fixture
    capture_streams bash "$APR_SCRIPT" recover "$APR_ORPHAN_REFERENCE" --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$APR_ORPHAN_ID" '.output_file==(".apr/rounds/default/round_1."+$id+".md")' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/prior-answer.md" .apr/rounds/default/round_1.md
    cmp "$APR_ORPHAN_EXPECTED" ".apr/rounds/default/round_1.$APR_ORPHAN_ID.md"
    [[ ! -e .apr/analytics/default/metrics.json ]]
}

@test "producer checkpoint: ordinary retry counters are durable before the second actual launch" {
    cat > "$TEST_DIR/provider-bin/oracle" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
    --version) printf 'oracle 1.0.0\n'; exit 0 ;;
    --help) printf '%s\n' '--notify --browser-attachments --write-output --browser-thinking-time'; exit 0 ;;
esac
for argument in "$@"; do [[ "$argument" != --render ]] || exit 0; done
output=''
while [[ "$#" -gt 0 ]]; do
    if [[ "$1" == --write-output ]]; then output="$2"; shift; fi
    shift
done
count=0
[[ ! -f "$TEST_DIR/producer-count" ]] || count=$(cat "$TEST_DIR/producer-count")
count=$((count+1)); printf '%s\n' "$count" > "$TEST_DIR/producer-count"
cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/observed-launch-$count.json"
[[ "$count" -ne 1 ]] || { printf 'Temporary network failure.\n' >&2; exit 7; }
for ((line=0;line<100;line++)); do printf 'A useful architecture review completed after a transient failure.\n'; done > "$output"
EOF
    export APR_MAX_RETRIES=2 APR_INITIAL_BACKOFF=0
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$TEST_DIR/producer-count") -eq 2 ]]
    jq -e '.state=="started" and .execution.attempts_count==1 and .execution.retries_count==0 and
        .execution_checkpoint.phase=="before_producer" and .outcome.oracle_exit_code==null' "$TEST_DIR/observed-launch-1.json"
    jq -e '.state=="started" and .execution.attempts_count==2 and .execution.retries_count==1 and
        .execution.retry_reasons==["oracle_error"] and .outcome.oracle_exit_code==null' "$TEST_DIR/observed-launch-2.json"
}

@test "orphan recovery: a disconnected client stays held and its observed native exit survives recovery" {
    cat > "$TEST_DIR/provider-bin/oracle" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
    --version) printf 'oracle 1.0.0\n'; exit 0 ;;
    --help) printf '%s\n' '--notify --browser-attachments --write-output --browser-thinking-time'; exit 0 ;;
    session)
        [[ "$#" -eq 5 && "$2" == "$APR_ORPHAN_SESSION" && "$3" == --harvest && "$4" == --write-output ]] || exit 92
        jq -nc --args '$ARGS.positional' -- "$@" >> "$APR_ORPHAN_CALLS"
        cp "$APR_ORPHAN_EXPECTED" "$5"
        printf 'Session: %s\nState: completed\nCapture identity: matched\n---\n' "$APR_ORPHAN_SESSION"
        exit 0 ;;
esac
for argument in "$@"; do [[ "$argument" != --render ]] || exit 0; done
output=''
while [[ "$#" -gt 0 ]]; do
    if [[ "$1" == --write-output ]]; then output="$2"; shift; fi
    shift
done
[[ -n "$output" ]] || exit 93
printf 'producer\n' >> "$TEST_DIR/disconnected-producers"
mkdir -p "$ORACLE_HOME_DIR/sessions/$APR_ORPHAN_SESSION"
jq -nc --arg id "$APR_ORPHAN_SESSION" --arg destination "$output" --arg stamp "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
    {id:$id,createdAt:$stamp,mode:"browser",status:"running",options:{writeOutputPath:$destination},
     browser:{runtime:{conversationId:"bound-disconnected-conversation",submittedPromptHash:"bound-disconnected-prompt"}}}
' > "$ORACLE_HOME_DIR/sessions/$APR_ORPHAN_SESSION/meta.json"
printf 'A review remains in progress' > "$output"
printf 'Connection reset after submission.\n' >&2
exit 7
EOF
    export APR_ORPHAN_EXPECTED="$TEST_DIR/disconnected-complete-answer.md"
    for ((line=0;line<100;line++)); do printf 'Completed review recommendation %s from the disconnected conversation.\n' "$line"; done > "$APR_ORPHAN_EXPECTED"
    export APR_MAX_RETRIES=3 APR_INITIAL_BACKOFF=0
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -eq 12 && $(wc -l < "$TEST_DIR/disconnected-producers") -eq 1 ]]
    jq -e '.state=="started" and .outcome.oracle_exit_code==7 and .execution.attempts_count==1 and
        .execution.retries_count==0 and .retry_guard.status=="running" and
        .execution_checkpoint.phase=="before_producer"' .apr/rounds/default/round_1.meta.json
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/disconnected-started.json"
    local reference metadata
    reference=$(jq -r '"run:"+.workflow+":"+.run_id' .apr/rounds/default/round_1.meta.json)
    metadata="$ORACLE_HOME_DIR/sessions/$APR_ORPHAN_SESSION/meta.json"
    jq '.status="completed"' "$metadata" > "$TEST_DIR/disconnected-completed-session.json"
    cp "$TEST_DIR/disconnected-completed-session.json" "$metadata"
    capture_streams bash "$APR_SCRIPT" robot recover "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$TEST_DIR/disconnected-producers") -eq 1 &&
        $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 && ! -e "$APR_ORPHAN_NETWORK" ]]
    jq -e '.ok and .data.new_producer_attempts==0 and (.data.recovery.producer_exit_unobserved|not)' <<< "$CAPTURED_STDOUT"
    jq -e --slurpfile before "$TEST_DIR/disconnected-started.json" '
        .state=="finished" and .outcome.ok and .outcome.oracle_exit_code==7 and .recovery.oracle_exit_code==0 and
        .recovery.producer_exit_unobserved==false and .execution==$before[0].execution and .retry_guard==$before[0].retry_guard
    ' .apr/rounds/default/round_1.meta.json
    cmp "$APR_ORPHAN_EXPECTED" .apr/rounds/default/round_1.md
    capture_streams bash "$APR_SCRIPT" robot recover "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 ]]
    jq -e '.ok and .data.reused and (.data.recovery.producer_exit_unobserved|not)' <<< "$CAPTURED_STDOUT"
}
