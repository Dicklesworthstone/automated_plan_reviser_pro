#!/usr/bin/env bats
load '../helpers/test_helper.bash'

setup() {
    setup_test_environment
    load_apr_functions
    # Retain the production writer for lifecycle cases that must validate
    # actual checkpoints, beyond the isolated protocol fixtures below.
    eval "$(declare -f ledger_publish | sed '1s/ledger_publish/split_runtime_publish/')"
    cd "$TEST_PROJECT" || return
    APR_RUN_ACTIVE=true
    APR_LEDGER_DIR="$TEST_DIR/run"
    APR_LEDGER_FILE="$TEST_DIR/ledger.json"
    APR_LEDGER_RECORD="$APR_LEDGER_FILE"
    APR_RUN_OUTPUT="$APR_LEDGER_DIR/output.md"
    APR_SPLIT_PACK_DIR="$APR_LEDGER_DIR/inputs/split"
    export ORACLE_HOME_DIR="$TEST_DIR/oracle" SPLIT_FIXTURE="$TEST_DIR/provider" SPLIT_MODE=success SPLIT_TRANSCRIPT_MODE=absent
    mkdir -p "$APR_SPLIT_PACK_DIR" "$ORACLE_HOME_DIR/sessions" "$SPLIT_FIXTURE"
    export SPLIT_ACK="APR_WAITING_FOR_PART_2 $(printf 'a%.0s' {1..64})"
    printf 'Part 1 with spaces and UTF-8 café\n\n' > "$APR_SPLIT_PACK_DIR/part1.txt"
    printf 'Independent part 2, including a trailing newline.\n' > "$APR_SPLIT_PACK_DIR/part2.txt"
    local one two one_bytes two_bytes
    one=$(document_sha256_stdin < "$APR_SPLIT_PACK_DIR/part1.txt")
    two=$(document_sha256_stdin < "$APR_SPLIT_PACK_DIR/part2.txt")
    one_bytes=$(wc -c < "$APR_SPLIT_PACK_DIR/part1.txt")
    two_bytes=$(wc -c < "$APR_SPLIT_PACK_DIR/part2.txt")
    jq -nc --arg ack "$SPLIT_ACK" --arg one "$one" --arg two "$two" \
        --argjson first "$one_bytes" --argjson second "$two_bytes" \
        '{version:1,ack:$ack,limit_bytes:1024,spec_split_bytes:12,
          parts:[{part:1,sha256:$one,bytes:$first},{part:2,sha256:$two,bytes:$second}]}' > "$APR_SPLIT_PACK_DIR/plan.json"
    jq '{inputs:{size_policy:{split:.}},execution:{attempts_count:0}}' "$APR_SPLIT_PACK_DIR/plan.json" > "$APR_LEDGER_FILE"
    # Exercise the protocol in isolation. Full-ledger persistence and CLI runs
    # are exercised separately. Keep every checkpoint for crash assertions.
    ledger_publish() {
        local phase meta
        phase=$(jq -r .trust.split.phase "$1") || return 1
        cp "$1" "$SPLIT_FIXTURE/checkpoint-$phase.json" || return 1
        if [[ "$SPLIT_MODE" == late_rebind && "$phase" == part2_starting ]]; then
            meta="$ORACLE_HOME_DIR/sessions/actual-first-9/meta.json"
            jq '.browser.runtime.conversationId="substituted"' "$meta" > "$meta.changed" && mv "$meta.changed" "$meta"
        fi
    }
    apr_run_event() { :; }
    ORACLE_CMD=("$SPLIT_FIXTURE/oracle")
    cat > "${ORACLE_CMD[0]}" <<'ORACLE'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == session ]]; then
    [[ "$#" -eq 3 && "$3" == --render ]]
    printf '%s\n' "$*" >> "$SPLIT_FIXTURE/attachments"
    exit 0
fi
if [[ "$1" == --help ]]; then
    if [[ "$SPLIT_MODE" == api_only ]]; then
        printf '%s\n' '--followup <sessionId|responseId> Continue an API response.' '--browser-follow-up <prompt> Browser follow-up chain.'
    else
        [[ "$SPLIT_MODE" == old_archive ]] || echo '--browser-archive <mode>'
        printf '%s\n' '--followup <sessionId|responseId>  Continue a stored ChatGPT' '  browser conversation or an OpenAI/Azure Responses API run.'
    fi
    exit 0
fi
parent='' sink='' chat=chat-123 origin=https://chatgpt.com remote='' token='' archive='' wait_mode=false preview=false
while (($#)); do
    case "$1" in
        --dry-run) [[ "$2" == json ]]; preview=true; shift 2 ;;
        --followup) parent=$2; shift 2 ;;
        --wait) wait_mode=true; shift ;;
        --browser-archive) archive=$2; shift 2 ;;
        --write-output) sink=$2; shift 2 ;;
        --remote-host) remote=$2; shift 2 ;;
        --remote-token) token=$2; shift 2 ;;
        --file) exit 78 ;;
        -p) prompt=$2; shift 2 ;;
        *) shift ;;
    esac
done
if [[ "$preview" == true ]]; then
    printf 'Preview JSON\n'
    jq -nc --arg prompt "$prompt" '{engine:"browser",inlineFileCount:0,attachments:[],composerText:$prompt}'
    exit 0
fi
[[ "$remote" == 'remote:999' && "$token" == '--file' && "$wait_mode" == true ]]
if [[ "$SPLIT_MODE" == old_archive ]]; then [[ -z "$archive" ]]; else [[ "$archive" == never ]]; fi
if [[ -z "$parent" ]]; then turn=1; id=actual-first-9; else turn=2; id=actual-child-11; fi
printf '%s\n' "$turn $parent" >> "$SPLIT_FIXTURE/launches"
printf '%s' "$prompt" > "$SPLIT_FIXTURE/prompt$turn"
[[ "$SPLIT_MODE" != "disconnect$turn" ]] || exit 57
if [[ "$turn" == 1 ]]; then
    case "$SPLIT_MODE" in
        wrong_ack) printf '%s\n\n' "$SPLIT_ACK" > "$sink" ;;
        embedded_nul) printf '%s\0' "$SPLIT_ACK" > "$sink" ;;
        *) printf '%s\r\n' "$SPLIT_ACK" > "$sink" ;;
    esac
else
    [[ "$parent" == 'actual-first-9' ]]
    printf 'completed second answer. %.0s' {1..120} > "$sink"
    [[ "$SPLIT_MODE" != wrong_lineage ]] || parent=unrelated
    [[ "$SPLIT_MODE" != wrong_chat ]] || chat=other-chat
    [[ "$SPLIT_MODE" != foreign_origin ]] || origin=https://example.org
fi
[[ "$SPLIT_MODE" != "missing$turn" ]] || exit 0
dir="$ORACLE_HOME_DIR/sessions/$id"
mkdir "$dir"
jq -nc --arg id "$id" --arg sink "$sink" --arg chat "$chat" --arg origin "$origin" --arg parent "$parent" --arg stamp "$(date -u +%FT%TZ)" '
    {id:$id,createdAt:$stamp,status:"completed",mode:"browser",options:{browserConfig:{},writeOutputPath:$sink,
      followupSessionId:(if $parent=="" then null else $parent end)},browser:{runtime:{conversationId:$chat,
      tabUrl:($origin+"/c/"+$chat)}}}' > "$dir/meta.json"
if [[ "$SPLIT_TRANSCRIPT_MODE" != absent ]]; then
    mkdir -p "$dir/artifacts"
    transcript="$dir/artifacts/transcript.md"
    {
        printf '# Oracle Browser Transcript\n\nConversation: %s/c/%s\n\n## Prompt\n\n' "$origin" "$chat"
        if [[ "$SPLIT_TRANSCRIPT_MODE" == mismatch_first && "$turn" == 1 ]]; then
            printf 'A different composer was recorded for the first turn.'
        else
            cat "$SPLIT_FIXTURE/prompt$turn"
        fi
        printf '\n\n## Answer\n\n'
        jq -Rsj 'sub("^[\\s\uFEFF]+";"") | sub("[\\s\uFEFF]+\\z";"")' < "$sink"
        printf '\n'
    } > "$transcript"
    if command -v sha256sum >/dev/null; then transcript_hash=$(sha256sum "$transcript")
    else transcript_hash=$(shasum -a 256 "$transcript"); fi
    transcript_hash=${transcript_hash%% *}
    transcript_bytes=$(wc -c < "$transcript")
    jq --arg path "$transcript" --arg hash "$transcript_hash" --argjson bytes "$transcript_bytes" \
        --arg url "$origin/c/$chat" '.artifacts=[{kind:"transcript",path:$path,sha256:$hash,sizeBytes:$bytes,
            mimeType:"text/markdown",validation:{ok:true},sourceUrl:$url}]' "$dir/meta.json" > "$dir/meta.transcript.json"
    cp "$dir/meta.transcript.json" "$dir/meta.json"
fi
if [[ "$SPLIT_MODE" == ambiguous && "$turn" == 1 ]]; then
    mkdir "$ORACLE_HOME_DIR/sessions/duplicate"
    jq '.id="duplicate"' "$dir/meta.json" > "$ORACLE_HOME_DIR/sessions/duplicate/meta.json"
fi
ORACLE
    chmod +x "${ORACLE_CMD[0]}"
}

teardown() { teardown_test_environment; }

split_review() {
    run_oracle_with_retry --engine browser -m gpt-model --file original.md --slug example \
        --write-output "$APR_RUN_OUTPUT" --browser-attachments never --heartbeat 30 \
        --remote-host 'remote:999' --remote-token '--file' -p 'original unsplit prompt'
}

@test "split capability requires browser conversation continuation" {
    oracle_split_supported latest
    oracle_split_supported gpt-5.5-pro
    ! oracle_split_supported gemini-3-pro
    ! oracle_split_supported gpt-5.1-codex
    export SPLIT_MODE=api_only
    ! oracle_split_supported
    [[ ! -e "$SPLIT_FIXTURE/launches" ]]
}

@test "split sends exact packed bytes, verifies the actual parent and publishes only the child" {
    split_review
    [[ "$ORACLE_FAILURE_KIND" == ok && "$APR_ATTEMPTS_COUNT" == 2 && "$APR_RETRIES_COUNT" == 0 ]]
    cmp "$SPLIT_FIXTURE/prompt1" "$APR_SPLIT_PACK_DIR/part1.txt"
    cmp "$SPLIT_FIXTURE/prompt2" "$APR_SPLIT_PACK_DIR/part2.txt"
    printf '1 \n2 actual-first-9\n' | cmp - "$SPLIT_FIXTURE/launches"
    cmp "$APR_RUN_OUTPUT" "$APR_LEDGER_DIR/split-execution/part2-answer.md"
    local hash
    hash=$(document_sha256_stdin < "$APR_RUN_OUTPUT")
    jq -e --arg hash "$hash" '.trust.split | .phase=="completed" and .ack_matched and
        .part1.id=="actual-first-9" and .part2.id=="actual-child-11" and .part1.conversation_id==.part2.conversation_id and
        .answer_sha256==$hash and [.invocations[].turn]==[1,2] and
        (.invocations[1].oracle_args as $args | $args[($args|index("--followup"))+1]=="actual-first-9" and
           $args[($args|index("--remote-token"))+1]=="[redacted]" and ($args|index("--file"))==null and
           $args[($args|index("-p"))+1]=="[redacted]" and $args[($args|index("--slug"))+1]=="example-part2")' "$APR_LEDGER_RECORD"
    jq -e '.retry_guard.reason=="split_part2_unresolved" and .execution.attempts_count==2 and
        .trust.split.ack_matched' "$SPLIT_FIXTURE/checkpoint-part2_starting.json"
    local first_hash second_hash ack_hash
    first_hash=$(document_sha256_stdin < "$APR_LEDGER_DIR/split-execution/part1.inventory")
    second_hash=$(document_sha256_stdin < "$APR_LEDGER_DIR/split-execution/part2.inventory")
    ack_hash=$(document_sha256_stdin < "$APR_LEDGER_DIR/split-execution/part1-ack.md")
    jq -e --arg first "$first_hash" '.trust.split.inventory_sha256=={part1:$first,part2:null} and
        .trust.split.ack_sha256==null' "$SPLIT_FIXTURE/checkpoint-part1_starting.json"
    jq -e --arg first "$first_hash" --arg ack "$ack_hash" '.trust.split.inventory_sha256=={part1:$first,part2:null} and
        .trust.split.ack_sha256==$ack' "$SPLIT_FIXTURE/checkpoint-part1_acknowledged.json"
    jq -e --arg first "$first_hash" --arg second "$second_hash" --arg ack "$ack_hash" '
        .trust.split.inventory_sha256=={part1:$first,part2:$second} and .trust.split.ack_sha256==$ack' "$APR_LEDGER_RECORD"
    [[ ! -e "$APR_LEDGER_DIR/oracle-session-start" && -z "$(oracle_session_for_run)" ]]
}

@test "split detects modified part 2 before paying for part 1" {
    printf 'changed' >> "$APR_SPLIT_PACK_DIR/part2.txt"
    local code=0
    split_review || code=$?
    [[ "$code" == 4 && "$APR_ATTEMPTS_COUNT" == 0 && ! -e "$SPLIT_FIXTURE/launches" ]]
}

@test "split rejects extra ACK lines before sending anything else" {
    export SPLIT_MODE=wrong_ack
    local code=0
    split_review || code=$?
    [[ "$code" == 4 && "$APR_ATTEMPTS_COUNT" == 1 && ! -e "$APR_RUN_OUTPUT" ]]
    jq -e '.trust.split.phase=="ack_rejected" and .trust.split.ack_matched==false' "$APR_LEDGER_RECORD"
}

@test "split rejects binary ACK bytes without shell substitution normalizing them" {
    export SPLIT_MODE=embedded_nul
    local code=0
    split_review || code=$?
    [[ "$code" == 4 && "$APR_ATTEMPTS_COUNT" == 1 && ! -e "$APR_RUN_OUTPUT" ]]
}

assert_split_hold() {
    export SPLIT_MODE="$1"
    local expected="$2" code=0
    split_review || code=$?
    [[ "$code" == 12 && "$ORACLE_FAILURE_KIND" == session_uncertain && "$APR_ATTEMPTS_COUNT" == "$expected" ]]
    [[ "$(wc -l < "$SPLIT_FIXTURE/launches")" -eq "$expected" && ! -e "$APR_RUN_OUTPUT" ]]
    jq -e --arg reason "split_part${expected}_unresolved" '.retry_guard.reason==$reason' "$APR_LEDGER_RECORD"
    [[ ! -e "$APR_LEDGER_DIR/oracle-session-start" ]]
}

@test "split holds a disconnected first submission even with no session metadata" {
    assert_split_hold disconnect1 1
    [[ "$ORACLE_EXIT_CODE" == 57 ]]
}

@test "split refuses a correct ACK with ambiguous first-session identity" {
    assert_split_hold ambiguous 1
}

@test "split holds a disconnected second submission without repeating either turn" {
    assert_split_hold disconnect2 2
    [[ "$ORACLE_EXIT_CODE" == 57 ]]
}

@test "split refuses child output from a different chat" {
    assert_split_hold wrong_chat 2
}

@test "split refuses child output without the exact native followup parent" {
    assert_split_hold wrong_lineage 2
}

@test "split refuses unbound child output even when it looks complete" {
    assert_split_hold missing2 2
}

@test "split preserves an interrupted worker's unresolved checkpoint across reentry" {
    assert_split_hold disconnect2 2
    ledger_reset_execution
    local code=0
    split_review || code=$?
    [[ "$code" == 12 && "$ORACLE_FAILURE_KIND" == session_uncertain && "$APR_ATTEMPTS_COUNT" == 2 ]]
    [[ "$(wc -l < "$SPLIT_FIXTURE/launches")" -eq 2 && ! -e "$APR_RUN_OUTPUT" ]]
}

@test "split works when a compatible Oracle predates optional conversation archiving" {
    export SPLIT_MODE=old_archive
    split_review
    [[ "$ORACLE_FAILURE_KIND" == ok && "$APR_ATTEMPTS_COUNT" == 2 ]]
    jq -e 'all(.trust.split.invocations[]; (.oracle_flags_used|index("--browser-archive"))==null)' "$APR_LEDGER_RECORD"
}

@test "split rejects a matching child conversation ID reported on a foreign origin" {
    assert_split_hold foreign_origin 2
}

@test "split refuses a parent rebound during the second launch checkpoint" {
    export SPLIT_MODE=late_rebind
    local code=0
    split_review || code=$?
    [[ "$code" == 12 && "$APR_ATTEMPTS_COUNT" == 1 && "$ORACLE_FAILURE_KIND" == session_uncertain ]]
    [[ "$(wc -l < "$SPLIT_FIXTURE/launches")" -eq 1 && ! -e "$APR_RUN_OUTPUT" ]]
    jq -e '.trust.split.phase=="part2_parent_changed" and (.trust.split.invocations|length)==1 and
        .retry_guard.reason=="split_parent_changed" and .execution.attempts_count==1' "$APR_LEDGER_RECORD"
}

# Build the real ledger, accepted-input snapshot and split plan used by the
# command path. The provider remains local; persistence and readers are real.
prepare_runtime_split() {
    ledger_publish() {
        split_runtime_publish "$@" || return $?
        local phase meta
        phase=$(jq -r '.trust.split.phase // empty' "$1") || return 1
        if [[ -n "$phase" ]]; then cp "$1" "$SPLIT_FIXTURE/checkpoint-$phase.json" || return 1; fi
        if [[ "$SPLIT_MODE" == late_rebind && "$phase" == part2_starting ]]; then
            meta="$ORACLE_HOME_DIR/sessions/actual-first-9/meta.json"
            jq '.browser.runtime.conversationId="substituted"' "$meta" > "$meta.changed" && mv "$meta.changed" "$meta"
        fi
    }
    setup_test_workflow default
    cat > .apr/workflows/default.yaml <<'YAML'
name: default
documents:
  readme: README.md
  spec: SPECIFICATION.md
  implementation: IMPLEMENTATION.md
oracle:
  model: gpt-model
  thinking_time: heavy
rounds:
  output_dir: .apr/rounds/default
template: |
  Review the attached README and specification for missing requirements.
YAML
    awk 'BEGIN {for (i=0;i<590;i++) printf "Requirement %04d preserves every résumé byte.\n",i}' > SPECIFICATION.md
    export APR_SIZE_POLICY=split APR_MAX_PROMPT_BYTES=16000 APR_MAX_BUNDLE_BYTES=16000 APR_ALLOW_NONPRO_MODELS=1
    local manifest prompt resolved
    APR_RUN_WORKFLOW=default; APR_RUN_ROUND=1
    APR_RUN_VALIDATION=$(validate_workflow_local default 1 false)
    jq -e '.valid and .resolved.size_policy.split!=null' <<< "$APR_RUN_VALIDATION"
    manifest=$(jq -c .resolved.manifest <<< "$APR_RUN_VALIDATION")
    prompt=$(build_revision_prompt false .apr/workflows/default.yaml "$manifest")
    resolved=$(jq -c '.resolved | {readme:.readme_path,spec:.spec_path,implementation:.implementation_path,
        model,thinking_time,output_dir,impl_every_n}' <<< "$APR_RUN_VALIDATION")
    apr_run_begin default 1 apr-default-round-1 .apr/workflows/default.yaml .apr/rounds/default/round_1.md
    apr_capture_replay_bundle .apr/workflows/default.yaml "$manifest" "$prompt" "$resolved"
    ledger_bind_invocation gpt-model heavy --engine browser -m gpt-model --write-output "$APR_RUN_OUTPUT" -p "$prompt"
    SPLIT_ACK=$(jq -r .ack "$APR_SPLIT_PACK_DIR/plan.json")
}

@test "split persists parent-change hold through the real ledger schema" {
    prepare_runtime_split
    export SPLIT_MODE=late_rebind
    local code=0 mutation record
    split_review || code=$?
    [[ "$code" == 12 && "$APR_ATTEMPTS_COUNT" == 1 ]]
    [[ $(wc -l < "$SPLIT_FIXTURE/launches") -eq 1 && ! -e "$APR_RUN_OUTPUT" ]]
    ledger_validate < "$APR_LEDGER_FILE"
    cmp "$APR_LEDGER_RECORD" "$APR_LEDGER_FILE"
    jq -e '.state=="started" and .execution.attempts_count==1 and .trust.split.phase=="part2_parent_changed" and
        .trust.split.ack_matched and .trust.split.part2==null and (.trust.split.invocations|length)==1 and
        .retry_guard.reason=="split_parent_changed"' "$APR_LEDGER_FILE"
    record=$(apr_run_status_data "run:default:$APR_LEDGER_RUN_ID")
    jq -e '.split.phase=="part2_parent_changed" and .submission_hold.reason=="split_parent_changed"' <<< "$record"
    for mutation in '.execution.attempts_count=2' '.trust.split.ack_matched=false' \
        '.trust.split.inventory_sha256.part1="changed"' '.trust.split.inventory_sha256.part2=null' \
        '.trust.split.ack_sha256=null'; do
        run ledger_validate <<< "$(jq "$mutation" "$APR_LEDGER_FILE")"
        [[ "$status" -ne 0 ]]
    done
    # Optional pins strengthen new records without invalidating old ones.
    jq 'del(.trust.split.inventory_sha256,.trust.split.ack_sha256)' "$APR_LEDGER_FILE" | ledger_validate
    run attach_session "run:default:$APR_LEDGER_RUN_ID"
    [[ "$status" -eq 4 && ! -e "$SPLIT_FIXTURE/attachments" ]]
}

@test "split run references attach to the exact child and reject changed lineage or evidence" {
    prepare_runtime_split
    split_review
    ledger_validate < "$APR_LEDGER_FILE"
    attach_session "run:default:$APR_LEDGER_RUN_ID"
    printf 'session actual-child-11 --render\n' | cmp - "$SPLIT_FIXTURE/attachments"
    [[ $(wc -l < "$SPLIT_FIXTURE/launches") -eq 2 ]]

    # A completed child can be durably pinned for recovery before harvesting.
    jq '.trust.split.phase="part2_recovering" | .trust.split.answer_sha256=null' "$APR_LEDGER_FILE" | ledger_validate
    run ledger_validate <<< "$(jq '.trust.split.phase="part2_recovering" | .trust.split.answer_sha256=null | .trust.split.part2=null' "$APR_LEDGER_FILE")"
    [[ "$status" -ne 0 ]]

    local metadata="$ORACLE_HOME_DIR/sessions/actual-child-11/meta.json" mutation
    cp "$metadata" "$TEST_DIR/child.original.json"
    for mutation in '.options.followupSessionId="unrelated"' '.browser.runtime.conversationId="another-chat"' \
        '.browser.runtime.tabUrl="https://example.org/c/chat-123"' '.status="running"'; do
        jq "$mutation" "$TEST_DIR/child.original.json" > "$metadata"
        run attach_session "run:default:$APR_LEDGER_RUN_ID"
        [[ "$status" -eq 4 && $(wc -l < "$SPLIT_FIXTURE/attachments") -eq 1 ]]
    done
    cp "$TEST_DIR/child.original.json" "$metadata"

    # A syntactically valid ACK with different newline bytes fails its pin.
    cp "$APR_LEDGER_DIR/split-execution/part1-ack.md" "$TEST_DIR/original-ack"
    printf '%s\n' "$SPLIT_ACK" > "$APR_LEDGER_DIR/split-execution/part1-ack.md"
    run attach_session "run:default:$APR_LEDGER_RUN_ID"
    [[ "$status" -eq 4 && $(wc -l < "$SPLIT_FIXTURE/attachments") -eq 1 ]]
    cp "$TEST_DIR/original-ack" "$APR_LEDGER_DIR/split-execution/part1-ack.md"

    # Current ambiguity cannot be resolved by falling back to the parent.
    mkdir "$ORACLE_HOME_DIR/sessions/duplicate-child"
    jq '.id="duplicate-child"' "$metadata" > "$ORACLE_HOME_DIR/sessions/duplicate-child/meta.json"
    run attach_session "run:default:$APR_LEDGER_RUN_ID"
    [[ "$status" -eq 4 && $(wc -l < "$SPLIT_FIXTURE/attachments") -eq 1 ]]
    [[ $(wc -l < "$SPLIT_FIXTURE/launches") -eq 2 ]]
}

prepare_runtime_transcript() {
    prepare_runtime_split
    apr_verify_split_composer gpt-model
    export SPLIT_TRANSCRIPT_MODE=matched
    split_review
    apr_run_publish_output 0
    ledger_write_finish_success "$APR_RUN_OUTPUT_PATH"
    ledger_validate < "$APR_LEDGER_FILE"
    jq -e '.trust.composer_transcript as $report | .state=="finished" and $report.protocol=="split" and
        $report.status=="matched" and [$report.parts[].part]==[1,2] and
        $report.parts[0].session_id==.trust.split.part1.id and
        $report.parts[1].session_id==.trust.split.part2.id and
        $report.parts[0].expected_composer_sha256==.inputs.size_policy.split.parts[0].sha256 and
        $report.parts[1].expected_composer_sha256==.inputs.size_policy.split.parts[1].sha256 and
        all($report.parts[];.status=="matched" and .observed_composer_sha256==.expected_composer_sha256)' \
        "$APR_LEDGER_FILE"
}

assert_transcript_mutation_refused() {
    local mutation="$1"
    run ledger_validate <<< "$(jq "$mutation" "$APR_LEDGER_FILE")"
    if [[ "$status" -eq 0 ]]; then
        printf 'Ledger accepted contradictory transcript evidence: %s\n' "$mutation" >&2
        return 1
    fi
}

@test "split transcript schema binds each turn to its actual session and retained prompt while accepting legacy ledgers" {
    prepare_runtime_transcript
    local mutation
    for mutation in '.trust.composer_transcript.parts |= reverse' \
        '.trust.composer_transcript.parts[1].part=1' \
        '.trust.composer_transcript.parts[0].session_id=.trust.split.part2.id' \
        '.trust.composer_transcript.parts[1].session_id="foreign-child"' \
        '.inputs.size_policy.split.parts[1].sha256 as $other |
            .trust.composer_transcript.parts[0].expected_composer_sha256=$other |
            .trust.composer_transcript.parts[0].observed_composer_sha256=$other'; do
        assert_transcript_mutation_refused "$mutation"
    done
    # Older completed runs had no actual-composer report. New observation
    # fields must not make their existing valid ledgers unreadable.
    jq 'del(.trust.composer_transcript)' "$APR_LEDGER_FILE" | ledger_validate
    jq '.trust.composer_transcript=null' "$APR_LEDGER_FILE" | ledger_validate
    [[ $(wc -l < "$SPLIT_FIXTURE/launches") -eq 2 ]]
}

@test "split transcript schema rejects contradictory aggregate status and malformed proof" {
    prepare_runtime_transcript
    local mutation
    for mutation in '.trust.composer_transcript.status="mismatch"' \
        '.trust.composer_transcript.status="mismatch" | .trust.composer_transcript.parts[0].status="mismatch"' \
        '.trust.composer_transcript.parts[0].observed_composer_sha256=("0"*64)' \
        'del(.trust.composer_transcript.parts[1].artifact_sha256)' \
        '.trust.composer_transcript.parts[1].artifact_sha256="not-a-digest"' \
        '.trust.composer_transcript.parts[1].observed_composer_sha256=null' \
        '.trust.composer_transcript.extra="unrecognized"' \
        '.trust.composer_transcript.parts[0].extra=true' \
        '.trust.composer_transcript.protocol="single"' \
        '.trust.composer_transcript.parts=[] | .trust.composer_transcript.status="unavailable"' \
        '.trust.composer_transcript.parts|=[.[0]] | .trust.composer_transcript.status="unavailable"' \
        '.trust.split_composer={status:"unverifiable",reason:"split_composer_mismatch",part:1}'; do
        assert_transcript_mutation_refused "$mutation"
    done
    # Missing and malformed provider artifacts are distinct valid states;
    # neither may be promoted to a matched aggregate by retaining turn 1.
    for mutation in '.trust.composer_transcript.parts[1] |= {part,session_id,expected_composer_sha256,status:"unavailable"} |
            .trust.composer_transcript.status="unavailable"' \
        '.trust.composer_transcript.parts[1] |= {part,session_id,expected_composer_sha256,status:"unverifiable"} |
            .trust.composer_transcript.status="unverifiable"' \
        '.trust.composer_transcript.parts[1].observed_composer_sha256=("0"*64) |
            .trust.composer_transcript.parts[1].status="mismatch" | .trust.composer_transcript.status="mismatch"'; do
        jq "$mutation" "$APR_LEDGER_FILE" | ledger_validate
        assert_transcript_mutation_refused "$mutation | .trust.composer_transcript.status=\"matched\""
    done
    ledger_validate < "$APR_LEDGER_FILE"
}

@test "split transcript schema retains a first-turn mismatch without accepting an unsubmitted second turn" {
    prepare_runtime_split
    apr_verify_split_composer gpt-model
    export SPLIT_TRANSCRIPT_MODE=mismatch_first
    local code=0 mutation
    split_review || code=$?
    [[ "$code" == 4 && "$APR_ATTEMPTS_COUNT" == 1 && "$ORACLE_FAILURE_KIND" == split_validation_failed ]]
    [[ $(wc -l < "$SPLIT_FIXTURE/launches") -eq 1 && ! -e "$APR_RUN_OUTPUT" ]]
    ledger_validate < "$APR_LEDGER_FILE"
    jq -e '.trust.split.phase=="part1_transcript_rejected" and .trust.split.ack_matched and
        .trust.split.part2==null and .trust.split.inventory_sha256.part2==null and
        .trust.composer_transcript.protocol=="split" and .trust.composer_transcript.status=="mismatch" and
        [.trust.composer_transcript.parts[].part]==[1] and
        .trust.composer_transcript.parts[0].status=="mismatch"' "$APR_LEDGER_FILE"
    for mutation in 'del(.trust.composer_transcript)' \
        '.trust.composer_transcript.status="matched"' \
        '.trust.composer_transcript.parts[0].status="matched"' \
        '.trust.split.ack_matched=false' \
        '.trust.split.part2=.trust.split.part1' \
        '.trust.composer_transcript.parts += [.trust.composer_transcript.parts[0] | .part=2]' \
        '.execution.attempts_count=2'; do
        assert_transcript_mutation_refused "$mutation"
    done
}
