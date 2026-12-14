#!/usr/bin/env bats
load '../helpers/test_helper'

setup() {
    setup_test_environment
    setup_test_workflow default
    cd "$TEST_PROJECT" || return 1
    export APR_SIZE_POLICY=split APR_MAX_PROMPT_BYTES=16000 APR_MAX_BUNDLE_BYTES=16000
    export APR_MAX_RETRIES=2 APR_BUSY_WAIT_SECONDS=0 APR_RECOVERY_WAIT_SECS=0 APR_NO_NPX=1
    unset APR_REQUIRE_ACK APR_REDACT APR_NO_LINT APR_VERIFY_COMPOSER ORACLE_REMOTE_HOST ORACLE_REMOTE_POOL
    export ORACLE_HOME_DIR="$TEST_DIR/oracle-home" SPLIT_CALLS="$TEST_DIR/calls"
    export SPLIT_DISCONNECT_TURN=0 SPLIT_BLOCK_ORACLE=0 SPLIT_HARVEST_SESSION=actual-review-2 SPLIT_HARVEST_MODE=complete
    mkdir -p "$SPLIT_CALLS" "$TEST_DIR/bin"
    cat > "$TEST_DIR/bin/oracle" <<'ORACLE'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "${1:-}" >> "$SPLIT_CALLS/invocations"
[[ "$SPLIT_BLOCK_ORACLE" != 1 ]] || exit 94
case "${1:-}" in
    --version) echo 'oracle 0.25.0'; exit 0 ;;
    --help)
        echo '--browser-attachments --browser-archive <mode> --write-output --notify'
        if [[ "${SPLIT_OLD_ORACLE:-0}" == 1 ]]; then
            echo '--followup <sessionId|responseId> Continue an API response.'
        else
            echo '--followup <sessionId|responseId> Continue a stored ChatGPT browser conversation'
        fi
        exit 0 ;;
    status) exit 0 ;;
    session)
        [[ "$#" -eq 5 && "$2" == "$SPLIT_HARVEST_SESSION" && "$3" == --harvest && "$4" == --write-output ]] || exit 41
        printf '%s\n' "$2" >> "$SPLIT_CALLS/harvests"
        number=${2##*-}
        cp "$SPLIT_CALLS/$number/answer.md" "$5"
        identity=matched
        if [[ "$SPLIT_HARVEST_MODE" == unverified ]]; then identity=unverified; fi
        if [[ "$SPLIT_HARVEST_MODE" == changed_parent ]]; then
            jq '.createdAt="2000-01-01T00:00:00Z"' "$ORACLE_HOME_DIR/sessions/actual-review-1/meta.json" > "$SPLIT_CALLS/changed-parent.json"
            cp "$SPLIT_CALLS/changed-parent.json" "$ORACLE_HOME_DIR/sessions/actual-review-1/meta.json"
        fi
        printf 'Session: %s\nState: completed\nCapture identity: %s\n---\n' "$2" "$identity"
        exit 0 ;;
esac
prompt='' sink='' parent='' attachments='' archive='' render=false preview=false
file_count=0
while (($#)); do
    case "$1" in
        -p) prompt=$2; shift ;;
        --file) file_count=$((file_count + 1)); shift ;;
        --followup) parent=$2; shift ;;
        --write-output) sink=$2; shift ;;
        --browser-attachments) attachments=$2; shift ;;
        --browser-archive) archive=$2; shift ;;
        --render) render=true ;;
        --dry-run) [[ "$2" == json ]]; preview=true; shift ;;
    esac
    shift
done
if [[ "$prompt" == - ]]; then prompt=$(cat && printf '.'); prompt=${prompt%.}; fi
if [[ "$preview" == true ]]; then
    if [[ "$prompt" == APR_MODEL_PROBE ]]; then
        printf 'Preview JSON\n{"model":"gpt-5.2-pro","engine":"browser"}\n'
        exit 0
    fi
    case "$prompt" in APR_BUNDLE_PART=1/2*) part=1 ;; APR_BUNDLE_PART=2/2*) part=2 ;; *) exit 40 ;; esac
    [[ "$file_count" -eq 0 ]]
    printf '%s' "$prompt" > "$SPLIT_CALLS/preview-$part"
    if [[ "${SPLIT_CHANGE_PREVIEW:-0}" == "$part" ]]; then prompt+=' ALTERED'; fi
    printf '[preview] local render\n\nPreview JSON\n'
    printf '%s' "$prompt" | jq -Rs '{engine:"browser",attachments:[],inlineFileCount:0,composerText:.}'
    exit 0
fi
if [[ "$render" == true ]]; then printf '%s' "$prompt"; exit 0; fi
[[ -n "$sink" && -n "$prompt" ]]
number=1
while ! mkdir "$SPLIT_CALLS/$number" 2>/dev/null; do number=$((number+1)); done
call="$SPLIT_CALLS/$number"
printf '%s' "$prompt" > "$call/prompt"
printf '%s\n' "$parent" > "$call/parent"
printf '%s\n' "$file_count" > "$call/file-count"
id=actual-review-$number
turn=0
mkdir -p "$ORACLE_HOME_DIR/sessions/$id"
case "$prompt" in
    APR_BUNDLE_PART=1/2*)
        turn=1
        [[ "$archive" == never && "$attachments" == never && "$file_count" -eq 0 && -z "$parent" ]]
        acknowledgement=$(sed -nE '/^APR_WAITING_FOR_PART_2 [0-9a-f]{64}$/p' "$call/prompt")
        [[ -n "$acknowledgement" ]]
        if [[ "${SPLIT_BAD_ACK:-0}" == 1 ]]; then
            printf '%s\nI started drafting revisions.\n' "$acknowledgement" > "$sink"
        else
            printf '%s\r\n' "$acknowledgement" > "$sink"
        fi ;;
    *)
        if [[ "$prompt" == APR_BUNDLE_PART=2/2* ]]; then
            turn=2
            [[ "$archive" == never && "$attachments" == never && "$file_count" -eq 0 && "$parent" == "actual-review-$((number-1))" ]]
        else
            [[ "$file_count" -ge 2 && -z "$parent" ]]
        fi
        for ((line=0;line<90;line++)); do echo "Recommendation $line for the complete specification."; done > "$sink" ;;
esac
cp "$sink" "$call/answer.md"
if command -v sha256sum >/dev/null; then submitted_hash=$(sha256sum "$call/prompt")
else submitted_hash=$(shasum -a 256 "$call/prompt"); fi
submitted_hash=${submitted_hash%% *}
jq -nc --arg id "$id" --arg path "$sink" --arg parent "$parent" --arg hash "$submitted_hash" --arg now "$(date -u +%FT%TZ)" '
    {id:$id,createdAt:$now,mode:"browser",status:"completed",
     options:{browserConfig:{},writeOutputPath:$path,followupSessionId:(if $parent=="" then null else $parent end)},
     browser:{runtime:{conversationId:"review-chat",tabUrl:"https://chatgpt.com/c/review-chat",submittedPromptHash:$hash}}}' \
    > "$ORACLE_HOME_DIR/sessions/$id/meta.json"
[[ "$turn" == 0 || "$turn" != "$SPLIT_DISCONNECT_TURN" ]] || exit 57
ORACLE
    chmod +x "$TEST_DIR/bin/oracle"
    export PATH="$TEST_DIR/bin:$PATH"
}

teardown() { teardown_test_environment; }

write_large_spec() {
    # More than a single 16 KB turn, with a UTF-8 character near most possible cut points.
    awk 'BEGIN { for (i=0; i<590; i++) printf "Requirement %04d keeps every résumé byte.\n",i }' > SPECIFICATION.md
}

expect_status() {
    if [[ "$CAPTURED_STATUS" -ne "$1" ]]; then
        printf 'Expected exit %s, received %s.\nstdout: %s\nstderr: %s\n' "$1" "$CAPTURED_STATUS" "$CAPTURED_STDOUT" "$CAPTURED_STDERR" >&2
        return 1
    fi
}

assert_split_replay() {
    local round="$1" ledger=".apr/rounds/default/round_$1.meta.json" part
    jq -e '.state=="finished" and .inputs.size_policy.mode=="split" and
        .execution.attempts_count==2 and .execution.retries_count==0 and
        .trust.split.phase=="completed" and .trust.split.ack_matched and
        .trust.split.answer_sha256==.output_observation.sha256' "$ledger"
    capture_streams "$APR_SCRIPT" replay "$round" --json --include-bytes
    expect_status 0
    printf '%s' "$CAPTURED_STDOUT" > "$TEST_DIR/replay.json"
    for part in 1 2; do
        jq -er --argjson part "$part" '.split_parts[]|select(.part==$part)|.base64' "$TEST_DIR/replay.json" |
            base64 --decode > "$TEST_DIR/replayed-turn"
        cmp "$TEST_DIR/replayed-turn" "$SPLIT_CALLS/$part/prompt"
        [[ $(cat "$SPLIT_CALLS/$part/file-count") -eq 0 ]]
    done
    [[ $(cat "$SPLIT_CALLS/2/parent") == actual-review-1 ]]
    grep -q '^Recommendation 89 ' ".apr/rounds/default/round_$round.md"
}

@test "split policy: detached robot finishes, replays both sent turns, reuses offline and rejects tampering" {
    write_large_spec
    capture_streams "$APR_SCRIPT" robot run 1 --compact
    expect_status 0
    local id
    id=$(jq -er .data.run_id <<< "$CAPTURED_STDOUT")
    capture_streams "$APR_SCRIPT" robot result "run:default:$id" --wait --timeout 60 --compact
    expect_status 0
    jq -e '.ok and .data.status=="completed" and .data.output_verified' <<< "$CAPTURED_STDOUT"
    assert_split_replay 1
    cp "$SPLIT_CALLS/invocations" "$TEST_DIR/saved-invocations"
    capture_streams "$APR_SCRIPT" run 1 --resume --wait --no-preflight
    expect_status 0
    cmp "$SPLIT_CALLS/invocations" "$TEST_DIR/saved-invocations"
    # Keep the length unchanged: replay and reuse have to verify the digest.
    chmod u+w ".apr/runs/default/$id/inputs/split/part2.txt"
    printf X | dd of=".apr/runs/default/$id/inputs/split/part2.txt" bs=1 conv=notrunc 2>/dev/null
    capture_streams "$APR_SCRIPT" replay 1 --json --include-bytes
    expect_status 4
    capture_streams "$APR_SCRIPT" robot run 1 --resume --compact
    expect_status 4
    cmp "$SPLIT_CALLS/invocations" "$TEST_DIR/saved-invocations"
    [[ ! -e "$SPLIT_CALLS/3" ]]
}

@test "split policy: FIFO consumes both verified turns and produces a replayable answer" {
    write_large_spec
    capture_streams "$APR_SCRIPT" robot queue add 2 --compact
    expect_status 0
    capture_streams "$APR_SCRIPT" robot queue run --once --compact
    expect_status 0
    jq -e '.ok and .data.counts.done==1 and .data.counts.failed==0' <<< "$CAPTURED_STDOUT"
    assert_split_replay 2
    [[ ! -e "$SPLIT_CALLS/3" ]]
}

@test "split policy: an installed client with only API follow-up can still run a fitting round" {
    export SPLIT_OLD_ORACLE=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight
    expect_status 0
    jq -e '.state=="finished" and .inputs.size_policy.mode=="split" and .inputs.size_policy.split==null and
        .execution.attempts_count==1 and .trust.split==null' .apr/rounds/default/round_1.meta.json
    [[ $(cat "$SPLIT_CALLS/1/file-count") -eq 2 && ! -e "$SPLIT_CALLS/2" ]]
}

@test "split policy: API-only follow-up reports a remedy and starts no oversized review" {
    write_large_spec
    export SPLIT_OLD_ORACLE=1
    capture_streams "$APR_SCRIPT" robot run 1 --compact
    jq -e '.ok==false and .code=="not_implemented" and .data.kind=="browser_followup_unsupported"' <<< "$CAPTURED_STDOUT"
    [[ "$CAPTURED_STATUS" -ne 0 && "$CAPTURED_STDOUT$CAPTURED_STDERR" == *auto-trim* ]]
    [[ ! -d "$SPLIT_CALLS/1" && ! -e .apr/rounds/default/round_1.md ]]
    if [[ -f .apr/rounds/default/round_1.meta.json ]]; then
        jq -e '(.execution.attempts_count // 0)==0' .apr/rounds/default/round_1.meta.json
    fi
}

@test "split policy: an acknowledgement with extra text fails the round before follow-up" {
    write_large_spec
    export SPLIT_BAD_ACK=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight
    expect_status 4
    jq -e '.state=="failed" and .outcome.code=="validation_failed" and .execution.attempts_count==1 and
        .trust.split.phase=="ack_rejected" and .trust.split.ack_matched==false and .trust.split.part2==null' \
        .apr/rounds/default/round_1.meta.json
    [[ -d "$SPLIT_CALLS/1" && ! -e "$SPLIT_CALLS/2" && ! -e .apr/rounds/default/round_1.md ]]
}

@test "split policy: dry-run is offline and composer verification checks both packed prompts before launch" {
    write_large_spec
    export APR_VERIFY_COMPOSER=1
    capture_streams "$APR_SCRIPT" run 1 --dry-run --no-preflight
    expect_status 0
    [[ ! -e "$SPLIT_CALLS/invocations" && ! -e .apr/rounds/default/round_1.meta.json ]]
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight
    expect_status 0
    cmp "$SPLIT_CALLS/preview-1" "$SPLIT_CALLS/1/prompt"
    cmp "$SPLIT_CALLS/preview-2" "$SPLIT_CALLS/2/prompt"
    jq -e '.state=="finished" and .trust.split_composer.status=="matched" and
        .trust.split_composer.parts==.inputs.size_policy.split.parts and .execution.attempts_count==2' \
        .apr/rounds/default/round_1.meta.json
}

@test "split policy: changed second composer preview refuses even the first submission" {
    write_large_spec
    export APR_VERIFY_COMPOSER=1 SPLIT_CHANGE_PREVIEW=2
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -ne 0 && -s "$SPLIT_CALLS/preview-1" && -s "$SPLIT_CALLS/preview-2" ]]
    [[ ! -d "$SPLIT_CALLS/1" && ! -e .apr/rounds/default/round_1.md ]]
    jq -e '.state=="failed" and .trust.split_composer.status=="unverifiable" and
        .execution.attempts_count==0' .apr/rounds/default/round_1.meta.json
}

# Complete both remote turns, then lose the local client before it can bind
# the second session. Recovery must collect that paid answer, never resubmit.
start_disconnected_split() {
    write_large_spec
    export SPLIT_DISCONNECT_TURN=2
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    expect_status 12
    SPLIT_RUN_ID=$(jq -er .run_id .apr/rounds/default/round_1.meta.json)
    SPLIT_RUN_DIR="$TEST_PROJECT/.apr/runs/default/$SPLIT_RUN_ID"
    SPLIT_RUN_REFERENCE="run:default:$SPLIT_RUN_ID"
    jq -e '.state=="started" and .trust.split.phase=="part2_starting" and
        .trust.split.ack_matched and .execution.attempts_count==2 and
        .execution.retries_count==0 and .outcome.oracle_exit_code==57' \
        .apr/rounds/default/round_1.meta.json
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/started-split.json"
    cp "$ORACLE_HOME_DIR/sessions/actual-review-2/meta.json" "$TEST_DIR/original-split-child.json"
    [[ ! -e "$SPLIT_RUN_DIR/oracle-session-start" && ! -e .apr/rounds/default/round_1.md ]]
    [[ -s "$SPLIT_CALLS/2/answer.md" && ! -e "$SPLIT_CALLS/3" ]]
}

assert_split_recovery_refused() {
    capture_streams "$APR_SCRIPT" robot recover "$SPLIT_RUN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    jq -e '.ok==false' <<< "$CAPTURED_STDOUT"
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/started-split.json"
    [[ ! -e "$SPLIT_CALLS/harvests" && ! -e "$SPLIT_CALLS/3" ]]
    [[ ! -e .apr/rounds/default/round_1.md && ! -e "$SPLIT_RUN_DIR/terminal.meta.json" ]]
}

assert_split_harvest_hold() {
    # A failed harvest may retain the verified child's identity so a retry
    # cannot replace the conversation. It must not claim a completed review.
    jq -e --slurpfile before "$TEST_DIR/started-split.json" --slurpfile child "$TEST_DIR/original-split-child.json" '
        .state=="started" and .outcome.ok!=true and .trust.split.phase=="part2_recovering" and
        .inputs==$before[0].inputs and .config==$before[0].config and .replay==$before[0].replay and
        .execution==$before[0].execution and .outcome.oracle_exit_code==$before[0].outcome.oracle_exit_code and
        .trust.split.part1==$before[0].trust.split.part1 and
        .trust.split.part2==($child[0] | {id,createdAt,writeOutputPath:.options.writeOutputPath,
            conversation_id:.browser.runtime.conversationId,submitted_prompt_hash:.browser.runtime.submittedPromptHash})' \
        .apr/rounds/default/round_1.meta.json
    [[ ! -e .apr/rounds/default/round_1.md && ! -e "$SPLIT_RUN_DIR/terminal.meta.json" && ! -e "$SPLIT_CALLS/3" ]]
}

@test "split recovery: harvests only the completed second turn and repeated recovery works offline" {
    start_disconnected_split
    # Recovery belongs to the submitted generation, not today's source files.
    printf 'The specification has changed after the paid review.\n' > SPECIFICATION.md
    capture_streams "$APR_SCRIPT" robot recover "$SPLIT_RUN_REFERENCE" --compact
    expect_status 0
    jq -e --arg id "$SPLIT_RUN_ID" '.ok and .data.recovered and (.data.reused|not) and
        .data.run_id==$id and .data.new_producer_attempts==0 and
        .data.execution.attempts_count==2 and .data.execution.retries_count==0' <<< "$CAPTURED_STDOUT"
    cmp "$SPLIT_CALLS/2/answer.md" .apr/rounds/default/round_1.md
    cmp "$SPLIT_RUN_DIR/terminal.meta.json" .apr/rounds/default/round_1.meta.json
    jq -e --slurpfile before "$TEST_DIR/started-split.json" '
        .state=="finished" and .trust.split.phase=="completed" and .recovery.mode=="split" and
        .outcome.oracle_exit_code==57 and .recovery.oracle_exit_code==0 and
        .inputs==$before[0].inputs and .execution==$before[0].execution and .replay==$before[0].replay' \
        "$SPLIT_RUN_DIR/terminal.meta.json"
    [[ $(cat "$SPLIT_CALLS/harvests") == actual-review-2 && ! -e "$SPLIT_CALLS/3" ]]
    capture_streams "$APR_SCRIPT" robot result "$SPLIT_RUN_REFERENCE" --compact
    expect_status 0
    jq -e '.ok and .data.status=="completed" and .data.output_verified and .data.terminal' <<< "$CAPTURED_STDOUT"
    assert_split_replay 1
    cp "$SPLIT_CALLS/invocations" "$TEST_DIR/before-offline-recovery"
    mv "$ORACLE_HOME_DIR/sessions" "$ORACLE_HOME_DIR/sessions-offline"
    export SPLIT_BLOCK_ORACLE=1
    capture_streams "$APR_SCRIPT" recover "$SPLIT_RUN_REFERENCE" --json
    expect_status 0
    jq -e '.status=="completed" and .recovered and .reused and .new_producer_attempts==0' <<< "$CAPTURED_STDOUT"
    cmp "$SPLIT_CALLS/invocations" "$TEST_DIR/before-offline-recovery"
    cmp "$SPLIT_CALLS/2/answer.md" .apr/rounds/default/round_1.md
}

@test "split recovery: refuses changed parent identity, wrong child lineage and a different conversation before harvest" {
    start_disconnected_split
    local parent="$ORACLE_HOME_DIR/sessions/actual-review-1/meta.json"
    local child="$ORACLE_HOME_DIR/sessions/actual-review-2/meta.json" filter
    cp "$parent" "$TEST_DIR/parent-original.json"
    cp "$child" "$TEST_DIR/child-original.json"
    jq '.createdAt="2000-01-01T00:00:00Z"' "$parent" > "$TEST_DIR/parent-changed.json"
    cp "$TEST_DIR/parent-changed.json" "$parent"
    assert_split_recovery_refused
    cp "$TEST_DIR/parent-original.json" "$parent"
    for filter in '.options.followupSessionId="unrelated-parent"' \
        '.browser.runtime.conversationId="another-chat" | .browser.runtime.tabUrl="https://chatgpt.com/c/another-chat"' \
        '.id="another-session"'; do
        jq "$filter" "$TEST_DIR/child-original.json" > "$TEST_DIR/child-changed.json"
        cp "$TEST_DIR/child-changed.json" "$child"
        assert_split_recovery_refused
    done
    cp "$TEST_DIR/child-original.json" "$child"
}

@test "split recovery: refuses ambiguous second-session evidence without choosing an answer" {
    start_disconnected_split
    mkdir "$ORACLE_HOME_DIR/sessions/competing-child"
    jq '.id="competing-child"' "$ORACLE_HOME_DIR/sessions/actual-review-2/meta.json" \
        > "$ORACLE_HOME_DIR/sessions/competing-child/meta.json"
    assert_split_recovery_refused
}

@test "split recovery: changed first acknowledgement cannot authorize collecting the second answer" {
    start_disconnected_split
    printf 'The waiting acknowledgement changed.\n' >> "$SPLIT_RUN_DIR/split-execution/part1-ack.md"
    assert_split_recovery_refused
}

@test "split recovery: changed retained message bytes refuse before provider discovery or harvest" {
    start_disconnected_split
    cp "$SPLIT_CALLS/invocations" "$TEST_DIR/before-changed-inputs"
    chmod u+w "$SPLIT_RUN_DIR/inputs/split/part2.txt"
    printf X | dd of="$SPLIT_RUN_DIR/inputs/split/part2.txt" bs=1 conv=notrunc 2>/dev/null
    assert_split_recovery_refused
    cmp "$SPLIT_CALLS/invocations" "$TEST_DIR/before-changed-inputs"
}

@test "split recovery: unverified harvest and parent drift during collection preserve the held generation" {
    start_disconnected_split
    local mode
    for mode in unverified changed_parent; do
        export SPLIT_HARVEST_MODE="$mode"
        capture_streams "$APR_SCRIPT" robot recover "$SPLIT_RUN_REFERENCE" --compact
        [[ "$CAPTURED_STATUS" -ne 0 ]]
        jq -e '.ok==false' <<< "$CAPTURED_STDOUT"
        assert_split_harvest_hold
    done
    [[ $(wc -l < "$SPLIT_CALLS/harvests") -eq 2 ]]
    [[ $(sort -u "$SPLIT_CALLS/harvests") == actual-review-2 ]]
}

@test "split recovery: a failed harvest pins its child and refuses substituted evidence before a retry" {
    start_disconnected_split
    export SPLIT_HARVEST_MODE=unverified
    capture_streams "$APR_SCRIPT" robot recover "$SPLIT_RUN_REFERENCE" --compact
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    jq -e '.ok==false' <<< "$CAPTURED_STDOUT"
    assert_split_harvest_hold
    [[ $(cat "$SPLIT_CALLS/harvests") == actual-review-2 ]]
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/bound-split-child.json"
    cp "$SPLIT_CALLS/invocations" "$TEST_DIR/before-substituted-child"
    local child="$ORACLE_HOME_DIR/sessions/actual-review-2/meta.json" filter
    export SPLIT_HARVEST_MODE=complete
    for filter in '.createdAt="2000-01-01T00:00:00Z"' '.browser.runtime.submittedPromptHash=("0"*64)'; do
        jq "$filter" "$TEST_DIR/original-split-child.json" > "$TEST_DIR/substituted-child.json"
        cp "$TEST_DIR/substituted-child.json" "$child"
        capture_streams "$APR_SCRIPT" robot recover "$SPLIT_RUN_REFERENCE" --compact
        [[ "$CAPTURED_STATUS" -ne 0 ]]
        jq -e '.ok==false' <<< "$CAPTURED_STDOUT"
        assert_split_harvest_hold
        cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/bound-split-child.json"
        cmp "$SPLIT_CALLS/invocations" "$TEST_DIR/before-substituted-child"
        [[ $(wc -l < "$SPLIT_CALLS/harvests") -eq 1 ]]
    done
}

@test "split recovery: a first-turn disconnect stays held without launching its unsent second turn" {
    write_large_spec
    export SPLIT_DISCONNECT_TURN=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    expect_status 12
    local id
    id=$(jq -er .run_id .apr/rounds/default/round_1.meta.json)
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/first-turn-held.json"
    cp "$SPLIT_CALLS/invocations" "$TEST_DIR/before-first-turn-recovery"
    capture_streams "$APR_SCRIPT" robot recover "run:default:$id" --compact
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    jq -e '.ok==false' <<< "$CAPTURED_STDOUT"
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/first-turn-held.json"
    cmp "$SPLIT_CALLS/invocations" "$TEST_DIR/before-first-turn-recovery"
    jq -e '.state=="started" and .trust.split.phase=="part1_starting" and
        .execution.attempts_count==1' .apr/rounds/default/round_1.meta.json
    [[ ! -e "$SPLIT_CALLS/2" && ! -e "$SPLIT_CALLS/harvests" && ! -e .apr/rounds/default/round_1.md ]]
}

@test "split recovery: queue recover settles the original request without a third producer" {
    write_large_spec
    export SPLIT_DISCONNECT_TURN=2
    capture_streams "$APR_SCRIPT" robot queue add 1 --compact
    expect_status 0
    local entry
    entry=$(jq -er '.data.entry_id' <<< "$CAPTURED_STDOUT")
    capture_streams "$APR_SCRIPT" robot queue run --once --compact
    expect_status 12
    jq -e '.state=="started" and .trust.split.phase=="part2_starting" and
        .execution.attempts_count==2' .apr/rounds/default/round_1.meta.json
    capture_streams "$APR_SCRIPT" robot queue run --recover --once --compact
    expect_status 0
    jq -e '.ok and .data.counts.done==1 and .data.counts.failed==0 and .data.counts.running==0' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" robot result "queue:default:$entry" --compact
    expect_status 0
    jq -e '.ok and .data.status=="completed" and .data.output_verified' <<< "$CAPTURED_STDOUT"
    [[ $(cat "$SPLIT_CALLS/harvests") == actual-review-2 && ! -e "$SPLIT_CALLS/3" ]]
    assert_split_replay 1
    cp "$SPLIT_CALLS/invocations" "$TEST_DIR/before-completed-queue"
    export SPLIT_BLOCK_ORACLE=1
    capture_streams "$APR_SCRIPT" robot queue run --recover --once --compact
    expect_status 0
    cmp "$SPLIT_CALLS/invocations" "$TEST_DIR/before-completed-queue"
}

@test "split recovery: a completed protocol interrupted before answer publication finishes offline" {
    write_large_spec
    load_apr_functions
    # Stop at the publication boundary after the real protocol, checkpoints,
    # session checks and private answer snapshot have all completed.
    capture_streams bash -c '
        source "$1"
        apr_run_publish_output() { trap - EXIT INT TERM; exit 73; }
        main run 1 --wait --no-preflight --no-retry
    ' _ "$TEST_DIR/apr_functions.bash"
    expect_status 73
    local id
    id=$(jq -er .run_id .apr/rounds/default/round_1.meta.json)
    jq -e '.state=="started" and .trust.split.phase=="completed" and
        .execution.attempts_count==2' .apr/rounds/default/round_1.meta.json
    [[ ! -e .apr/rounds/default/round_1.md && ! -e ".apr/runs/default/$id/terminal.meta.json" ]]
    cp "$SPLIT_CALLS/invocations" "$TEST_DIR/before-offline-publication"
    mv "$ORACLE_HOME_DIR/sessions" "$ORACLE_HOME_DIR/sessions-offline"
    export SPLIT_BLOCK_ORACLE=1
    capture_streams "$APR_SCRIPT" recover "run:default:$id" --json
    expect_status 0
    jq -e '.status=="completed" and .recovered and .new_producer_attempts==0 and
        .execution.attempts_count==2 and .execution.retries_count==0' <<< "$CAPTURED_STDOUT"
    cmp "$SPLIT_CALLS/invocations" "$TEST_DIR/before-offline-publication"
    cmp "$SPLIT_CALLS/2/answer.md" .apr/rounds/default/round_1.md
    [[ ! -e "$SPLIT_CALLS/harvests" && ! -e "$SPLIT_CALLS/3" ]]
    assert_split_replay 1
}
