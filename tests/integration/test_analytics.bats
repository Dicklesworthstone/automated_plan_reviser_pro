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

@test "atomic backfill: a late collector failure keeps the previous complete report readable" {
    capture_streams "$APR_SCRIPT" backfill
    [[ "$CAPTURED_STATUS" == 0 ]]
    local metrics=.apr/analytics/default/metrics.json worker i result=0
    cp "$metrics" "$TEST_DIR/prior.json"
    create_mock_round 3 default 'A later review'
    mkdir -p "$TEST_DIR/bin"
    export BACKFILL_JQ
    BACKFILL_JQ=$(command -v jq)
    cat > "$TEST_DIR/bin/jq" <<'EOF'
#!/usr/bin/env bash
if [[ " $* " == *" --arg path .apr/rounds/default/round_2.md --argjson char_count "* ]]; then
    if [[ "${BACKFILL_FAULT:-fail}" == edit ]]; then
        printf 'Edited during the rebuild.\n' >> .apr/rounds/default/round_1.md
        exec "$BACKFILL_JQ" "$@"
    fi
    : > "$TEST_DIR/collecting"
    for ((i=0;i<200;i++)); do [[ ! -e "$TEST_DIR/release" ]] || break; sleep 0.05; done
    exit 47
fi
exec "$BACKFILL_JQ" "$@"
EOF
    chmod +x "$TEST_DIR/bin/jq"
    PATH="$TEST_DIR/bin:$PATH" "$APR_SCRIPT" backfill --force > "$TEST_DIR/log" 2>&1 &
    worker=$!
    for ((i=0;i<200;i++)); do [[ ! -e "$TEST_DIR/collecting" ]] || break; sleep 0.05; done
    capture_streams "$APR_SCRIPT" stats --export json
    : > "$TEST_DIR/release"
    wait "$worker" || result=$?
    [[ -f "$TEST_DIR/collecting" && "$CAPTURED_STATUS" == 0 ]]
    jq -e '[.rounds[].round]==[1,2]' <<< "$CAPTURED_STDOUT"
    [[ "$result" -ne 0 ]]
    cmp "$metrics" "$TEST_DIR/prior.json"

    # A collector can succeed while a previously scanned review changes.
    PATH="$TEST_DIR/bin:$PATH" BACKFILL_FAULT=edit capture_streams "$APR_SCRIPT" backfill --all --force
    [[ "$CAPTURED_STATUS" -ne 0 && "$CAPTURED_STDERR" == *"Round 1 changed"* ]]
    cmp "$metrics" "$TEST_DIR/prior.json"
}

@test "atomic backfill: a rebuild waiting for analytics ownership includes the newly published round" {
    command -v flock >/dev/null || skip "descriptor lock required"
    capture_streams "$APR_SCRIPT" backfill
    [[ "$CAPTURED_STATUS" == 0 ]]
    local metrics=.apr/analytics/default/metrics.json held worker i
    exec {held}<>".apr/analytics/default/.metrics.lock"
    flock -x "$held"
    export BACKFILL_FLOCK
    BACKFILL_FLOCK=$(command -v flock)
    mkdir -p "$TEST_DIR/bin"
    cat > "$TEST_DIR/bin/flock" <<'EOF'
#!/usr/bin/env bash
: > "$TEST_DIR/waiting"
exec "$BACKFILL_FLOCK" "$@"
EOF
    chmod +x "$TEST_DIR/bin/flock"
    (
        exec {held}>&-
        PATH="$TEST_DIR/bin:$PATH" "$APR_SCRIPT" backfill --force
    ) > "$TEST_DIR/log" 2>&1 &
    worker=$!
    for ((i=0;i<200;i++)); do [[ ! -e "$TEST_DIR/waiting" ]] || break; sleep 0.05; done
    create_mock_round 3 default 'New review published while the rebuild was waiting'
    exec {held}>&-
    wait "$worker"
    [[ -f "$TEST_DIR/waiting" ]]
    jq -e '[.rounds[].round]==[1,2,3] and (.rounds[2].changes_from_previous|type)=="object"' "$metrics"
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
