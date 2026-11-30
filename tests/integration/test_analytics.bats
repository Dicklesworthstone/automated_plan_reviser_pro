#!/usr/bin/env bats
# test_analytics.bats - Integration tests for analytics features
#
# Covers:
#   - backfill command (metrics generation)
#   - stats export formats (json/csv/md)
#   - export filtering (rounds)

load '../helpers/test_helper'

setup() {
    setup_test_environment
    log_test_start "${BATS_TEST_NAME}"

    cd "$TEST_PROJECT"
    setup_test_workflow "default"

    # Create a couple of rounds for backfill/export tests
    create_mock_round 1 "default" "# Round 1\nInitial feedback."
    create_mock_round 2 "default" "# Round 2\nRefined feedback."
}

teardown() {
    log_test_end "${BATS_TEST_NAME}" "$([[ ${status:-0} -eq 0 ]] && echo pass || echo fail)"
    teardown_test_environment
}

skip_if_no_jq() {
    if ! command -v jq &>/dev/null; then
        skip "jq not available"
    fi
}

@test "backfill: generates metrics file and marks rounds as backfilled" {
    skip_if_no_jq

    run "$APR_SCRIPT" backfill

    log_test_output "$output"
    assert_success

    local metrics_path="$TEST_PROJECT/.apr/analytics/default/metrics.json"
    assert_file_exists "$metrics_path"

    local backfilled
    backfilled=$(jq -r 'any(.rounds[]?; .backfilled == true)' "$metrics_path")
    [[ "$backfilled" == "true" ]]
}

@test "backfill: repeated boilerplate cannot disguise different recommendations as convergence" {
    local round
    for round in {1..6}; do
        {
            printf '## Review\n'
            printf '\n%.0s' {1..80}
            printf 'Distinct recommendation for revision %s\n' "$round"
        } > "$TEST_PROJECT/.apr/rounds/default/round_${round}.md"
    done

    capture_streams "$APR_SCRIPT" backfill
    [[ "$CAPTURED_STATUS" -eq 0 ]] || { printf '%s\n' "$CAPTURED_STDERR"; return 1; }
    capture_streams "$APR_SCRIPT" stats --export json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e 'all(.rounds[1:][]; .changes_from_previous.similarity_score==0.5)' <<< "$CAPTURED_STDOUT"
    jq -e '(.convergence.detected|not) and .convergence.signals.similarity_trend==0 and
        .convergence.confidence<0.75' <<< "$CAPTURED_STDOUT"
}

@test "backfill and stats: real converging revisions work without optional bc" {
    mkdir -p "$TEST_DIR/bin"
    cat > "$TEST_DIR/bin/bc" <<'EOF'
#!/usr/bin/env bash
printf 'unexpected bc invocation\n' > "$APR_ANALYTICS_BC_CALLED"
exit 127
EOF
    chmod +x "$TEST_DIR/bin/bc"
    export PATH="$TEST_DIR/bin:$PATH" APR_ANALYTICS_BC_CALLED="$TEST_DIR/bc-called"

    local round line
    for round in {1..6}; do
        for ((line=1; line<=104-round; line++)); do
            printf 'Keep specification requirement %s\n' "$line"
        done > "$TEST_PROJECT/.apr/rounds/default/round_${round}.md"
    done

    capture_streams "$APR_SCRIPT" backfill
    [[ "$CAPTURED_STATUS" -eq 0 ]] || { printf '%s\n' "$CAPTURED_STDERR"; return 1; }
    capture_streams "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]] || { printf '%s\n' "$CAPTURED_STDOUT" "$CAPTURED_STDERR"; return 1; }
    jq -e '.ok and .data.convergence.detected and .data.convergence.confidence>=0.75 and
        all(.data.rounds[1:][]; .changes_from_previous.diff_ratio>0 and
            .changes_from_previous.similarity_score<1)' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" stats
    [[ "$CAPTURED_STATUS" -eq 0 ]] || { printf '%s\n' "$CAPTURED_STDERR"; return 1; }
    [[ "$CAPTURED_STDERR" != *"convergence disabled"* && ! -e "$APR_ANALYTICS_BC_CALLED" ]]
}

@test "backfill: a failed comparison remains unknown through stats export" {
    mkdir -p "$TEST_DIR/bin"
    cat > "$TEST_DIR/bin/diff" <<'EOF'
#!/usr/bin/env bash
printf 'Cannot read comparison input\n' >&2
exit 2
EOF
    chmod +x "$TEST_DIR/bin/diff"
    export PATH="$TEST_DIR/bin:$PATH"

    capture_streams "$APR_SCRIPT" backfill
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *"change metrics are unavailable"* ]]
    capture_streams "$APR_SCRIPT" stats --export json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.rounds[1].changes_from_previous==null and (.convergence.detected|not)' <<< "$CAPTURED_STDOUT"
}

@test "stats --export json: outputs valid JSON" {
    skip_if_no_jq

    run "$APR_SCRIPT" backfill
    assert_success

    run "$APR_SCRIPT" stats --export json

    log_test_output "$output"
    assert_success
    assert_valid_json "$output"

    local schema
    schema=$(echo "$output" | jq -r '.schema_version')
    [[ "$schema" == "1.0.0" ]]
}

@test "stats --export csv: outputs header row" {
    run "$APR_SCRIPT" backfill
    assert_success

    run "$APR_SCRIPT" stats --export csv

    log_test_output "$output"
    assert_success
    # CSV headers may be quoted or unquoted
    [[ "$output" == *"round"*"timestamp"*"output_chars"* ]]
}

@test "stats --export md: outputs report header" {
    run "$APR_SCRIPT" backfill
    assert_success

    run "$APR_SCRIPT" stats --export md

    log_test_output "$output"
    assert_success
    [[ "$output" == *"APR Metrics Report"* ]]
}

@test "stats --export json --rounds filters rounds" {
    skip_if_no_jq

    run "$APR_SCRIPT" backfill
    assert_success

    run "$APR_SCRIPT" stats --export json --rounds 1-1

    log_test_output "$output"
    assert_success
    assert_valid_json "$output"

    local count
    count=$(echo "$output" | jq -r '.rounds | length')
    [[ "$count" == "1" ]]
}
