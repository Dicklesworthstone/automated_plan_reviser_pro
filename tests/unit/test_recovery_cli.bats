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
[[ -z "${APR_ORPHAN_EXPECT_HOST:-}" || "${ORACLE_REMOTE_HOST:-}" == "$APR_ORPHAN_EXPECT_HOST" ]] || exit 89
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
    if [[ -n "${zombie_parent:-}" ]]; then
        touch "$TEST_DIR/child-can-exit"
        kill -CONT "$zombie_parent" 2>/dev/null || true
        wait "$zombie_parent" 2>/dev/null || true
    fi
    release_lock
    teardown_test_environment
}

# Build the exact started record/input bundle using production writers. The
# Oracle fixture permits harvest only, so any accidental new review fails.
orphan_fixture() {
    local round="${1:-1}" validation manifest prompt expected candidate
    local -a oracle_arguments=()
    acquire_lock default "$round"
    validation=$(validate_workflow_local default "$round" false)
    jq -e .valid <<< "$validation" >/dev/null
    APR_RUN_VALIDATION="$validation"; APR_RUN_WORKFLOW=default; APR_RUN_ROUND="$round"
    apr_run_begin default "$round" "apr-default-round-$round" .apr/workflows/default.yaml ".apr/rounds/default/round_${round}.md"
    manifest=$(jq -c .resolved.manifest <<< "$validation")
    prompt=$(build_revision_prompt false .apr/workflows/default.yaml "$manifest")
    expected=$(jq -c '.resolved | {readme:.readme_path,spec:.spec_path,implementation:.implementation_path,
        model,thinking_time,output_dir,impl_every_n}' <<< "$validation")
    apr_capture_replay_bundle .apr/workflows/default.yaml "$manifest" "$prompt" "$expected"
    oracle_arguments=(--engine browser -m '5.2 Thinking' --write-output "$APR_RUN_OUTPUT")
    if [[ "${#APR_REMOTE_ARGS[@]}" -gt 0 ]]; then oracle_arguments+=("${APR_REMOTE_ARGS[@]}"); fi
    oracle_arguments+=(-p "$prompt")
    ledger_bind_invocation '5.2 Thinking' heavy "${oracle_arguments[@]}"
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
    cp ".apr/rounds/default/round_${round}.meta.json" "$TEST_DIR/original-started.json"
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

@test "orphan recovery: a recycled local PID cannot keep a verified completed review blocked" {
    orphan_fixture
    local record=.apr/rounds/default/round_1.meta.json owner=$$ boot
    [[ -r /proc/sys/kernel/random/boot_id ]] || skip "Linux process identity fixture"
    boot=$(cat /proc/sys/kernel/random/boot_id)
    jq -e --arg prefix "linux|$boot|" '.owner_identity|startswith($prefix)' "$record"
    local live_identity
    live_identity=$(apr_process_identity "$owner")
    jq --argjson pid "$owner" --arg live "$live_identity" '.owner_pid=$pid | .owner_identity=$live' \
        "$record" > "$TEST_DIR/matching-owner.json"
    cp "$TEST_DIR/matching-owner.json" "$record"
    capture_streams bash "$APR_SCRIPT" robot run-status "$APR_ORPHAN_REFERENCE" --compact
    jq -e '.data.status=="running" and .data.owner_identity_status=="matched"' <<< "$CAPTURED_STDOUT"
    jq --argjson pid "$owner" --arg identity "linux|$boot|$owner|0" \
        '.owner_pid=$pid | .owner_identity=$identity' "$record" > "$TEST_DIR/reused-owner.json"
    cp "$TEST_DIR/reused-owner.json" "$record"
    capture_streams bash "$APR_SCRIPT" robot run-status "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.status=="unresolved" and .data.owner_pid_signalable==true and .data.owner_identity_status=="reused"' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.recovered and .data.new_producer_attempts==0' <<< "$CAPTURED_STDOUT"
    kill -0 "$owner"
    [[ $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 ]]
}

@test "orphan recovery: an exited worker awaiting reap releases observation and verified recovery" {
    orphan_fixture
    local ledger=.apr/rounds/default/round_1.meta.json child identity state index
    # An actual stopped parent holds its exited child for the whole observation.
    # Teardown resumes the parent to reap the child on success and failure.
    (
        (while [[ ! -e "$TEST_DIR/child-can-exit" ]]; do sleep 0.05; done) &
        child=$!
        printf '%s\n' "$child" > "$TEST_DIR/worker-pid"
        kill -STOP "$BASHPID"
        wait "$child"
    ) &
    zombie_parent=$!
    for ((index=0;index<100;index++)); do
        state=$(ps -p "$zombie_parent" -o state=)
        [[ "$state" == *T* && -s "$TEST_DIR/worker-pid" ]] && break
        sleep 0.05
    done
    [[ "$state" == *T* ]]
    child=$(cat "$TEST_DIR/worker-pid")
    identity=$(apr_process_identity "$child")
    jq --argjson pid "$child" --arg identity "$identity" '.owner_pid=$pid | .owner_identity=$identity' "$ledger" > "$TEST_DIR/owned.json"
    cp "$TEST_DIR/owned.json" "$ledger"
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" == 12 && ! -e "$APR_ORPHAN_CALLS" ]]
    touch "$TEST_DIR/child-can-exit"
    for ((index=0;index<100;index++)); do
        state=$(ps -p "$child" -o state=)
        [[ "$state" == *Z* ]] && break
        sleep 0.05
    done
    [[ "$state" == *Z* ]]
    kill -0 "$child"
    capture_streams bash "$APR_SCRIPT" robot result "$APR_ORPHAN_REFERENCE" --wait --timeout 3 --compact
    [[ "$CAPTURED_STATUS" == 12 ]]
    jq -e '.code=="busy" and .data.status=="unresolved" and .data.owner_pid_signalable and .data.owner_identity_status=="zombie" and .data.remote_liveness=="unknown"' <<< "$CAPTURED_STDOUT"
    [[ "$(apr_owner_state "$child" '{}')" == zombie ]]
    [[ "$(apr_owner_state "$child" '{"owner_identity":"unknown-host"}')" == pid_only ]]
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" == 0 ]]
    jq -e '.ok and .data.recovered and .data.new_producer_attempts==0' <<< "$CAPTURED_STDOUT"
    cmp "$APR_ORPHAN_EXPECTED" .apr/rounds/default/round_1.md
    [[ $(wc -l < "$APR_ORPHAN_CALLS") == 1 ]]
    kill -0 "$child"
}

@test "result: a bounded observer can time out then collect the same recovered run" {
    orphan_fixture
    local ledger=.apr/rounds/default/round_1.meta.json
    jq --argjson owner "$$" '.owner_pid=$owner | del(.owner_identity)' "$ledger" > "$TEST_DIR/live-observation.json"
    cp "$TEST_DIR/live-observation.json" "$ledger"
    capture_streams bash "$APR_SCRIPT" robot result "$APR_ORPHAN_REFERENCE" --timeout 0 --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e '.ok==false and .code=="busy" and .data.status=="running" and (.hint|contains("timed out"))' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_ORPHAN_CALLS" ]]
    bash "$APR_SCRIPT" robot result "$APR_ORPHAN_REFERENCE" --timeout 20 --compact > "$TEST_DIR/wait.json" &
    local watcher=$!
    sleep 0.3
    jq '.owner_pid=2147483647' "$ledger" > "$TEST_DIR/original-dead.json"
    # An observer holding no locks must also release an unresolved run rather
    # than block indefinitely when its local worker exits.
    mv "$TEST_DIR/original-dead.json" "$ledger"
    local exit_code=0
    wait "$watcher" || exit_code=$?
    [[ "$exit_code" -eq 12 ]]
    jq -e '.data.status=="unresolved" and .data.answer==null' "$TEST_DIR/wait.json"
    bash "$APR_SCRIPT" recover "$APR_ORPHAN_REFERENCE" --json > "$TEST_DIR/recovered.json"
    bash "$APR_SCRIPT" result "$APR_ORPHAN_REFERENCE" --wait > "$TEST_DIR/answer.md"
    cmp "$TEST_DIR/answer.md" "$APR_ORPHAN_EXPECTED"
    [[ $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 ]]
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

queue_orphan_fixture() {
    queue_append_event default enqueue orphan-request '{"round":1,"include_impl":false}' >/dev/null
    queue_append_event default start orphan-request "$(jq -nc --arg stamp "$(iso_timestamp)" '{runner_id:"old-runner",started_at:$stamp}')" >/dev/null
    export APR_QUEUE_ENTRY_ID=orphan-request
    orphan_fixture
    unset APR_QUEUE_ENTRY_ID
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/next-entry.json"
}

@test "queue orphan recovery: an opted-in drain harvests the exact original and serves the next FIFO request" {
    queue_orphan_fixture
    capture_streams bash "$APR_SCRIPT" robot queue run --recover --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$APR_ORPHAN_ID" '.ok and .data.processed==2 and .data.counts.done==2 and
        .data.entries[0].run_id==$id and .data.entries[0].execution.attempts_count==2 and
        .data.entries[1].reused and .data.entries[1].run_id==$id' <<< "$CAPTURED_STDOUT"
    [[ $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 && ! -e "$APR_ORPHAN_NETWORK" ]]
    jq -e '.[0]=="session" and .[2]=="--harvest"' "$APR_ORPHAN_CALLS"
    cmp "$APR_ORPHAN_EXPECTED" .apr/rounds/default/round_1.md
}

@test "queue orphan recovery: an unverified capture holds the FIFO and keeps the original ledger" {
    queue_orphan_fixture
    export APR_ORPHAN_MODE=unverified
    capture_streams bash "$APR_SCRIPT" robot queue run --recover --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.code=="config_error" and .data.blocked.entry_id=="orphan-request" and
        .data.counts.running==1 and .data.counts.queued==1' <<< "$CAPTURED_STDOUT"
    [[ $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 && ! -e .apr/rounds/default/round_1.md ]]
    cmp "$TEST_DIR/original-started.json" .apr/rounds/default/round_1.meta.json
}

@test "queue orphan recovery: a replacement controller finishes an interrupted verified capture offline" {
    queue_orphan_fixture
    capture_streams bash -c '
        source "$1"
        ledger_write_finish_success() { return 4; }
        cmd_recover "$2"
    ' _ "$TEST_DIR/apr_functions.bash" "$APR_ORPHAN_REFERENCE"
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    export APR_ORPHAN_BLOCK=1
    capture_streams bash "$APR_SCRIPT" queue run --once --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$APR_ORPHAN_ID" '.counts.done==1 and .counts.queued==1 and .entries[0].run_id==$id' <<< "$CAPTURED_STDOUT"
    [[ $(wc -l < "$APR_ORPHAN_CALLS") -eq 1 && ! -e "$APR_ORPHAN_NETWORK" ]]
    cmp "$APR_ORPHAN_EXPECTED" .apr/rounds/default/round_1.md
}

@test "result: terminal failure preserves the producer outcome and never emits a partial answer" {
    orphan_fixture
    ledger_write_finish_error internal_error 17 "$APR_RUN_OUTPUT" 81
    ln "$APR_LEDGER_RECORD" "$APR_LEDGER_DIR/terminal.meta.json"
    capture_streams bash "$APR_SCRIPT" robot result "$APR_ORPHAN_REFERENCE" --wait --compact
    [[ "$CAPTURED_STATUS" -eq 17 ]]
    jq -e '.ok==false and .code=="internal_error" and .data.status=="failed" and
        .data.outcome.oracle_exit_code==81 and .data.answer==null' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_ORPHAN_CALLS" ]]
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

@test "orphan recovery: a held session cannot be replaced or recreated at the same producer sink" {
    orphan_fixture
    local held_session="$APR_ORPHAN_SESSION" recreated_at
    ORACLE_RETRY_SESSION=$(jq -c '{session_id:.id,status:"running",created_at:.createdAt,observed_at:.createdAt}' "$APR_ORPHAN_METADATA")
    ledger_hold_submitted_session 7
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/held-started.json"
    mv "${APR_ORPHAN_METADATA%/*}" "$ORACLE_HOME_DIR/original-session-retained"

    # A later session is now the only candidate with this private output path.
    # The earlier retained observation still binds the run to its original ID.
    export APR_ORPHAN_SESSION=unrelated-replacement-session
    export APR_ORPHAN_METADATA="$ORACLE_HOME_DIR/sessions/$APR_ORPHAN_SESSION/meta.json"
    mkdir -p "${APR_ORPHAN_METADATA%/*}"
    jq --arg id "$APR_ORPHAN_SESSION" '.id=$id' "$ORACLE_HOME_DIR/original-session-retained/meta.json" > "$APR_ORPHAN_METADATA"
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    jq -c '{ok,code,status:.data.status,session_id:.data.session_id}' <<< "$CAPTURED_STDOUT"
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_ORPHAN_CALLS" ]]
    jq -e '.ok==false and .code=="validation_failed"' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/held-started.json" .apr/rounds/default/round_1.meta.json
    [[ ! -e .apr/rounds/default/round_1.md && ! -e "$APR_ORPHAN_DIRECTORY/terminal.meta.json" ]]

    # Reusing the same session ID is also insufficient when its creation
    # timestamp differs from the observation retained by the disconnected run.
    mv "${APR_ORPHAN_METADATA%/*}" "$ORACLE_HOME_DIR/replacement-session-retained"
    mv "$ORACLE_HOME_DIR/original-session-retained" "$ORACLE_HOME_DIR/sessions/$held_session"
    export APR_ORPHAN_SESSION="$held_session"
    export APR_ORPHAN_METADATA="$ORACLE_HOME_DIR/sessions/$held_session/meta.json"
    recreated_at=$(iso_timestamp)
    if [[ "$recreated_at" == "$(jq -r .createdAt "$APR_ORPHAN_METADATA")" ]]; then
        sleep 1
        recreated_at=$(iso_timestamp)
    fi
    jq --arg stamp "$recreated_at" '.createdAt=$stamp' "$APR_ORPHAN_METADATA" > "$TEST_DIR/recreated-session.json"
    cp "$TEST_DIR/recreated-session.json" "$APR_ORPHAN_METADATA"
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_ORPHAN_CALLS" ]]
    cmp "$TEST_DIR/held-started.json" .apr/rounds/default/round_1.meta.json
    [[ ! -e .apr/rounds/default/round_1.md && ! -e "$APR_ORPHAN_DIRECTORY/terminal.meta.json" ]]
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

orphan_pool_routing() {
    export ORACLE_REMOTE_POOL='first.test:9333,second.test:9333'
    export ORACLE_REMOTE_HOST=second.test:9333 ORACLE_REMOTE_TOKEN=fixture-original-pool-token
    APR_REMOTE_ARGS=(--remote-host "$ORACLE_REMOTE_HOST" --remote-token "$ORACLE_REMOTE_TOKEN")
    APR_REMOTE_ROUTING=$(jq -nc '
        {schema_version:"1.0.0",hosts:["first.test:9333","second.test:9333"],
         selected_host:"second.test:9333",selection_reason:"available",observations:[
           {host:"first.test:9333",code:"ok",detail:"Authenticated Oracle health response",hint:"",capacity:"busy",version:"0.20.0"},
           {host:"second.test:9333",code:"ok",detail:"Authenticated Oracle health response",hint:"",capacity:"available",version:"0.20.0"}]}
    ')
}

@test "queue orphan recovery: replacement worker restores the original selected member of the same configured pool" {
    orphan_pool_routing
    queue_orphan_fixture
    unset ORACLE_REMOTE_HOST
    export APR_ORPHAN_EXPECT_HOST=second.test:9333
    capture_streams env ORACLE_REMOTE_POOL='second.test:9333,first.test:9333' bash "$APR_SCRIPT" robot queue run --recover --once --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_ORPHAN_CALLS" && ! -e "$APR_ORPHAN_NETWORK" ]]
    capture_streams env ORACLE_REMOTE_TOKEN='' bash "$APR_SCRIPT" robot queue run --recover --once --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_ORPHAN_CALLS" && ! -e "$APR_ORPHAN_NETWORK" ]]
    export ORACLE_REMOTE_TOKEN=fixture-rotated-pool-token
    capture_streams bash "$APR_SCRIPT" robot queue run --recover --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_ORPHAN_CALLS") == 1 && ! -e "$APR_ORPHAN_NETWORK" ]]
    jq -e --arg run "$APR_ORPHAN_ID" '.data.counts.done==1 and .data.entries[0].run_id==$run' <<< "$CAPTURED_STDOUT"
    jq -e --slurpfile before "$TEST_DIR/original-started.json" '
        .invocation==$before[0].invocation and .execution==$before[0].execution
    ' "$APR_ORPHAN_DIRECTORY/terminal.meta.json"
    [[ "$CAPTURED_STDOUT$CAPTURED_STDERR" != *fixture-rotated-pool-token* ]]
    ! grep -rF 'fixture-rotated-pool-token' .apr
}

@test "orphan recovery: pool routing survives checkpoints and recovery without reselection or credential persistence" {
    orphan_pool_routing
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

@test "orphan recovery: a forced rerun retains the original answer and indexes its recovered result" {
    printf 'A prior complete answer.\n%.0s' {1..120} > .apr/rounds/default/round_1.md
    cp .apr/rounds/default/round_1.md "$TEST_DIR/prior-answer.md"
    orphan_fixture
    capture_streams bash "$APR_SCRIPT" recover "$APR_ORPHAN_REFERENCE" --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$APR_ORPHAN_ID" '.output_file==(".apr/rounds/default/round_1."+$id+".md")' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/prior-answer.md" .apr/rounds/default/round_1.md
    cmp "$APR_ORPHAN_EXPECTED" ".apr/rounds/default/round_1.$APR_ORPHAN_ID.md"
    jq -e --arg id "$APR_ORPHAN_ID" --slurpfile started "$TEST_DIR/original-started.json" '
        .rounds[0].run_id==$id and
        .rounds[0].output.path==(".apr/rounds/default/round_1."+$id+".md") and
        .rounds[0].execution==$started[0].execution and
        .rounds[0].trust.prompt_sha256==$started[0].inputs.prompt_hash
    ' .apr/analytics/default/metrics.json
}

@test "orphan recovery: offline reuse repairs existing comparisons and a forced recovery refreshes its successor" {
    orphan_fixture
    printf 'Original architecture recommendations remain available for audit.\n%.0s' {1..100} > "$APR_ORPHAN_EXPECTED"
    capture_streams bash "$APR_SCRIPT" recover "$APR_ORPHAN_REFERENCE" --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    cp .apr/rounds/default/round_1.md "$TEST_DIR/first-original.md"

    export APR_ORPHAN_SESSION=successor-exact-session
    orphan_fixture 2
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local metrics comparison successor_before
    metrics=.apr/analytics/default/metrics.json
    comparison=$(jq -c '.rounds[] | select(.round==2) | .changes_from_previous' "$metrics")
    jq -e '.identical==false and .total_changes>0' <<< "$comparison"
    successor_before=$(jq -c '.rounds[] | select(.round==2) | del(.changes_from_previous)' "$metrics")

    # Model interruption after the row is indexed but before its derived
    # comparison is complete. The current run ID still matches that row.
    jq '(.rounds[] | select(.round==2) | .changes_from_previous)=null' "$metrics" > "$TEST_DIR/interrupted-metrics.json"
    cp "$TEST_DIR/interrupted-metrics.json" "$metrics"
    export APR_ORPHAN_BLOCK=1
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_ORPHAN_CALLS") -eq 2 ]]
    jq -e '.ok and .data.reused and .data.new_producer_attempts==0' <<< "$CAPTURED_STDOUT"
    jq -e --argjson comparison "$comparison" '.rounds[] | select(.round==2) | .changes_from_previous==$comparison' "$metrics"

    # This earlier replacement is identical to round 2, so its successor's
    # original nonzero delta must become zero without replacing provenance.
    export APR_ORPHAN_BLOCK=0 APR_ORPHAN_SESSION=replacement-exact-session
    orphan_fixture
    capture_streams bash "$APR_SCRIPT" robot recover "$APR_ORPHAN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_ORPHAN_CALLS") -eq 3 ]]
    cmp "$TEST_DIR/first-original.md" .apr/rounds/default/round_1.md
    cmp "$APR_ORPHAN_EXPECTED" ".apr/rounds/default/round_1.$APR_ORPHAN_ID.md"
    jq -e --arg id "$APR_ORPHAN_ID" '.rounds[] | select(.round==1) |
        .run_id==$id and .output.path==(".apr/rounds/default/round_1."+$id+".md")' "$metrics"
    jq -e '.rounds[] | select(.round==2) | .changes_from_previous.identical and
        .changes_from_previous.total_changes==0' "$metrics"
    [[ $(jq -c '.rounds[] | select(.round==2) | del(.changes_from_previous)' "$metrics") == "$successor_before" ]]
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

check_disconnected_review_recovery() {
    export APR_DISCONNECTED_STATE="$1"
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
    {id:$id,createdAt:$stamp,mode:"browser",status:env.APR_DISCONNECTED_STATE,options:{writeOutputPath:$destination},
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
        .execution.retries_count==0 and .retry_guard.status==env.APR_DISCONNECTED_STATE and
        .oracle_failure_kind==("session_"+env.APR_DISCONNECTED_STATE) and
        .execution_checkpoint.phase=="before_producer"' .apr/rounds/default/round_1.meta.json
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/disconnected-started.json"
    local reference metadata
    reference=$(jq -r '"run:"+.workflow+":"+.run_id' .apr/rounds/default/round_1.meta.json)
    metadata="$ORACLE_HOME_DIR/sessions/$APR_ORPHAN_SESSION/meta.json"
    jq '.status="completed"' "$metadata" > "$TEST_DIR/disconnected-completed-session.json"
    if [[ "$APR_DISCONNECTED_STATE" == completed ]]; then
        [[ ! -e .apr/rounds/default/round_1.md && ! -e "$APR_ORPHAN_CALLS" ]]
        jq '.browser.runtime.conversationId="another-conversation"' "$TEST_DIR/disconnected-completed-session.json" > "$metadata"
        capture_streams bash "$APR_SCRIPT" robot recover "$reference" --compact
        [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_ORPHAN_CALLS" && ! -e .apr/rounds/default/round_1.md ]]
        cmp "$TEST_DIR/disconnected-started.json" .apr/rounds/default/round_1.meta.json
    fi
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

@test "orphan recovery: a disconnected client stays held and its observed native exit survives recovery" {
    check_disconnected_review_recovery running
}

@test "orphan recovery: completed submitted conversation survives a nonzero client exit without resubmission" {
    export APR_EVENT_LOG=1
    check_disconnected_review_recovery completed
    local id; id=$(jq -r .run_id .apr/rounds/default/round_1.meta.json)
    bash "$APR_SCRIPT" tail "$id" > "$TEST_DIR/recovery-events.jsonl"
    jq -se 'map(.event_type)==["run_started","inputs_bound","producer_starting","producer_exited","session_held","run_terminal"] and
        .[3].fields.exit_code==7 and .[4].fields.status=="completed" and
        .[-1].fields.recovered and .[-1].fields.attempts==1' "$TEST_DIR/recovery-events.jsonl"
}
