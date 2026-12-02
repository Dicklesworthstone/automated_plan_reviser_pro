#!/usr/bin/env bats
# Selected-review comparisons and concurrent metrics writers. Oracle fixtures
# are local programs; these tests do not exercise a live model or browser.
load '../helpers/test_helper.bash'

setup() {
    setup_test_environment
    load_apr_functions
    setup_test_workflow default
    REVIEW_METRICS_WORKERS=()
    export APR_NO_NPX=1 APR_MAX_RETRIES=1 APR_INITIAL_BACKOFF=0 APR_RECOVERY_WAIT_SECS=0
}

teardown() {
    if [[ -n "${REVIEW_METRICS_RELEASE:-}" ]]; then
        touch "$REVIEW_METRICS_RELEASE"
    fi
    local worker
    for worker in "${REVIEW_METRICS_WORKERS[@]}"; do
        wait "$worker" 2>/dev/null || true
    done
    teardown_test_environment
}

review_metrics_oracle() {
    mkdir -p "$TEST_DIR/bin"
    cat > "$TEST_DIR/bin/oracle" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
    --version) printf 'oracle 1.0.0\n'; exit 0 ;;
    --help) printf '%s\n' '--notify --browser-attachments --write-output'; exit 0 ;;
    status) printf 'No active sessions\n'; exit 0 ;;
    session) exit 19 ;;
esac
for argument in "$@"; do [[ "$argument" != --render ]] || exit 0; done
output=''
while [[ "$#" -gt 0 ]]; do
    case "$1" in --write-output) output="$2"; shift ;; esac
    shift
done
printf 'producer\n' >> "$REVIEW_METRICS_CALLS"
if [[ "${REVIEW_METRICS_FAIL:-false}" == true ]]; then
    printf 'Deliberate fixture producer failure\n' >&2
    exit 19
fi
for ((line=0;line<100;line++)); do
    printf '%s\n' "$REVIEW_METRICS_TEXT"
done > "$output"
EOF
    chmod +x "$TEST_DIR/bin/oracle"
    export PATH="$TEST_DIR/bin:$PATH" REVIEW_METRICS_CALLS="$TEST_DIR/producer-calls"
}

review_metrics_wait_file() {
    local file="$1" limit="${2:-500}" attempt
    for ((attempt=0;attempt<limit;attempt++)); do
        [[ ! -f "$file" ]] || return 0
        sleep 0.01
    done
    printf 'Timed out waiting for %s\n' "$file" >&2
    return 1
}

review_metrics_three_rounds() {
    local round rounds=.apr/rounds/default
    mkdir -p "$rounds"
    printf 'Earlier architectural review.\nImportant different recommendation.\n' > "$rounds/round_1.md"
    printf 'Revised design.\nExplicit validation and recovery.\n' > "$rounds/round_2.md"
    cp "$rounds/round_2.md" "$rounds/round_3.md"
    # As in the contention tests below, only input provenance is stubbed.
    # The cache, selected answers, comparisons, locking and publication are real.
    metrics_run_provenance() { printf '{}\n'; }
    APR_RUN_WORKFLOW=default
    APR_REPLAY_FILE_ARGS=(--file "$TEST_PROJECT/README.md" --file "$TEST_PROJECT/SPECIFICATION.md")
    for round in 1 2 3; do
        printf '{"round":%s,"finished_at":"2026-01-01T00:00:0%sZ","inputs":{"files":[]}}\n' \
            "$round" "$round" > "$TEST_DIR/round_${round}.json"
        APR_RUN_ROUND="$round" APR_RUN_OUTPUT_PATH="$rounds/round_${round}.md" APR_LEDGER_RECORD="$TEST_DIR/round_${round}.json"
        record_completed_round_metrics
    done
}

@test "review metrics: failed successor comparison preserves the whole previous report" {
    review_metrics_three_rounds
    local metrics
    metrics=$(metrics_file_path default)
    cp "$metrics" "$TEST_DIR/previous-report.json"
    cp .apr/rounds/default/round_3.md .apr/rounds/default/round_1.md
    APR_RUN_ROUND=1 APR_RUN_OUTPUT_PATH=.apr/rounds/default/round_1.md APR_LEDGER_RECORD="$TEST_DIR/round_1.json"

    eval "$(declare -f calculate_round_changes | sed '1s/calculate_round_changes/review_metrics_real_changes/')"
    calculate_round_changes() {
        if [[ "$2" == 2 ]]; then
            printf 'Injected successor read failure.\n' >&2
            return 1
        fi
        review_metrics_real_changes "$@"
    }
    run record_completed_round_metrics
    assert_failure
    cmp "$metrics" "$TEST_DIR/previous-report.json"
}

@test "review metrics: rerun publishes row successor comparison and score in one snapshot" {
    review_metrics_three_rounds
    local metrics writer expected
    metrics=$(metrics_file_path default)
    cp "$metrics" "$TEST_DIR/previous-report.json"
    cp .apr/rounds/default/round_3.md .apr/rounds/default/round_1.md
    APR_RUN_ROUND=1 APR_RUN_OUTPUT_PATH=.apr/rounds/default/round_1.md APR_LEDGER_RECORD="$TEST_DIR/round_1.json"
    REVIEW_METRICS_CALCULATED="$TEST_DIR/successor-calculated"
    REVIEW_METRICS_RELEASE="$TEST_DIR/release-rerun"
    eval "$(declare -f calculate_round_changes | sed '1s/calculate_round_changes/review_metrics_real_changes/')"
    calculate_round_changes() {
        local result
        result=$(review_metrics_real_changes "$@") || return $?
        if [[ "$2" == 2 ]]; then
            touch "$REVIEW_METRICS_CALCULATED"
            review_metrics_wait_file "$REVIEW_METRICS_RELEASE" || return 1
        fi
        printf '%s\n' "$result"
    }
    record_completed_round_metrics > "$TEST_DIR/rerun.log" 2>&1 &
    writer=$!
    REVIEW_METRICS_WORKERS=("$writer")
    review_metrics_wait_file "$REVIEW_METRICS_CALCULATED"
    # A lock-free reader must still see the complete old report at this point.
    cmp "$metrics" "$TEST_DIR/previous-report.json"
    touch "$REVIEW_METRICS_RELEASE"
    wait "$writer"

    expected=$(calculate_convergence_from_metrics "$(cat "$metrics")")
    jq -e --argjson expected "$expected" '
        [.rounds[].round]==[1,2,3] and
        .rounds[0].output.char_count==.rounds[1].output.char_count and
        .rounds[1].changes_from_previous.identical and
        .convergence==$expected
    ' "$metrics"
}

@test "review metrics: gaps skip failed rounds and rerunning an earlier round refreshes its next review" {
    review_metrics_oracle
    export REVIEW_METRICS_TEXT='Alpha review: preserve the initial architectural recommendations and provenance.'
    run bash "$APR_SCRIPT" run 1 --wait
    assert_success

    export REVIEW_METRICS_FAIL=true
    run bash "$APR_SCRIPT" run 2 --wait
    assert_failure
    jq -e '.state=="failed"' .apr/rounds/default/round_2.meta.json

    export REVIEW_METRICS_FAIL=false
    export REVIEW_METRICS_TEXT='Beta review: adopt the revised architecture with explicit validation and recovery.'
    run bash "$APR_SCRIPT" run 3 --wait
    assert_success

    local metrics old_first third before third_after expected
    metrics=$(metrics_file_path default)
    old_first=$(round_review_path default 1)
    third=$(round_review_path default 3)
    expected=$(calculate_change_metrics "$old_first" "$third")
    jq -e --argjson expected "$expected" '.rounds[] | select(.round==3) | .changes_from_previous==$expected and .changes_from_previous.identical==false' "$metrics"
    before=$(jq -c '.rounds[] | select(.round==3) | del(.changes_from_previous)' "$metrics")
    cp "$old_first" "$TEST_DIR/initial-review"

    run bash "$APR_SCRIPT" run 1 --force --wait
    assert_success
    [[ $(round_review_path default 1) != "$old_first" ]]
    cmp "$old_first" "$TEST_DIR/initial-review"
    [[ $(round_review_path default 3) == "$third" ]]
    third_after=$(jq -c '.rounds[] | select(.round==3) | del(.changes_from_previous)' "$metrics")
    [[ "$third_after" == "$before" ]]
    jq -e '.rounds[] | select(.round==3) | .changes_from_previous.identical and .changes_from_previous.total_changes==0' "$metrics"
    [[ $(wc -l < "$REVIEW_METRICS_CALLS") -eq 4 ]]

    # A corrupt predecessor is an error, not permission to silently skip it.
    cp .apr/rounds/default/round_2.meta.json "$TEST_DIR/failed-round-before"
    printf '{}\n' > .apr/rounds/default/round_2.meta.json
    run calculate_round_changes default 3 .apr/rounds/default
    [[ "$status" -eq 4 ]]
    [[ "$output" == *'invalid or unsafe ledger'* ]]
}

@test "review metrics: a successor holds the metrics lock from calculation through publication" {
    command -v flock >/dev/null 2>&1 || skip 'requires the flock implementation of the workflow metrics lock'
    local rounds=.apr/rounds/default
    mkdir -p "$rounds"
    printf 'Old predecessor answer.\n' > "$rounds/round_1.md"
    printf 'New useful answer.\n' > "$rounds/round_2.md"
    cp "$rounds/round_2.md" "$TEST_DIR/new-predecessor.md"

    # These minimal ledger fixtures supply document/provenance inputs only.
    # Output selection, change calculation, locking and JSON merges are real.
    printf '{"round":1,"finished_at":"2026-01-01T00:00:00Z","inputs":{"files":[]}}\n' > "$TEST_DIR/one.json"
    printf '{"round":2,"finished_at":"2026-01-01T00:00:01Z","inputs":{"files":[]}}\n' > "$TEST_DIR/two.json"
    metrics_run_provenance() { printf '{}\n'; }
    APR_RUN_WORKFLOW=default
    APR_REPLAY_FILE_ARGS=(--file "$TEST_PROJECT/README.md" --file "$TEST_PROJECT/SPECIFICATION.md")
    APR_RUN_ROUND=1 APR_RUN_OUTPUT_PATH="$rounds/round_1.md" APR_LEDGER_RECORD="$TEST_DIR/one.json"
    record_completed_round_metrics

    # Pause after the real successor calculation, before its metrics write.
    eval "$(declare -f calculate_round_changes | sed '1s/calculate_round_changes/review_metrics_real_changes/')"
    eval "$(declare -f metrics_lock | sed '1s/metrics_lock/review_metrics_real_lock/')"
    REVIEW_METRICS_CALCULATED="$TEST_DIR/calculated"
    REVIEW_METRICS_RELEASE="$TEST_DIR/release"
    REVIEW_METRICS_LOCK_ATTEMPT="$TEST_DIR/predecessor-lock-attempt"
    calculate_round_changes() {
        local result
        result=$(review_metrics_real_changes "$@") || return $?
        if [[ "${REVIEW_METRICS_PAUSE:-false}" == true && "$2" == 2 ]]; then
            touch "$REVIEW_METRICS_CALCULATED"
            review_metrics_wait_file "$REVIEW_METRICS_RELEASE" || return 1
        fi
        printf '%s\n' "$result"
    }
    metrics_lock() {
        [[ "${REVIEW_METRICS_PREDECESSOR:-false}" != true ]] || touch "$REVIEW_METRICS_LOCK_ATTEMPT"
        review_metrics_real_lock "$@"
    }

    (
        APR_RUN_ROUND=2 APR_RUN_OUTPUT_PATH="$rounds/round_2.md" APR_LEDGER_RECORD="$TEST_DIR/two.json"
        REVIEW_METRICS_PAUSE=true
        record_completed_round_metrics
    ) > "$TEST_DIR/successor.log" 2>&1 &
    local successor=$!
    REVIEW_METRICS_WORKERS=("$successor")
    review_metrics_wait_file "$REVIEW_METRICS_CALCULATED"

    # This is a deterministic contention probe, not a timing-based sleep.
    run flock -n "$(metrics_dir default)/.metrics.lock" true
    [[ "$status" -eq 1 ]]

    mv "$TEST_DIR/new-predecessor.md" "$rounds/round_1.md"
    (
        APR_RUN_ROUND=1 APR_RUN_OUTPUT_PATH="$rounds/round_1.md" APR_LEDGER_RECORD="$TEST_DIR/one.json"
        REVIEW_METRICS_PREDECESSOR=true
        record_completed_round_metrics
    ) > "$TEST_DIR/predecessor.log" 2>&1 &
    local predecessor=$!
    REVIEW_METRICS_WORKERS+=("$predecessor")
    review_metrics_wait_file "$REVIEW_METRICS_LOCK_ATTEMPT"
    touch "$REVIEW_METRICS_RELEASE"
    wait "$successor"
    wait "$predecessor"

    local expected metrics
    expected=$(calculate_change_metrics "$rounds/round_1.md" "$rounds/round_2.md")
    metrics=$(metrics_file_path default)
    jq -e --argjson expected "$expected" '.rounds[] | select(.round==2) | .changes_from_previous==$expected and .changes_from_previous.identical' "$metrics"
    jq -e '[.rounds[].round]==[1,2]' "$metrics"
}

@test "review metrics: an older paused writer cannot replace a newer successful run of the same round" {
    review_metrics_oracle
    export REVIEW_METRICS_TEXT='Original review: retain the initial plan recommendations without losing its record.'
    run bash "$APR_SCRIPT" run 1 --wait
    assert_success

    local old_output metrics newer_output newer_record
    old_output=$(round_review_path default 1)
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/older-ledger.json"
    cp "$old_output" "$TEST_DIR/older-answer"
    metrics=$(metrics_file_path default)
    APR_RUN_WORKFLOW=default
    APR_RUN_ROUND=1
    APR_RUN_OUTPUT_PATH="$old_output"
    APR_LEDGER_RECORD="$TEST_DIR/older-ledger.json"
    APR_REPLAY_FILE_ARGS=(--file "$TEST_PROJECT/README.md" --file "$TEST_PROJECT/SPECIFICATION.md")

    eval "$(declare -f metrics_lock | sed '1s/metrics_lock/review_metrics_real_lock/')"
    REVIEW_METRICS_LOCK_WAITING="$TEST_DIR/older-writer-waiting"
    REVIEW_METRICS_RELEASE="$TEST_DIR/release-older-writer"
    metrics_lock() {
        if [[ "${REVIEW_METRICS_DELAY_OLD:-false}" == true ]]; then
            touch "$REVIEW_METRICS_LOCK_WAITING"
            review_metrics_wait_file "$REVIEW_METRICS_RELEASE" 3000 || return 1
        fi
        review_metrics_real_lock "$@"
    }

    # Capture the old answer's real document metrics and ledger provenance,
    # then pause immediately before acquiring the real workflow metrics lock.
    (
        REVIEW_METRICS_DELAY_OLD=true
        record_completed_round_metrics
    ) > "$TEST_DIR/older-writer.log" 2>&1 &
    local older_writer=$!
    REVIEW_METRICS_WORKERS=("$older_writer")
    review_metrics_wait_file "$REVIEW_METRICS_LOCK_WAITING"

    export REVIEW_METRICS_TEXT='Newer review: use the corrected design with complete validation and recovery requirements.'
    run bash "$APR_SCRIPT" run 1 --force --wait
    assert_success
    newer_output=$(round_review_path default 1)
    [[ "$newer_output" != "$old_output" ]]
    newer_record=$(jq -c '.rounds[] | select(.round==1)' "$metrics")
    jq -e --arg output "$newer_output" --arg run_id "$(jq -r .run_id .apr/rounds/default/round_1.meta.json)" \
        '.rounds[] | select(.round==1) | .output.path==$output and .run_id==$run_id' "$metrics"

    touch "$REVIEW_METRICS_RELEASE"
    wait "$older_writer"
    [[ $(jq -c '.rounds[] | select(.round==1)' "$metrics") == "$newer_record" ]]
    [[ $(round_review_path default 1) == "$newer_output" ]]
    cmp "$old_output" "$TEST_DIR/older-answer"
    [[ $(wc -l < "$REVIEW_METRICS_CALLS") -eq 2 ]]
}
