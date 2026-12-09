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
    mkdir -p "$SPLIT_CALLS" "$TEST_DIR/bin"
    cat > "$TEST_DIR/bin/oracle" <<'ORACLE'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "${1:-}" >> "$SPLIT_CALLS/invocations"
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
    session) exit 41 ;;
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
mkdir -p "$ORACLE_HOME_DIR/sessions/$id"
case "$prompt" in
    APR_BUNDLE_PART=1/2*)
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
            [[ "$archive" == never && "$attachments" == never && "$file_count" -eq 0 && "$parent" == "actual-review-$((number-1))" ]]
        else
            [[ "$file_count" -ge 2 && -z "$parent" ]]
        fi
        for ((line=0;line<90;line++)); do echo "Recommendation $line for the complete specification."; done > "$sink" ;;
esac
jq -nc --arg id "$id" --arg path "$sink" --arg parent "$parent" --arg now "$(date -u +%FT%TZ)" '
    {id:$id,createdAt:$now,mode:"browser",status:"completed",
     options:{browserConfig:{},writeOutputPath:$path,followupSessionId:(if $parent=="" then null else $parent end)},
     browser:{runtime:{conversationId:"review-chat",tabUrl:"https://chatgpt.com/c/review-chat"}}}' \
    > "$ORACLE_HOME_DIR/sessions/$id/meta.json"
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
