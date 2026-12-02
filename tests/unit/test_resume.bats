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
    export APR_RESUME_NETWORK="$TEST_DIR/network-calls" APR_RESUME_BLOCK=0 APR_RESUME_EXIT=0
    export APR_RESUME_REVIEW_TEXT='A complete review with meaningful architecture and integration feedback.'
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
for ((line=0;line<100;line++)); do printf '%s\n' "$APR_RESUME_REVIEW_TEXT"; done > "$output"
exit "$APR_RESUME_EXIT"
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
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight "$@"
    if [[ "$CAPTURED_STATUS" -ne 0 ]]; then
        printf 'Initial review failed (exit %s):\n%s\n' "$CAPTURED_STATUS" "$CAPTURED_STDERR" >&2
        return 1
    fi
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/original-ledger"
    cp .apr/rounds/default/round_1.md "$TEST_DIR/original-answer"
    cp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
    export APR_RESUME_BLOCK=1
}

@test "backfill provenance: reconstruct the reviewed documents and completion time after current inputs change" {
    local line
    for ((line=0;line<700;line++)); do printf 'Implementation detail %d for the reviewed specification.\n' "$line"; done > IMPLEMENTATION.md
    export APR_SIZE_POLICY=auto-trim APR_MAX_BUNDLE_BYTES=22000
    resume_completed_fixture --include-impl
    local metrics=.apr/analytics/default/metrics.json
    jq '.rounds[0] | {documents,timestamp,run_id}' "$metrics" > "$TEST_DIR/live-metrics"
    jq -e --argjson original "$(wc -c < IMPLEMENTATION.md)" '.documents |
        .readme.word_count>0 and .spec.word_count>0 and .implementation.char_count>0 and
        .implementation.char_count<$original' "$TEST_DIR/live-metrics"
    printf 'Unrelated new specification\n' > SPECIFICATION.md
    mv README.md "$TEST_DIR/old-readme"
    touch -t 202002020202 .apr/rounds/default/round_1.md
    mv "$metrics" "$TEST_DIR/original-metrics"
    capture_streams bash "$APR_SCRIPT" backfill
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --slurpfile live "$TEST_DIR/live-metrics" '.rounds[0] |
        .backfilled and ({documents,timestamp,run_id}==$live[0])' "$metrics"
    # An existing integrity claim cannot be replaced with new workspace bytes.
    cp "$metrics" "$TEST_DIR/rebuilt-metrics"
    local snapshot
    snapshot=$(jq -r .run_id "$TEST_DIR/original-ledger")
    snapshot=".apr/runs/default/$snapshot/inputs/spec/SPECIFICATION.md"
    chmod u+w "$snapshot"
    printf 'Modified retained input\n' > "$snapshot"
    capture_streams bash "$APR_SCRIPT" backfill --force
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    cmp "$metrics" "$TEST_DIR/rebuilt-metrics"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
}

@test "integration provenance: retargeting a workflow preserves the reviewed spec, model and generation" {
    resume_completed_fixture
    local id original
    id=$(jq -r .run_id "$TEST_DIR/original-ledger")
    original=$(document_sha256_stdin < SPECIFICATION.md)
    cp SPECIFICATION.md future.md
    sed -e 's/spec: SPECIFICATION.md/spec: future.md/' -e 's/5.2 Thinking/Future Reviewer/' \
        -e 's@output_dir: .apr/rounds/default@output_dir: future-output@' \
        .apr/workflows/default.yaml > "$TEST_DIR/retargeted.yaml"
    cp "$TEST_DIR/retargeted.yaml" .apr/workflows/default.yaml
    mkdir future-output
    printf 'An unrelated review for the newly configured destination.\n' > future-output/round_1.md
    capture_streams bash "$APR_SCRIPT" robot integrate 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$id" --arg hash "$original" '.data as $d | $d.spec_path=="SPECIFICATION.md" and
        $d.provenance=={source:"run_ledger",run_id:$id,reviewer_model:"5.2 Thinking",spec_status:"matched",
            reviewed_spec_sha256:$hash,current_spec_sha256:$hash} and
        ($d.prompt|contains("Future Reviewer") or contains("future.md") or contains("unrelated review")|not)' <<< "$CAPTURED_STDOUT"
    printf 'A revision after the review.\n' >> SPECIFICATION.md
    capture_streams bash "$APR_SCRIPT" integrate 1 --quiet
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == *'specification document at: SPECIFICATION.md'* &&
       "$CAPTURED_STDOUT" == *'specification has changed since this review'* && "$CAPTURED_STDERR" == *'have changed since run'* ]]
    local human="$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot integrate 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(jq -r .data.prompt <<< "$CAPTURED_STDOUT") == "$human" ]]
    jq -e '.data.provenance | .spec_status=="changed" and .current_spec_sha256!=.reviewed_spec_sha256' <<< "$CAPTURED_STDOUT"
    mv SPECIFICATION.md "$TEST_DIR/original-spec-moved"
    capture_streams bash "$APR_SCRIPT" robot integrate 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .data.kind=="spec_unavailable"' <<< "$CAPTURED_STDOUT"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
}

@test "integration provenance: prompt exports preserve input files through aliases and hardlinks" {
    resume_completed_fixture
    cp SPECIFICATION.md "$TEST_DIR/expected-spec"
    cp README.md "$TEST_DIR/expected-readme"
    ln SPECIFICATION.md spec-hardlink
    ln README.md readme-hardlink
    ln -s .apr/rounds/default/round_1.md review-symlink
    local path target reference
    reference="run:default:$(jq -r .run_id "$TEST_DIR/original-ledger")"
    for target in 1 "$reference"; do
        for path in ./SPECIFICATION.md spec-hardlink ./README.md readme-hardlink review-symlink .apr/rounds/default/round_1.md; do
            capture_streams bash "$APR_SCRIPT" integrate "$target" --output "$path"
            [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]
        done
    done
    cmp SPECIFICATION.md "$TEST_DIR/expected-spec"
    cmp README.md "$TEST_DIR/expected-readme"
    cmp .apr/rounds/default/round_1.md "$TEST_DIR/original-answer"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
}

@test "integration target: historical receipts retain the original review after a forced successor" {
    resume_forced_reader_fixture
    local original reference
    original=$(jq -r .run_id ".apr/runs/default/$RESUME_READER_ID/prior.meta.json")
    reference="run:default:$original"
    # Receipt integration needs the recorded inputs, not today's configuration.
    mv .apr/workflows/default.yaml "$TEST_DIR/reviewed-workflow.yaml"
    capture_streams env APR_CHECK_UPDATES=1 bash "$APR_SCRIPT" integrate "$reference" --quiet
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == *Original-generation* &&
       "$CAPTURED_STDOUT" != *Revised-generation* ]]
    local human="$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot integrate "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg target "$reference" --arg id "$original" --arg prompt "$human" '
        .ok and .data.result_target==$target and .data.workflow=="default" and .data.round==1 and
        .data.provenance.run_id==$id and .data.provenance.spec_status=="matched" and
        .data.provenance.reviewer_model=="5.2 Thinking" and .data.spec_path=="SPECIFICATION.md" and
        .data.prompt==$prompt' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" integrate "$reference" --output "$TEST_DIR/integration-prompt.md"
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$TEST_DIR/integration-prompt.md") == "$human" ]]
    # The numeric selector deliberately continues to choose the newest success.
    capture_streams bash "$APR_SCRIPT" robot integrate 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$RESUME_READER_ID" '.ok and .data.result_target==null and .data.provenance.run_id==$id and
        (.data.prompt|contains("Revised-generation")) and (.data.prompt|contains("Original-generation")|not)' <<< "$CAPTURED_STDOUT"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/reader-provider-calls"
    [[ ! -e "$APR_RESUME_NETWORK" ]]
}

@test "integration target: a queue reuse receipt stays bound to its paid run after a force" {
    resume_completed_fixture
    local reference original
    original=$(jq -r .run_id "$TEST_DIR/original-ledger")
    capture_streams bash "$APR_SCRIPT" robot queue add 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    reference=$(jq -er .data.result_target <<< "$CAPTURED_STDOUT")
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
    capture_streams bash "$APR_SCRIPT" robot result "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$original" '.ok and .data.reused and .data.run_id==$id and .data.run_queue_entry_id==null' <<< "$CAPTURED_STDOUT"
    export APR_RESUME_BLOCK=0 APR_RESUME_REVIEW_TEXT='A newer paid review which this queue receipt must not integrate.'
    capture_streams bash "$APR_SCRIPT" run 1 --force --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    export APR_RESUME_BLOCK=1
    cp "$APR_RESUME_CALLS" "$TEST_DIR/integration-target-calls"
    cp .apr/queue/default.events.jsonl "$TEST_DIR/integration-target-queue"
    capture_streams bash "$APR_SCRIPT" robot integrate "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$original" --arg target "$reference" '.ok and .data.result_target==$target and
        .data.provenance.run_id==$id and (.data.prompt|contains("meaningful architecture")) and
        (.data.prompt|contains("newer paid review")|not)' <<< "$CAPTURED_STDOUT"
    local expected
    expected=$(jq -r .data.prompt <<< "$CAPTURED_STDOUT")
    capture_streams bash "$APR_SCRIPT" integrate "$reference" --quiet
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == "$expected" ]]
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/integration-target-calls"
    cmp .apr/queue/default.events.jsonl "$TEST_DIR/integration-target-queue"
    [[ ! -e "$APR_RESUME_NETWORK" ]]
}

@test "integration target: explicit workflow identity overrides ambient workflow selection" {
    setup_test_workflow alternate
    mv README.md alternate-readme.md
    sed 's/README.md/alternate-readme.md/g' .apr/workflows/alternate.yaml > "$TEST_DIR/alternate-readme-workflow.yaml"
    cp "$TEST_DIR/alternate-readme-workflow.yaml" .apr/workflows/alternate.yaml
    capture_streams bash "$APR_SCRIPT" run 1 -w alternate --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local id reference
    id=$(jq -r .run_id .apr/rounds/alternate/round_1.meta.json)
    reference="run:alternate:$id"
    cp "$APR_RESUME_CALLS" "$TEST_DIR/alternate-calls"
    export APR_RESUME_BLOCK=1
    mv .apr/workflows/alternate.yaml "$TEST_DIR/alternate-workflow.yaml"
    capture_streams bash "$APR_SCRIPT" robot integrate "$reference" -w default --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg target "$reference" --arg id "$id" '.ok and .data.workflow=="alternate" and
        .data.round==1 and .data.result_target==$target and .data.provenance.run_id==$id' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" integrate "$reference" -w default
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *"for workflow 'alternate'"* &&
       "$CAPTURED_STDOUT" == *'alternate-readme.md file'* && "$CAPTURED_STDOUT" == *'meaningful architecture'* ]]
    cp alternate-readme.md "$TEST_DIR/reviewed-readme"
    ln alternate-readme.md alternate-readme-hardlink
    local path
    for path in ./alternate-readme.md alternate-readme-hardlink; do
        capture_streams bash "$APR_SCRIPT" integrate "$reference" -w default --output "$path"
        [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]
    done
    cmp alternate-readme.md "$TEST_DIR/reviewed-readme"
    capture_streams bash "$APR_SCRIPT" robot integrate "run:default:$id" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="config_error" and .data.prompt==null and .data.workflow=="default"' <<< "$CAPTURED_STDOUT"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/alternate-calls"
    [[ ! -e "$APR_RESUME_NETWORK" ]]
}

@test "integration target: pending runs and queued requests return busy without starting work" {
    ledger_write_start default 1 apr-default-round-1 .apr/workflows/default.yaml .apr/rounds/default/round_1.md
    local run_target="run:default:$APR_LEDGER_RUN_ID" queue_target reference
    cp "$APR_LEDGER_FILE" "$TEST_DIR/pending-integration-ledger"
    capture_streams bash "$APR_SCRIPT" robot queue add 2 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    queue_target=$(jq -er .data.result_target <<< "$CAPTURED_STDOUT")
    cp .apr/queue/default.events.jsonl "$TEST_DIR/pending-integration-queue"
    export APR_RESUME_BLOCK=1
    for reference in "$run_target" "$queue_target"; do
        capture_streams bash "$APR_SCRIPT" robot integrate "$reference" --compact
        [[ "$CAPTURED_STATUS" -eq 12 ]]
        jq -e --arg target "$reference" '.ok==false and .code=="busy" and .data.kind=="review_pending" and
            .data.result_target==$target and .data.prompt==null' <<< "$CAPTURED_STDOUT"
        capture_streams env APR_CHECK_UPDATES=1 bash "$APR_SCRIPT" integrate "$reference" --quiet
        [[ "$CAPTURED_STATUS" -eq 12 && -z "$CAPTURED_STDOUT" ]]
    done
    cmp "$APR_LEDGER_FILE" "$TEST_DIR/pending-integration-ledger"
    cmp .apr/queue/default.events.jsonl "$TEST_DIR/pending-integration-queue"
    [[ ! -e "$APR_RESUME_CALLS" && ! -e "$APR_RESUME_REVIEWS" && ! -e "$APR_RESUME_NETWORK" ]]
}

@test "integration target: failed runs and canceled requests never fall back to an earlier success" {
    resume_completed_fixture
    export APR_RESUME_BLOCK=0 APR_RESUME_EXIT=19 APR_RESUME_REVIEW_TEXT='The unsuccessful successor output.'
    capture_streams bash "$APR_SCRIPT" run 1 --force --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    local failed_target queue_target reference
    failed_target="run:default:$(jq -r .run_id .apr/rounds/default/round_1.meta.json)"
    cp "$APR_RESUME_CALLS" "$TEST_DIR/failed-integration-calls"
    export APR_RESUME_BLOCK=1
    capture_streams bash "$APR_SCRIPT" robot queue add 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    queue_target=$(jq -er .data.result_target <<< "$CAPTURED_STDOUT")
    capture_streams bash "$APR_SCRIPT" robot queue cancel "${queue_target##*:}" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    for reference in "$failed_target" "$queue_target"; do
        capture_streams bash "$APR_SCRIPT" robot integrate "$reference" --compact
        [[ "$CAPTURED_STATUS" -eq 4 ]]
        jq -e --arg target "$reference" '.ok==false and .code=="config_error" and
            .data.result_target==$target and .data.prompt==null' <<< "$CAPTURED_STDOUT"
        capture_streams bash "$APR_SCRIPT" integrate "$reference" --quiet
        [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]
    done
    capture_streams bash "$APR_SCRIPT" integrate 1 --quiet
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == *'meaningful architecture'* &&
       "$CAPTURED_STDOUT" != *'unsuccessful successor'* ]]
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/failed-integration-calls"
    [[ ! -e "$APR_RESUME_NETWORK" ]]
}

@test "integration target: altered answers and recorded prompt mismatches refuse prompt generation" {
    resume_completed_fixture
    local id reference canonical=.apr/rounds/default/round_1.meta.json private
    id=$(jq -r .run_id "$canonical"); reference="run:default:$id"
    private=".apr/runs/default/$id/terminal.meta.json"
    printf 'Unverified answer edit\n' >> .apr/rounds/default/round_1.md
    capture_streams bash "$APR_SCRIPT" robot integrate "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="config_error" and .data.prompt==null' <<< "$CAPTURED_STDOUT"
    cp "$TEST_DIR/original-answer" .apr/rounds/default/round_1.md

    # A structurally valid retained mismatch must not be confused with corrupt
    # evidence. Result collection permits inspection; integration refuses it.
    jq '(.inputs.files|map(select(.included))|length) as $count |
        .trust.composer_preview={status:"matched",reason:null,role:null,composer_sha256:("a"*64),
            composer_bytes:1,inline_file_count:$count,max_bundle_bytes:120000} |
        .trust.composer_transcript={status:"mismatch",artifact_sha256:("b"*64),observed_composer_sha256:("c"*64)}
    ' "$canonical" > "$TEST_DIR/integration-mismatch-ledger"
    ledger_validate < "$TEST_DIR/integration-mismatch-ledger"
    chmod u+w "$canonical" "$private"
    cp "$TEST_DIR/integration-mismatch-ledger" "$canonical"
    [[ "$canonical" -ef "$private" ]] || cp "$TEST_DIR/integration-mismatch-ledger" "$private"
    capture_streams bash "$APR_SCRIPT" robot result "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.status=="completed" and .data.composer_transcript.status=="mismatch"' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot integrate "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && "$CAPTURED_STDERR" == *'different prompt'* ]]
    jq -e '.ok==false and .data.kind=="review_evidence" and .data.prompt==null' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" integrate "$reference" --quiet
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" && "$CAPTURED_STDERR" == *'different prompt'* ]]
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
    [[ ! -e "$APR_RESUME_NETWORK" ]]
}

@test "integration target: the selected record must retain the digest verified by the result snapshot" {
    resume_completed_fixture
    local id reference private digest bytes
    id=$(jq -r .run_id "$TEST_DIR/original-ledger"); reference="run:default:$id"
    private=".apr/runs/default/$id/terminal.meta.json"
    capture_streams bash "$APR_SCRIPT" robot result "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq .data <<< "$CAPTURED_STDOUT" > "$TEST_DIR/integration-observed-result"
    printf 'Replacement bytes written after the result snapshot.\n' > .apr/rounds/default/round_1.md
    digest=$(document_sha256_stdin < .apr/rounds/default/round_1.md)
    bytes=$(wc -c < .apr/rounds/default/round_1.md)
    jq --arg digest "$digest" --argjson bytes "$bytes" '.output_observation={sha256:$digest,bytes:$bytes}' \
        "$private" > "$TEST_DIR/replaced-integration-ledger"
    ledger_validate < "$TEST_DIR/replaced-integration-ledger"
    chmod u+w "$private"
    cp "$TEST_DIR/replaced-integration-ledger" "$private"
    # Replay the genuine earlier result snapshot across the selection boundary.
    apr_run_status_data() { cat "$TEST_DIR/integration-observed-result"; }
    capture_streams integration_exact_selection "$reference"
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" &&
       "$CAPTURED_STDERR" == *'changed while selecting'* ]]
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
}

# Give each generation unmistakable content and retain both public files.
# Readers must use execution evidence, never the original name or file mtime.
resume_forced_reader_fixture() {
    local output_dir="${1:-.apr/rounds/default}" configuration
    if [[ "$output_dir" != .apr/rounds/default ]]; then
        configuration=$(cat .apr/workflows/default.yaml)
        printf '%s\n' "${configuration//.apr\/rounds\/default/$output_dir}" > .apr/workflows/default.yaml
    fi
    export APR_RESUME_REVIEW_TEXT='Original-generation recommendations retained as a historical review.'
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 ]] || {
        printf 'Original review failed: %s\n' "$CAPTURED_STDERR" >&2
        return 1
    }
    RESUME_READER_ORIGINAL="$output_dir/round_1.md"
    cp "$RESUME_READER_ORIGINAL" "$TEST_DIR/reader-original-answer"
    export APR_RESUME_REVIEW_TEXT='Revised-generation recommendations from the latest successful review.'
    capture_streams bash "$APR_SCRIPT" run 1 --force --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 ]] || {
        printf 'Forced review failed: %s\n' "$CAPTURED_STDERR" >&2
        return 1
    }
    RESUME_READER_OUTPUT=$(jq -r .outcome.output_path .apr/rounds/default/round_1.meta.json)
    RESUME_READER_ID=$(jq -r .run_id .apr/rounds/default/round_1.meta.json)
    [[ "$RESUME_READER_OUTPUT" != "$RESUME_READER_ORIGINAL" && -s "$RESUME_READER_OUTPUT" ]]
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/reader-success-ledger"
    cp "$APR_RESUME_CALLS" "$TEST_DIR/reader-provider-calls"
    export APR_RESUME_BLOCK=1
}

assert_latest_review_readers() {
    capture_streams bash "$APR_SCRIPT" show 1
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == *Revised-generation* && "$CAPTURED_STDOUT" != *Original-generation* ]]
    capture_streams bash "$APR_SCRIPT" robot show 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg path "$RESUME_READER_OUTPUT" '.ok and .data.path==$path and (.data.content|contains("Revised-generation")) and (.data.content|contains("Original-generation")|not)' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" integrate 1 --quiet
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == *Revised-generation* && "$CAPTURED_STDOUT" != *Original-generation* ]]
    capture_streams bash "$APR_SCRIPT" robot integrate 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and (.data.prompt|contains("Revised-generation")) and (.data.prompt|contains("Original-generation")|not)' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" history
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *Revised-generation* && "$CAPTURED_STDERR" != *Original-generation* ]]
    capture_streams bash "$APR_SCRIPT" robot history --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg path "$RESUME_READER_OUTPUT" '.ok and .data.count==1 and .data.rounds[0].file==$path' <<< "$CAPTURED_STDOUT"
    cmp "$RESUME_READER_ORIGINAL" "$TEST_DIR/reader-original-answer"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/reader-provider-calls"
    [[ ! -e "$APR_RESUME_NETWORK" ]]
}

@test "review readers: output directory changes preserve verified generations and comparisons" {
    resume_forced_reader_fixture "old reviews"
    local config
    config=$(cat .apr/workflows/default.yaml)
    printf '%s\n' "${config//old reviews/new reviews}" > .apr/workflows/default.yaml
    # The new directory does not exist until a review is actually published there.
    assert_latest_review_readers
    export APR_RESUME_BLOCK=0 APR_RESUME_REVIEW_TEXT='Second round from the new output directory.'
    capture_streams bash "$APR_SCRIPT" run 2 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    export APR_RESUME_BLOCK=1
    cp "$APR_RESUME_CALLS" "$TEST_DIR/calls-after-move"
    cp "new reviews/round_2.md" "new reviews/round_1.md"
    capture_streams bash "$APR_SCRIPT" robot history --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg old "$RESUME_READER_OUTPUT" '.data.rounds|map(.file)==[$old,"new reviews/round_2.md"]' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot diff 2 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.diff | contains("Revised-generation") and contains("Second round")' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.rounds[] | select(.round==2) | .changes_from_previous.total_changes>0' <<< "$CAPTURED_STDOUT"
    printf 'Edited historical answer\n' >> "$RESUME_READER_OUTPUT"
    capture_streams bash "$APR_SCRIPT" robot show 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .data.kind=="review_evidence"' <<< "$CAPTURED_STDOUT"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/calls-after-move"
}

@test "result: a run reference returns its exact verified answer after a forced successor" {
    resume_forced_reader_fixture
    local old latest
    old=$(jq -r '.run_id' ".apr/runs/default/$RESUME_READER_ID/prior.meta.json")
    latest="run:default:$RESUME_READER_ID"
    capture_streams bash "$APR_SCRIPT" robot result "run:default:$old" --wait --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$old" --rawfile expected "$TEST_DIR/reader-original-answer" \
        '.ok and .data.run_id==$id and .data.current==false and .data.output_verified and
         .data.answer.content==$expected and .data.answer.bytes==($expected|utf8bytelength)' <<< "$CAPTURED_STDOUT"
    bash "$APR_SCRIPT" result "$latest" > "$TEST_DIR/result.md"
    cmp "$TEST_DIR/result.md" "$RESUME_READER_OUTPUT"
    printf 'Unverified modification\n' >> "$RESUME_READER_ORIGINAL"
    capture_streams bash "$APR_SCRIPT" robot result "run:default:$old" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="config_error" and .data.answer==null' <<< "$CAPTURED_STDOUT"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/reader-provider-calls"
}

@test "result: wait returns the detached review on its original reference" {
    sed '/^output=/i\
if [[ " $* " == *" --write-output "* ]]; then while [[ ! -e "$APR_RESUME_RELEASE" ]]; do sleep 0.2; done; fi
' "$TEST_DIR/provider-bin/oracle" > "$TEST_DIR/paused-oracle"
    cp "$TEST_DIR/paused-oracle" "$TEST_DIR/provider-bin/oracle"
    export APR_RESUME_RELEASE="$TEST_DIR/release"
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local reference
    reference=$(jq -er '.data|select(.status=="running")|.attach_target' <<< "$CAPTURED_STDOUT")
    (sleep 1; touch "$APR_RESUME_RELEASE") &
    local release_pid=$!
    capture_streams bash "$APR_SCRIPT" robot result "$reference" --timeout 20 --compact
    wait "$release_pid"
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg target "$reference" --rawfile original .apr/rounds/default/round_1.md \
        '.data.attach_target==$target and .data.answer.content==$original' <<< "$CAPTURED_STDOUT"
    [[ $(wc -l < "$APR_RESUME_REVIEWS") -eq 1 ]]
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

@test "review readers: a successful force supplies show history integration diff and analytics" {
    resume_forced_reader_fixture
    assert_latest_review_readers

    # An older unledgered next round remains readable, but comparisons must
    # use the selected generation of round 1 rather than its preserved name.
    local line
    for ((line=0;line<100;line++)); do
        printf 'A subsequent round with independent feedback.\n'
    done > .apr/rounds/default/round_2.md
    capture_streams bash "$APR_SCRIPT" diff 1 2
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == *Revised-generation* && "$CAPTURED_STDOUT" != *Original-generation* ]]
    capture_streams bash "$APR_SCRIPT" robot diff 1 2 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and (.data.diff|contains("Revised-generation")) and (.data.diff|contains("Original-generation")|not)' <<< "$CAPTURED_STDOUT"

    capture_streams bash "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$RESUME_READER_ID" --arg path "$RESUME_READER_OUTPUT" '.ok and any(.data.rounds[]; .round==1 and .run_id==$id and .output.path==$path)' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" backfill --force
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$RESUME_READER_ID" --arg path "$RESUME_READER_OUTPUT" '.ok and any(.data.rounds[]; .round==1 and .run_id==$id and .output.path==$path)' <<< "$CAPTURED_STDOUT"
    cmp "$RESUME_READER_ORIGINAL" "$TEST_DIR/reader-original-answer"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/reader-provider-calls"

    # The successor initially differs on all 100 lines. Rerunning its
    # predecessor with exactly those lines must refresh the cached delta,
    # without requiring another backfill or another round-2 execution.
    jq -e '.data.rounds[] | select(.round==2) | .changes_from_previous |
        .lines_added==100 and .lines_deleted==100 and .total_changes==200 and .similarity_score==0' <<< "$CAPTURED_STDOUT"
    export APR_RESUME_BLOCK=0
    export APR_RESUME_REVIEW_TEXT='A subsequent round with independent feedback.'
    capture_streams bash "$APR_SCRIPT" run 1 --force --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_RESUME_REVIEWS") -eq 3 ]]
    cp "$APR_RESUME_CALLS" "$TEST_DIR/reader-provider-calls"
    export APR_RESUME_BLOCK=1
    capture_streams bash "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and any(.data.rounds[]; .round==2 and .changes_from_previous.identical and
        .changes_from_previous.total_changes==0 and .changes_from_previous.similarity_score==1)' <<< "$CAPTURED_STDOUT"
    cmp "$RESUME_READER_ORIGINAL" "$TEST_DIR/reader-original-answer"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/reader-provider-calls"
}

@test "review readers: failed and unfinished reruns keep the most recent successful generation" {
    resume_forced_reader_fixture
    export APR_RESUME_BLOCK=0 APR_RESUME_EXIT=19
    export APR_RESUME_REVIEW_TEXT='Failed-generation content must never displace a successful published answer.'
    capture_streams bash "$APR_SCRIPT" run 1 --force --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    jq -e '.state=="failed" and .outcome.oracle_exit_code==19' .apr/rounds/default/round_1.meta.json
    local failed_run_id
    failed_run_id=$(jq -r .run_id .apr/rounds/default/round_1.meta.json)
    cp "$APR_RESUME_CALLS" "$TEST_DIR/reader-provider-calls"
    export APR_RESUME_BLOCK=1
    assert_latest_review_readers

    # A newer active attempt has no successful answer to select. Reading
    # history must remain offline and leave its ownership/evidence intact.
    ledger_write_start default 1 apr-default-round-1 .apr/workflows/default.yaml .apr/rounds/default/round_1.md
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/reader-started-ledger"
    assert_latest_review_readers
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/reader-started-ledger"
    [[ $(wc -l < "$APR_RESUME_REVIEWS") -eq 3 ]]

    # Losing a predecessor link is not proof that the original filename is a
    # pre-ledger archive. The failed attempt also saved that original, so a
    # matching prior.output.md must not silently select the stale generation.
    mv -n ".apr/runs/default/$failed_run_id/prior.meta.json" "$TEST_DIR/reader-retained-predecessor"
    capture_streams bash "$APR_SCRIPT" show 1
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]
    capture_streams bash "$APR_SCRIPT" robot history --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.count==0 and .data.rounds==[]' <<< "$CAPTURED_STDOUT"
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/reader-started-ledger"
    cmp "$RESUME_READER_ORIGINAL" "$TEST_DIR/reader-original-answer"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/reader-provider-calls"
}

@test "review readers: forced results in a custom output directory remain discoverable" {
    resume_forced_reader_fixture 'published reviews'
    printf 'Shadow-generation content in the unused default directory.\n' > .apr/rounds/default/round_1.md
    assert_latest_review_readers
    [[ "$RESUME_READER_OUTPUT" == 'published reviews/'* ]]
    capture_streams bash "$APR_SCRIPT" backfill --force
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$RESUME_READER_ID" --arg path "$RESUME_READER_OUTPUT" '.ok and .data.round_count==1 and .data.rounds[0].run_id==$id and .data.rounds[0].output.path==$path' <<< "$CAPTURED_STDOUT"
    [[ "$(cat .apr/rounds/default/round_1.md)" == 'Shadow-generation content in the unused default directory.' ]]
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/reader-provider-calls"
}

@test "review readers: altered latest successful bytes fail instead of silently using an older answer" {
    resume_forced_reader_fixture
    cp .apr/analytics/default/metrics.json "$TEST_DIR/reader-prior-metrics"
    printf '\nChanged after the successful review was recorded.\n' >> "$RESUME_READER_OUTPUT"
    local command
    for command in show integrate; do
        capture_streams bash "$APR_SCRIPT" "$command" 1
        [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]
        capture_streams bash "$APR_SCRIPT" robot "$command" 1 --compact
        [[ "$CAPTURED_STATUS" -eq 4 ]]
        jq -e '.ok==false and (.code=="config_error" or .code=="validation_failed")' <<< "$CAPTURED_STDOUT"
        [[ "$CAPTURED_STDOUT" != *Original-generation* && "$CAPTURED_STDOUT" != *Revised-generation* ]]
    done
    capture_streams bash "$APR_SCRIPT" robot history --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" backfill --force
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    cmp .apr/analytics/default/metrics.json "$TEST_DIR/reader-prior-metrics"
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/reader-success-ledger"
    cmp "$RESUME_READER_ORIGINAL" "$TEST_DIR/reader-original-answer"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/reader-provider-calls"
}

@test "review readers: a failed first attempt is never presented as a successful review" {
    export APR_RESUME_EXIT=19
    export APR_RESUME_REVIEW_TEXT='Failed-generation output looks complete but the provider exited unsuccessfully.'
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -ne 0 && -s .apr/rounds/default/round_1.md ]]
    jq -e '.state=="failed" and .outcome.oracle_exit_code==19' .apr/rounds/default/round_1.meta.json
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/reader-failed-ledger"
    cp "$APR_RESUME_CALLS" "$TEST_DIR/reader-provider-calls"
    export APR_RESUME_BLOCK=1

    local command
    for command in show integrate; do
        capture_streams bash "$APR_SCRIPT" "$command" 1
        [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]
        capture_streams bash "$APR_SCRIPT" robot "$command" 1 --compact
        [[ "$CAPTURED_STATUS" -eq 4 ]]
        jq -e '.ok==false' <<< "$CAPTURED_STDOUT"
        [[ "$CAPTURED_STDOUT" != *Failed-generation* ]]
    done
    capture_streams bash "$APR_SCRIPT" history
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" != *Failed-generation* ]]
    capture_streams bash "$APR_SCRIPT" robot history --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.count==0 and .data.rounds==[]' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" backfill --force
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    if [[ -f .apr/analytics/default/metrics.json ]]; then
        jq -e '.rounds==[]' .apr/analytics/default/metrics.json
    fi
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/reader-failed-ledger"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/reader-provider-calls"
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

resume_missing_terminal_fixture() {
    resume_completed_fixture
    RESUME_RUN_ID=$(jq -r .run_id "$TEST_DIR/original-ledger")
    RESUME_PRIVATE=".apr/runs/default/$RESUME_RUN_ID/terminal.meta.json"
    # Model death between canonical publication and the private hardlink,
    # keeping the original terminal bytes as independent test evidence.
    mv -n "$RESUME_PRIVATE" "$TEST_DIR/unpublished-terminal"
}

@test "resume: interrupted terminal publication repairs the private record offline" {
    resume_missing_terminal_fixture
    export APR_CHECK_UPDATES=1
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$RESUME_RUN_ID" '.ok and .data.reused and .data.run_id==$id' <<< "$CAPTURED_STDOUT"
    cmp "$RESUME_PRIVATE" "$TEST_DIR/unpublished-terminal"
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/original-ledger"
    cmp .apr/rounds/default/round_1.md "$TEST_DIR/original-answer"
    local snapshots_before=(.apr/runs/default/"$RESUME_RUN_ID"/terminal-reconcile.*)
    capture_streams bash "$APR_SCRIPT" run 1 --resume
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local snapshots_after=(.apr/runs/default/"$RESUME_RUN_ID"/terminal-reconcile.*)
    [[ "${#snapshots_after[@]}" -eq "${#snapshots_before[@]}" ]]
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
    [[ ! -e "$APR_RESUME_NETWORK" && $(wc -l < "$APR_RESUME_REVIEWS") -eq 1 ]]
}

@test "queue: interrupted terminal publication reconciles the original request without another review" {
    queue_append_event default enqueue interrupted '{"round":1,"include_impl":false}'
    queue_append_event default start interrupted "$(jq -nc --arg stamp "$(iso_timestamp)" '{runner_id:"interrupted-controller",started_at:$stamp}')"
    export APR_QUEUE_ENTRY_ID=interrupted
    resume_missing_terminal_fixture
    unset APR_QUEUE_ENTRY_ID
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$RESUME_RUN_ID" '.ok and .data.counts.done==1 and .data.entries[0].run_id==$id' <<< "$CAPTURED_STDOUT"
    cmp "$RESUME_PRIVATE" "$TEST_DIR/unpublished-terminal"
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/original-ledger"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
    [[ $(wc -l < "$APR_RESUME_REVIEWS") -eq 1 ]]
}

@test "resume: terminal repair refuses an occupied round lock" {
    resume_missing_terminal_fixture
    acquire_lock default 1
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 12 && ! -e "$RESUME_PRIVATE" ]]
    release_lock
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/original-ledger"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
}

@test "resume: terminal repair refuses a live recorded owner" {
    resume_missing_terminal_fixture
    jq --argjson pid "${BASHPID:-$$}" '.owner_pid=$pid' "$TEST_DIR/original-ledger" > "$TEST_DIR/live-owner"
    cp "$TEST_DIR/live-owner" .apr/rounds/default/round_1.meta.json
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$RESUME_PRIVATE" ]]
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/live-owner"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
}

@test "resume: terminal repair refuses altered answer bytes and retains the canonical record" {
    resume_missing_terminal_fixture
    # Same length and still complete; only digest verification distinguishes it.
    { printf '!'; tail -c +2 .apr/rounds/default/round_1.md; } > "$TEST_DIR/tampered-answer"
    cp "$TEST_DIR/tampered-answer" .apr/rounds/default/round_1.md
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$RESUME_PRIVATE" ]]
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/original-ledger"
    cmp .apr/rounds/default/round_1.md "$TEST_DIR/tampered-answer"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
}

@test "resume: terminal repair refuses a different recorded answer location even with matching bytes" {
    resume_missing_terminal_fixture
    cp .apr/rounds/default/round_1.md "$TEST_DIR/unrelated-answer.md"
    jq --arg path "$TEST_DIR/unrelated-answer.md" '.outcome.output_path=$path' "$TEST_DIR/original-ledger" > "$TEST_DIR/other-output"
    cp "$TEST_DIR/other-output" .apr/rounds/default/round_1.meta.json
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$RESUME_PRIVATE" ]]
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/other-output"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
}

@test "resume: terminal repair refuses altered retained inputs" {
    resume_missing_terminal_fixture
    local prompt=".apr/runs/default/$RESUME_RUN_ID/inputs/prompt.txt"
    chmod u+w "$prompt"
    printf '\nChanged after execution.\n' >> "$prompt"
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$RESUME_PRIVATE" ]]
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/original-ledger"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
}

@test "resume: terminal repair never replaces a conflicting or redirected private record" {
    resume_missing_terminal_fixture
    printf '{"unrelated":true}\n' > "$RESUME_PRIVATE"
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    [[ $(cat "$RESUME_PRIVATE") == '{"unrelated":true}' ]]
    mv -n "$RESUME_PRIVATE" "$TEST_DIR/conflicting-terminal"
    ln -s "$TEST_DIR/unpublished-terminal" "$RESUME_PRIVATE"
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 4 && -L "$RESUME_PRIVATE" ]]
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/original-ledger"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
}

@test "queue: interrupted failed terminal publication retains its failure without relaunching" {
    queue_append_event default enqueue interrupted '{"round":1,"include_impl":false}'
    queue_append_event default start interrupted "$(jq -nc --arg stamp "$(iso_timestamp)" '{runner_id:"interrupted-controller",started_at:$stamp}')"
    export APR_QUEUE_ENTRY_ID=interrupted APR_RESUME_EXIT=19
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    local record=.apr/rounds/default/round_1.meta.json id private expected
    jq -e '.state=="failed" and .inputs.status=="complete" and .outcome.oracle_exit_code==19' "$record"
    id=$(jq -r .run_id "$record")
    expected=$(jq -r .outcome.exit_code "$record")
    private=".apr/runs/default/$id/terminal.meta.json"
    cp "$record" "$TEST_DIR/failed-canonical"
    cp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
    mv -n "$private" "$TEST_DIR/unpublished-terminal"
    export APR_RESUME_BLOCK=1
    unset APR_QUEUE_ENTRY_ID
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq "$expected" ]]
    jq -e '.ok==false and .data.counts.failed==1 and .data.counts.running==0' <<< "$CAPTURED_STDOUT"
    cmp "$private" "$TEST_DIR/unpublished-terminal"
    cmp "$record" "$TEST_DIR/failed-canonical"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
    [[ $(wc -l < "$APR_RESUME_REVIEWS") -eq 1 ]]
}

@test "queue: a conflicting private terminal fails promptly instead of spinning" {
    local timeout_cmd=timeout
    if ! command -v timeout >/dev/null 2>&1; then
        command -v gtimeout >/dev/null 2>&1 || skip "Requires timeout or gtimeout"
        timeout_cmd=gtimeout
    fi
    queue_append_event default enqueue interrupted '{"round":1,"include_impl":false}'
    queue_append_event default start interrupted "$(jq -nc --arg stamp "$(iso_timestamp)" '{runner_id:"interrupted-controller",started_at:$stamp}')"
    export APR_QUEUE_ENTRY_ID=interrupted
    resume_missing_terminal_fixture
    unset APR_QUEUE_ENTRY_ID
    jq '.queue_entry_id="another-request"' "$TEST_DIR/unpublished-terminal" > "$RESUME_PRIVATE"
    cp "$RESUME_PRIVATE" "$TEST_DIR/conflicting-terminal"
    cp .apr/queue/default.events.jsonl "$TEST_DIR/original-queue"
    capture_streams "$timeout_cmd" 10 bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="config_error"' <<< "$CAPTURED_STDOUT"
    cmp "$RESUME_PRIVATE" "$TEST_DIR/conflicting-terminal"
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/original-ledger"
    cmp .apr/queue/default.events.jsonl "$TEST_DIR/original-queue"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
}

@test "run status: exact completed result is polled offline in human and robot interfaces" {
    resume_completed_fixture
    export APR_CHECK_UPDATES=1
    local id reference
    id=$(jq -r .run_id "$TEST_DIR/original-ledger"); reference="run:default:$id"
    capture_streams bash "$APR_SCRIPT" robot run-status "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$id" '.ok and .data.run_id==$id and .data.status=="completed" and .data.terminal and .data.output_verified and .data.current and .data.remote_liveness=="unknown" and .data.execution.attempts_count==1' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" run-status "$reference" --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.status=="completed" and .outcome.ok and .output_verified' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" run-status "$reference"
    [[ "$CAPTURED_STATUS" -eq 0 && -z "$CAPTURED_STDOUT" && "$CAPTURED_STDERR" == *completed* ]]
    cmp "$TEST_DIR/original-ledger" .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/original-answer" .apr/rounds/default/round_1.md
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
    [[ ! -e "$APR_RESUME_NETWORK" && $(wc -l < "$APR_RESUME_REVIEWS") -eq 1 ]]
}

@test "run status: started owner observations never claim remote liveness or completion" {
    ledger_write_start default 1 apr-default-round-1 .apr/workflows/default.yaml .apr/rounds/default/round_1.md
    local reference="run:default:$APR_LEDGER_RUN_ID" candidate="$TEST_DIR/owner-observation.json"
    export APR_CHECK_UPDATES=1 APR_RESUME_BLOCK=1
    capture_streams bash "$APR_SCRIPT" robot run-status "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.status=="running" and (.data.terminal|not) and .data.owner_pid_signalable and .data.output_verified==null and .data.remote_liveness=="unknown"' <<< "$CAPTURED_STDOUT"
    jq '.owner_pid=2147483647' "$APR_LEDGER_RECORD" > "$candidate"
    ledger_publish "$candidate"
    capture_streams bash "$APR_SCRIPT" robot run-status "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.status=="unresolved" and (.data.terminal|not) and (.data.owner_pid_signalable|not)' <<< "$CAPTURED_STDOUT"
    cmp "$candidate" "$APR_LEDGER_FILE"
    [[ ! -e "$APR_RESUME_CALLS" && ! -e "$APR_RESUME_NETWORK" ]]
}

@test "run status: incomplete private terminal publication is observed without repairing or claiming success" {
    resume_missing_terminal_fixture
    capture_streams bash "$APR_SCRIPT" robot run-status "run:default:$RESUME_RUN_ID" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.state=="finished" and .data.status=="publication_pending" and (.data.terminal|not) and .data.output_verified==null' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$RESUME_PRIVATE" ]]
    cmp "$TEST_DIR/original-ledger" .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/original-calls" "$APR_RESUME_CALLS"
}

@test "run status: historical generations remain queryable after a forced rerun" {
    resume_completed_fixture
    local original newer
    original=$(jq -r .run_id "$TEST_DIR/original-ledger")
    export APR_RESUME_BLOCK=0
    capture_streams bash "$APR_SCRIPT" run 1 --force --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    newer=$(jq -r .run_id .apr/rounds/default/round_1.meta.json)
    [[ "$newer" != "$original" ]]
    export APR_RESUME_BLOCK=1
    capture_streams bash "$APR_SCRIPT" robot run-status "run:default:$original" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$original" '.ok and .data.run_id==$id and (.data.current|not) and .data.status=="completed" and .data.output_verified' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot run-status "run:default:$newer" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$newer" '.ok and .data.run_id==$id and .data.current and .data.status=="completed" and .data.output_verified' <<< "$CAPTURED_STDOUT"
    [[ $(wc -l < "$APR_RESUME_REVIEWS") -eq 2 ]]
}

@test "run status: changed answer is never returned as verified completion" {
    resume_completed_fixture
    local id
    id=$(jq -r .run_id "$TEST_DIR/original-ledger")
    printf '\nUnexpected edited answer bytes.\n' >> .apr/rounds/default/round_1.md
    capture_streams bash "$APR_SCRIPT" robot run-status "run:default:$id" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="config_error" and .data.terminal and .data.status=="output_unverified" and .data.output_verified==false' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/original-calls" "$APR_RESUME_CALLS"
    cmp "$TEST_DIR/original-ledger" .apr/rounds/default/round_1.meta.json
}

@test "run status: conflicting, malformed, redirected and missing records fail closed" {
    resume_missing_terminal_fixture
    jq '.execution.attempts_count+=1' "$TEST_DIR/unpublished-terminal" > "$RESUME_PRIVATE"
    capture_streams bash "$APR_SCRIPT" robot run-status "run:default:$RESUME_RUN_ID" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="config_error" and .data.kind=="run_status_unavailable"' <<< "$CAPTURED_STDOUT"
    mv -n "$RESUME_PRIVATE" "$TEST_DIR/conflicting-status-terminal"
    ln -s "$TEST_DIR/unpublished-terminal" "$RESUME_PRIVATE"
    capture_streams bash "$APR_SCRIPT" robot run-status "run:default:$RESUME_RUN_ID" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && -L "$RESUME_PRIVATE" ]]
    capture_streams bash "$APR_SCRIPT" robot run-status 'run:default:round_99.Missing' --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    capture_streams bash "$APR_SCRIPT" robot run-status 'run:../default:round_1.Bad' --compact
    [[ "$CAPTURED_STATUS" -eq 2 ]]
    jq -e '.code=="usage_error"' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/original-calls" "$APR_RESUME_CALLS"
}

@test "run status: failed review is an observed result rather than a failed status query" {
    export APR_RESUME_EXIT=19
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    local id
    id=$(jq -r .run_id .apr/rounds/default/round_1.meta.json)
    cp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
    export APR_RESUME_BLOCK=1
    capture_streams bash "$APR_SCRIPT" robot run-status "run:default:$id" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.status=="failed" and .data.terminal and (.data.outcome.ok|not) and .data.outcome.oracle_exit_code==19 and .data.output_verified==null' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/original-calls" "$APR_RESUME_CALLS"
}

@test "review readers: robot configuration failures return typed errors without provider discovery" {
    mkdir -p .apr/rounds/default
    printf 'Archived review for round one.\n' > .apr/rounds/default/round_1.md
    printf 'Archived review for round two.\n' > .apr/rounds/default/round_2.md
    export APR_RESUME_BLOCK=1
    export APR_READER_REAL_AWK="$(command -v awk)"
    export APR_READER_FAILURE_LOG="$TEST_DIR/reader-scalar-failures"
    # Exercise the real configuration function in each public subprocess.
    # Other scalar reads still work, including integration's spec/model fields.
    cat > "$TEST_DIR/provider-bin/awk" <<'EOF'
#!/usr/bin/env bash
for argument in "$@"; do
    if [[ "$argument" == key=output_dir ]]; then
        printf 'fixture output_dir scalar reader failed\n' >&2
        printf 'output_dir\n' >> "$APR_READER_FAILURE_LOG"
        exit 9
    fi
done
exec "$APR_READER_REAL_AWK" "$@"
EOF
    chmod +x "$TEST_DIR/provider-bin/awk"

    local command
    for command in history show diff integrate; do
        case "$command" in
            history) capture_streams bash "$APR_SCRIPT" robot history --compact ;;
            diff) capture_streams bash "$APR_SCRIPT" robot diff 1 2 --compact ;;
            *) capture_streams bash "$APR_SCRIPT" robot "$command" 1 --compact ;;
        esac
        [[ "$CAPTURED_STATUS" -eq 4 && "$CAPTURED_STDERR" == *'fixture output_dir scalar reader failed'* ]]
        jq -se 'length==1 and (.[0] | .ok==false and .code=="config_error" and
            .data.kind=="workflow_config" and .data.workflow=="default" and
            (.hint | type=="string" and length>0))' <<< "$CAPTURED_STDOUT"
    done
    [[ $(wc -l < "$APR_READER_FAILURE_LOG") -eq 4 ]]
    [[ ! -e "$APR_RESUME_CALLS" && ! -e "$APR_RESUME_REVIEWS" && ! -e "$APR_RESUME_NETWORK" ]]
}

# Keep ordinary filesystem tools and provider-call sentinels available while
# genuinely removing jq from the public subprocess's command search path.
resume_stats_without_jq_path() {
    local binary target
    RESUME_STATS_BIN="$TEST_DIR/stats-without-jq"
    mkdir -p "$RESUME_STATS_BIN"
    for binary in awk basename bash cat cut date dirname du sed sort stat tr wc; do
        target=$(command -v "$binary")
        ln -s "$target" "$RESUME_STATS_BIN/$binary"
    done
    ln -s "$TEST_DIR/provider-bin/oracle" "$RESUME_STATS_BIN/oracle"
    ln -s "$TEST_DIR/provider-bin/curl" "$RESUME_STATS_BIN/curl"
    env PATH="$RESUME_STATS_BIN" "$RESUME_STATS_BIN/bash" -c '! command -v jq'
}

@test "review stats: corrupt analytics after a force cannot fall back to the original answer" {
    resume_forced_reader_fixture
    local metrics_path
    metrics_path=$(metrics_file_path default)
    printf '{"schema_version":"1.0.0","rounds":[\n' > "$metrics_path"
    cp "$metrics_path" "$TEST_DIR/corrupt-stats"

    capture_streams bash "$APR_SCRIPT" stats
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]
    [[ "$CAPTURED_STDERR" == *'APR_ERROR_CODE=config_error'* ]]
    [[ "$CAPTURED_STDERR" != *'Rounds completed:'* && "$CAPTURED_STDERR" != *'convergence signal'* ]]
    capture_streams bash "$APR_SCRIPT" stats --json
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]

    cmp "$metrics_path" "$TEST_DIR/corrupt-stats"
    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/reader-success-ledger"
    cmp "$RESUME_READER_ORIGINAL" "$TEST_DIR/reader-original-answer"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/reader-provider-calls"
    [[ ! -e "$APR_RESUME_NETWORK" ]]
}

@test "review stats: modern history requires jq in human JSON and robot interfaces" {
    ledger_write_start default 1 apr-default-round-1 .apr/workflows/default.yaml .apr/rounds/default/round_1.md
    printf 'An unfinished attempt is not a completed review.\n' > .apr/rounds/default/round_1.md
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/stats-started-ledger"
    export APR_RESUME_BLOCK=1
    resume_stats_without_jq_path

    capture_streams env PATH="$RESUME_STATS_BIN" "$RESUME_STATS_BIN/bash" "$APR_SCRIPT" stats
    [[ "$CAPTURED_STATUS" -eq 3 && -z "$CAPTURED_STDOUT" ]]
    [[ "$CAPTURED_STDERR" == *'APR_ERROR_CODE=dependency_missing'* && "$CAPTURED_STDERR" != *'Rounds completed:'* ]]
    capture_streams env PATH="$RESUME_STATS_BIN" "$RESUME_STATS_BIN/bash" "$APR_SCRIPT" stats --json
    [[ "$CAPTURED_STATUS" -eq 3 && -z "$CAPTURED_STDOUT" ]]
    [[ "$CAPTURED_STDERR" == *'APR_ERROR_CODE=dependency_missing'* ]]
    capture_streams env PATH="$RESUME_STATS_BIN" "$RESUME_STATS_BIN/bash" "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 3 ]]
    jq -e '.ok==false and .code=="dependency_missing"' <<< "$CAPTURED_STDOUT"

    cmp .apr/rounds/default/round_1.meta.json "$TEST_DIR/stats-started-ledger"
    [[ ! -e .apr/analytics/default/metrics.json ]]
    [[ ! -e "$APR_RESUME_CALLS" && ! -e "$APR_RESUME_REVIEWS" && ! -e "$APR_RESUME_NETWORK" ]]
}

@test "review stats: legacy archives retain basic statistics with and without jq" {
    mkdir -p .apr/rounds/default
    printf 'Legacy round one.\n' > .apr/rounds/default/round_1.md
    printf 'Legacy round two.\n' > .apr/rounds/default/round_2.md
    export APR_RESUME_BLOCK=1
    resume_stats_without_jq_path

    capture_streams bash "$APR_SCRIPT" stats
    [[ "$CAPTURED_STATUS" -eq 0 && -z "$CAPTURED_STDOUT" ]]
    [[ "$CAPTURED_STDERR" == *'Rounds completed:    2'* && "$CAPTURED_STDERR" == *'Average output size: 18B'* ]]
    capture_streams env PATH="$RESUME_STATS_BIN" "$RESUME_STATS_BIN/bash" "$APR_SCRIPT" stats
    [[ "$CAPTURED_STATUS" -eq 0 && -z "$CAPTURED_STDOUT" ]]
    [[ "$CAPTURED_STDERR" == *'Rounds completed:    2'* && "$CAPTURED_STDERR" == *'Average output size: 18B'* ]]

    [[ ! -e .apr/analytics/default/metrics.json && ! -e .apr/rounds/default/round_1.meta.json ]]
    [[ ! -e "$APR_RESUME_CALLS" && ! -e "$APR_RESUME_REVIEWS" && ! -e "$APR_RESUME_NETWORK" ]]
}


# Three actual published reviews establish a complete, converged baseline.
# Deliberately restoring their cache models interrupted analytics publication.
report_reconciliation_fixture() {
    local round
    export APR_RESUME_BLOCK=0
    for round in 1 2 3; do
        capture_streams bash "$APR_SCRIPT" run "$round" --wait --no-preflight --no-retry
        [[ "$CAPTURED_STATUS" -eq 0 ]]
    done
    REPORT_RECONCILIATION_CACHE=.apr/analytics/default/metrics.json
    cp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-original-metrics"
    jq -e '.convergence.detected and (.rounds|length)==3' "$REPORT_RECONCILIATION_CACHE"
    cp "$APR_RESUME_CALLS" "$TEST_DIR/report-calls"
    export APR_RESUME_BLOCK=1
}

report_reconciliation_force() {
    local round="$1"
    export APR_RESUME_BLOCK=0 APR_RESUME_REVIEW_TEXT="$2"
    capture_streams bash "$APR_SCRIPT" run "$round" --force --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    REPORT_RECONCILIATION_ID=$(jq -r .run_id ".apr/rounds/default/round_${round}.meta.json")
    REPORT_RECONCILIATION_OUTPUT=$(jq -r .outcome.output_path ".apr/rounds/default/round_${round}.meta.json")
    cp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-published-metrics"
    cp "$APR_RESUME_CALLS" "$TEST_DIR/report-calls"
    export APR_RESUME_BLOCK=1
}

@test "report reconciliation: a completed force repairs stale generation and successor without cache writes" {
    report_reconciliation_fixture
    report_reconciliation_force 2 'Reconsider the entire transaction architecture and replace the obsolete consistency assumptions.'
    local timestamp
    timestamp=$(jq -r .finished_at .apr/rounds/default/round_2.meta.json)
    cp "$TEST_DIR/report-original-metrics" "$REPORT_RECONCILIATION_CACHE"
    capture_streams bash "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$REPORT_RECONCILIATION_ID" --arg path "$REPORT_RECONCILIATION_OUTPUT" --arg timestamp "$timestamp" '
        .data as $d | $d.round_count==3 and $d.review_evidence.refreshed_rounds==[2] and
        $d.review_evidence.barriers==[] and ($d.convergence.detected|not) and
        $d.rounds[1].run_id==$id and $d.rounds[1].output.path==$path and $d.rounds[1].timestamp==$timestamp and
        $d.rounds[1].changes_from_previous.total_changes>0 and $d.rounds[2].changes_from_previous.total_changes>0
    ' <<< "$CAPTURED_STDOUT"
    jq -e --slurpfile old "$TEST_DIR/report-original-metrics" '
        [.data.rounds[0],.data.rounds[2]] | map({round,run_id,timestamp,documents,output}) ==
        ([$old[0].rounds[0],$old[0].rounds[2]] | map({round,run_id,timestamp,documents,output}))
    ' <<< "$CAPTURED_STDOUT"
    cmp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-original-metrics"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/report-calls"
    [[ ! -e "$APR_RESUME_NETWORK" ]]
}

@test "report reconciliation: a new predecessor row cannot preserve an old successor comparison" {
    report_reconciliation_fixture
    report_reconciliation_force 1 'This much longer replacement review identifies fundamental transaction durability problems that demand a different architecture.'
    jq --slurpfile old "$TEST_DIR/report-original-metrics" \
        '.rounds[1].changes_from_previous=$old[0].rounds[1].changes_from_previous' \
        "$TEST_DIR/report-published-metrics" > "$REPORT_RECONCILIATION_CACHE"
    cp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-partial-metrics"
    local report
    report=$(calculate_convergence_from_metrics "$(cat "$REPORT_RECONCILIATION_CACHE")")
    jq -e '.detected' <<< "$report"
    report=$(metrics_read_with_execution default)
    jq -e '.review_evidence.refreshed_rounds==[] and .review_evidence.barriers==[] and
        (.convergence.detected|not) and .rounds[1].changes_from_previous.total_changes>0' <<< "$report"
    cmp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-partial-metrics"

    # Without comparison generation metadata, a pruned rerun's old delta
    # cannot be distinguished from a fully published one. Keep its rows and
    # make the unavailable comparison explicit, even for a current cache.
    cp "$TEST_DIR/report-published-metrics" "$REPORT_RECONCILIATION_CACHE"
    mkdir "$TEST_DIR/pruned-rerun-outputs"
    local output
    for output in .apr/rounds/default/round_*.md; do mv "$output" "$TEST_DIR/pruned-rerun-outputs/"; done
    report=$(metrics_read_with_execution default)
    jq -e --slurpfile cached "$TEST_DIR/report-published-metrics" '
        (.rounds | map({round,run_id,timestamp,documents,output})) ==
        ($cached[0].rounds | map({round,run_id,timestamp,documents,output})) and
        any(.review_evidence.barriers[]; .reason=="comparison_unavailable") and
        (.convergence.detected|not)' <<< "$report"
    cmp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-published-metrics"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/report-calls"
}

@test "report reconciliation: failed and started successors retain the latest successful generation" {
    report_reconciliation_fixture
    report_reconciliation_force 1 'The selected successful replacement supplies different interface and recovery recommendations.'
    local successful="$REPORT_RECONCILIATION_ID" selected_output="$REPORT_RECONCILIATION_OUTPUT" report
    export APR_RESUME_BLOCK=0 APR_RESUME_EXIT=19
    capture_streams bash "$APR_SCRIPT" run 1 --force --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    jq -e '.state=="failed"' .apr/rounds/default/round_1.meta.json
    export APR_RESUME_BLOCK=1
    cp "$APR_RESUME_CALLS" "$TEST_DIR/report-calls"
    cp "$TEST_DIR/report-original-metrics" "$REPORT_RECONCILIATION_CACHE"
    report=$(metrics_read_with_execution default)
    jq -e --arg id "$successful" --arg path "$selected_output" '.rounds[0].run_id==$id and
        .rounds[0].output.path==$path and .review_evidence.barriers==[]' <<< "$report"
    ledger_write_start default 1 apr-default-round-1 .apr/workflows/default.yaml .apr/rounds/default/round_1.md
    cp "$APR_LEDGER_FILE" "$TEST_DIR/report-started-ledger"
    report=$(metrics_read_with_execution default)
    jq -e --arg id "$successful" '.rounds[0].run_id==$id and .review_evidence.barriers==[]' <<< "$report"
    cmp "$APR_LEDGER_FILE" "$TEST_DIR/report-started-ledger"
    cmp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-original-metrics"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/report-calls"
}

@test "report reconciliation: unchanged pruned archives retain observations and legacy timestamps" {
    report_reconciliation_fixture
    jq 'del(.schema_version) | .created_at="2018-01-02T03:04:05Z" | .updated_at="2019-02-03T04:05:06Z"' \
        "$TEST_DIR/report-original-metrics" > "$REPORT_RECONCILIATION_CACHE"
    cp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-legacy-cache"
    mkdir "$TEST_DIR/pruned-inputs" "$TEST_DIR/pruned-outputs"
    local inputs output run
    for inputs in .apr/runs/default/round_*.*/inputs; do
        run=${inputs%/inputs}; run=${run##*/}
        mv "$inputs" "$TEST_DIR/pruned-inputs/$run"
    done
    for output in .apr/rounds/default/round_*.md; do mv "$output" "$TEST_DIR/pruned-outputs/"; done
    sed 's@output_dir: .apr/rounds/default@output_dir: moved-output@' .apr/workflows/default.yaml > "$TEST_DIR/report-moved.yaml"
    cp "$TEST_DIR/report-moved.yaml" .apr/workflows/default.yaml
    local report
    report=$(metrics_read_with_execution default)
    jq -e --slurpfile cached "$TEST_DIR/report-legacy-cache" '
        .created_at==$cached[0].created_at and .updated_at==$cached[0].updated_at and
        .review_evidence=={refreshed_rounds:[],barriers:[]} and .convergence.detected and
        (.rounds | map({round,run_id,timestamp,documents,output,changes_from_previous})) ==
        ($cached[0].rounds | map({round,run_id,timestamp,documents,output,changes_from_previous}))
    ' <<< "$report"
    cmp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-legacy-cache"

    # A structurally valid older schema still needs its top-level defaults.
    # Normalize only the returned report; the archived file stays unchanged.
    jq '.schema_version="0.1.0" | del(.created_at,.updated_at)' "$TEST_DIR/report-legacy-cache" > "$REPORT_RECONCILIATION_CACHE"
    cp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-older-cache"
    metrics_validate_json "$(cat "$REPORT_RECONCILIATION_CACHE")"
    report=$(metrics_read_with_execution default)
    jq -e --arg schema "$METRICS_SCHEMA_VERSION" '.schema_version==$schema and
        (.created_at|type)=="string" and (.updated_at|type)=="string" and
        .review_evidence.barriers==[] and .convergence.detected' <<< "$report"
    cmp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-older-cache"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/report-calls"
    [[ ! -e moved-output && ! -e "$APR_RESUME_NETWORK" ]]
}

@test "report reconciliation: unchanged identities cannot hide altered unsafe or conflicting evidence" {
    report_reconciliation_fixture
    cp .apr/rounds/default/round_3.md "$TEST_DIR/report-original-answer"
    printf 'A mutation after successful publication.\n' >> .apr/rounds/default/round_3.md
    local report id
    id=$(jq -r .run_id .apr/rounds/default/round_3.meta.json)
    report=$(metrics_read_with_execution default)
    jq -e '.convergence.reason=="unavailable_review_evidence" and .convergence.unverified_round==3 and
        (.convergence.detected|not) and any(.review_evidence.barriers[]; .round==3)' <<< "$report"
    capture_streams bash "$APR_SCRIPT" stats
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *'Review metrics need attention'* &&
       "$CAPTURED_STDERR" != *'Consider stopping soon'* ]]
    capture_streams show_execution_summary "$report" true
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *'Review metrics need attention'* ]]
    capture_streams export_markdown "$report"
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == *'## Review Evidence'* ]]
    mv .apr/rounds/default/round_3.md "$TEST_DIR/report-mutated-answer"
    ln -s "$TEST_DIR/report-original-answer" .apr/rounds/default/round_3.md
    report=$(metrics_read_with_execution default)
    jq -e '.convergence.reason=="unavailable_review_evidence" and (.convergence.detected|not)' <<< "$report"
    mv .apr/rounds/default/round_3.md "$TEST_DIR/report-answer-alias"
    cp "$TEST_DIR/report-original-answer" .apr/rounds/default/round_3.md
    jq '.duration_ms+=1' ".apr/runs/default/$id/terminal.meta.json" > "$TEST_DIR/report-conflicting-terminal"
    ledger_validate < "$TEST_DIR/report-conflicting-terminal"
    mv "$TEST_DIR/report-conflicting-terminal" ".apr/runs/default/$id/terminal.meta.json"
    report=$(metrics_read_with_execution default)
    jq -e '.convergence.reason=="unavailable_review_evidence" and
        any(.review_evidence.barriers[]; .reason=="conflicting_selected_record")' <<< "$report"
    cmp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-original-metrics"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/report-calls"
}

@test "report reconciliation: a missing-cache successful generation is reconstructed without creating a cache" {
    resume_completed_fixture
    local id report cache=.apr/analytics/default/metrics.json
    id=$(jq -r .run_id "$TEST_DIR/original-ledger")
    mv "$cache" "$TEST_DIR/report-missing-cache"
    mv ".apr/runs/default/$id/inputs" "$TEST_DIR/report-missing-snapshots"
    report=$(metrics_read_with_execution default)
    jq -e --arg id "$id" '.rounds|length==1 and .[0].run_id==$id and .[0].documents==null and
        .[0].output.char_count>0 and .[0].trust.files[0].sha256!=null' <<< "$report"
    jq -e '.review_evidence=={refreshed_rounds:[1],barriers:[]}' <<< "$report"
    [[ ! -e "$cache" ]]
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/original-calls"
}

@test "report reconciliation: unavailable new successes block whole reports and survive intervening export filters" {
    report_reconciliation_fixture
    export APR_RESUME_BLOCK=0
    capture_streams bash "$APR_SCRIPT" run 4 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    export APR_RESUME_BLOCK=1
    cp "$APR_RESUME_CALLS" "$TEST_DIR/report-calls"
    cp "$TEST_DIR/report-original-metrics" "$REPORT_RECONCILIATION_CACHE"
    mv .apr/rounds/default/round_4.md "$TEST_DIR/report-unavailable-four"
    local report filtered
    report=$(metrics_read_with_execution default)
    jq -e '(.rounds|length)==3 and .convergence.reason=="unavailable_review_evidence" and
        .convergence.unverified_round==4 and .convergence.eligible_rounds==0 and
        any(.review_evidence.barriers[]; .round==4)' <<< "$report"
    filtered=$(metrics_filter_for_export "$report" 1-3)
    jq -e '.convergence.detected' <<< "$filtered"
    capture_streams export_csv "$report"
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    awk -F, '
        NR==1 { for(i=1;i<=NF;i++) { gsub(/^"|"$/,"",$i); col[$i]=i }
            if(!col["review_evidence_status"] || !col["review_evidence_reasons"] ||
               !col["convergence_reason"] || !col["convergence_unverified_round"]) exit 1
            next }
        $1==4 {
            if($(col["review_evidence_status"])!="\"unavailable\"" ||
               $(col["review_evidence_reasons"])!~/selected_review_unavailable/ ||
               $(col["convergence_reason"])!="\"unavailable_review_evidence\"" ||
               $(col["convergence_unverified_round"])!=4) exit 1
            found=1
        }
        END { if(!found) exit 1 }
    ' <<< "$CAPTURED_STDOUT"

    export APR_RESUME_BLOCK=0
    capture_streams bash "$APR_SCRIPT" run 5 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    export APR_RESUME_BLOCK=1
    cp "$APR_RESUME_CALLS" "$TEST_DIR/report-calls"
    cp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-with-five"
    report=$(metrics_read_with_execution default)
    filtered=$(metrics_filter_for_export "$report" 1,2,3,5)
    jq -e '(.rounds|map(.round))==[1,2,3,5] and .convergence.reason=="unavailable_review_evidence" and
        .convergence.unverified_round==4 and .convergence.eligible_rounds==1 and
        (.convergence.detected|not)' <<< "$filtered"
    capture_streams export_csv "$filtered"
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    awk -F, '
        NR==1 { for(i=1;i<=NF;i++) { gsub(/^"|"$/,"",$i); col[$i]=i }
            if(!col["convergence_reason"] || !col["convergence_unverified_round"]) exit 1
            next }
        { if($1==4 || $(col["convergence_reason"])!="\"unavailable_review_evidence\"" ||
             $(col["convergence_unverified_round"])!=4) exit 1
          found=1 }
        END { if(!found) exit 1 }
    ' <<< "$CAPTURED_STDOUT"
    cmp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-with-five"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/report-calls"
}

@test "report reconciliation: a success published during the scan cannot be hidden by the initial roster" {
    report_reconciliation_fixture
    export APR_RESUME_BLOCK=0
    capture_streams bash "$APR_SCRIPT" run 4 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    export APR_RESUME_BLOCK=1
    cp "$APR_RESUME_CALLS" "$TEST_DIR/report-calls"
    cp "$TEST_DIR/report-original-metrics" "$REPORT_RECONCILIATION_CACHE"
    mv .apr/rounds/default/round_4.meta.json "$TEST_DIR/report-late-four"
    ledger_write_start default 5 apr-default-round-5 .apr/workflows/default.yaml .apr/rounds/default/round_5.md
    mv "$APR_LEDGER_FILE" "$TEST_DIR/report-late-five"
    ledger_write_start default 6 apr-default-round-6 .apr/workflows/default.yaml .apr/rounds/default/round_6.md
    ledger_write_finish_error internal_error 1 '' 7
    mv "$APR_LEDGER_FILE" "$TEST_DIR/report-late-six"
    # Deterministically publish during the comparison phase. The three original
    # answers are identical, so this fixture returns their actual zero delta.
    calculate_change_metrics() {
        cp "$TEST_DIR/report-late-four" .apr/rounds/default/round_4.meta.json
        cp "$TEST_DIR/report-late-five" .apr/rounds/default/round_5.meta.json
        cp "$TEST_DIR/report-late-six" .apr/rounds/default/round_6.meta.json
        printf '{"lines_added":0,"lines_deleted":0,"lines_modified":0,"total_changes":0,"diff_ratio":0,"similarity_score":1,"identical":true}\n'
    }
    local report
    report=$(metrics_read_with_execution default)
    jq -e '(.rounds|map(.round))==[1,2,3] and .convergence.reason=="unavailable_review_evidence" and
        .convergence.unverified_round==4 and (.convergence.detected|not) and
        any(.review_evidence.barriers[]; .round==4 and .reason=="review_changed_during_report") and
        all(.review_evidence.barriers[]; .round!=5 and .round!=6)' <<< "$report"
    cmp "$REPORT_RECONCILIATION_CACHE" "$TEST_DIR/report-original-metrics"
    cmp "$APR_RESUME_CALLS" "$TEST_DIR/report-calls"
}
