#!/usr/bin/env bats
# test_stats_json.bats - Integration tests for stats JSON output
#
# Tests: apr stats --json and --export json

# Load test helpers
load '../helpers/test_helper'

# =============================================================================
# Setup and Teardown
# =============================================================================

setup() {
    setup_test_environment
    log_test_start "${BATS_TEST_NAME}"

    if ! command -v jq >/dev/null 2>&1; then
        skip "jq not available"
    fi

    cd "$TEST_PROJECT"
    setup_test_workflow "default"
}

teardown() {
    log_test_end "${BATS_TEST_NAME}" "$([[ ${status:-0} -eq 0 ]] && echo pass || echo fail)"
    teardown_test_environment
}

# =============================================================================
# Tests
# =============================================================================

@test "apr stats --json: outputs empty object when metrics missing" {
    capture_streams "$APR_SCRIPT" stats --json

    log_test_actual "stdout" "$CAPTURED_STDOUT"
    log_test_actual "stderr" "$CAPTURED_STDERR"

    assert_valid_json "$CAPTURED_STDOUT"
    # Empty JSON object
    [[ "$(echo "$CAPTURED_STDOUT" | jq -r 'keys | length')" -eq 0 ]]
}

@test "apr stats --export json: outputs metrics JSON" {
    # Initialize metrics (--export requires metrics to exist)
    setup_test_metrics "default"

    run "$APR_SCRIPT" stats --export json

    log_test_output "$output"

    assert_success
    assert_valid_json "$output"
    assert_json_field_exists "$output" ".schema_version"
    assert_json_field_exists "$output" ".rounds"
}


# Use real terminal ledger evidence, with no review output or analytics index.
stats_failure_fixture() {
    load_apr_functions
    ledger_write_start default 1 apr-default-round-1 .apr/workflows/default.yaml
    APR_ATTEMPTS_COUNT=2
    APR_BUSY_WAIT_COUNT=2
    APR_BUSY_WAIT_TOTAL_MS=1500
    ORACLE_EXIT_CODE=7
    ORACLE_FAILURE_KIND=busy
    ledger_write_finish_error busy 12 '' 7
    ln "$APR_LEDGER_RECORD" "$APR_LEDGER_DIR/terminal.meta.json"
}

@test "execution stats: failed reviews are visible in human robot and JSON interfaces" {
    stats_failure_fixture
    capture_streams "$APR_SCRIPT" stats --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.rounds==[] and .execution.summary.failed_runs==1 and .execution.summary.outcomes.busy==1 and
        .execution.summary.attempts_count==2 and .execution.summary.busy_wait_total_ms==1500' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.round_count==0 and .data.execution.summary.failed_runs==1' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" stats
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *'Failed: 1'* && "$CAPTURED_STDERR" == *'Round 1: busy'* ]]
    [[ ! -e .apr/analytics/default/metrics.json ]]
}

@test "execution stats: failure-only exports retain observed outcome without inventing review rounds" {
    stats_failure_fixture
    capture_streams "$APR_SCRIPT" stats --export json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.rounds==[] and .execution.summary.runs==1 and .execution.runs[0].outcome.oracle_exit_code==7' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" stats --export csv
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == *'"execution"'* && "$CAPTURED_STDOUT" == *'"busy"'* ]]
    capture_streams "$APR_SCRIPT" stats --export md
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == *'## Execution History'* && "$CAPTURED_STDOUT" == *'| busy | 12 | 2 | 0 | 2 | 1500 |'* ]]
    [[ ! -e .apr/analytics/default/metrics.json && ! -e .apr/rounds/default/round_1.md ]]
}

@test "execution stats: queued-only work remains observable before the first review" {
    capture_streams "$APR_SCRIPT" robot queue add 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.round_count==0 and .data.execution.summary.runs==0 and
        .data.execution.summary.queue_requests==1 and .data.execution.summary.queue_counts.queued==1' <<< "$CAPTURED_STDOUT"
    [[ ! -e .apr/analytics/default/metrics.json ]]
}
