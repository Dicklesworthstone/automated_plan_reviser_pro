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

@test "apr stats: human confidence and recommendation agree with JSON without bc" {
    setup_test_metrics "default"
    local metrics_path="$TEST_PROJECT/.apr/analytics/default/metrics.json"
    jq '.rounds=[
        {round:1,output:{char_count:1000}},
        {round:2,output:{char_count:800},changes_from_previous:{diff_ratio:0.1,similarity_score:0.85}},
        {round:3,output:{char_count:800},changes_from_previous:{diff_ratio:0.1,similarity_score:0.85}}] |
        .convergence={detected:false,confidence:0,signals:{}}' \
        "$metrics_path" > "$TEST_DIR/metrics.json"
    cp "$TEST_DIR/metrics.json" "$metrics_path"
    mkdir -p "$TEST_DIR/bin"
    export APR_TEST_BC_CALLS="$TEST_DIR/bc-calls"
    cat > "$TEST_DIR/bin/bc" <<'EOF'
#!/usr/bin/env bash
printf 'unexpected bc invocation\n' >> "$APR_TEST_BC_CALLS"
exit 99
EOF
    chmod +x "$TEST_DIR/bin/bc"
    export PATH="$TEST_DIR/bin:$PATH"

    capture_streams "$APR_SCRIPT" stats --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.convergence.confidence>0.9499 and .convergence.confidence<0.9501 and .convergence.detected' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" stats --detailed
    [[ "$CAPTURED_STATUS" -eq 0 && -z "$CAPTURED_STDOUT" ]]
    [[ "$CAPTURED_STDERR" == *'95%'* && "$CAPTURED_STDERR" == *'Status: ●'* ]]
    [[ "$CAPTURED_STDERR" == *'✓ Output size trend (1.00)'* ]]
    [[ "$CAPTURED_STDERR" == *'✓ Change velocity (1.00)'* ]]
    [[ "$CAPTURED_STDERR" == *'Specification appears stable. Consider stopping soon.'* ]]
    [[ ! -e "$APR_TEST_BC_CALLS" ]]
    cmp "$TEST_DIR/metrics.json" "$metrics_path"
}

@test "apr stats: cached convergence from invalid legacy comparisons is recomputed without writes" {
    setup_test_metrics "default"
    local metrics_path="$TEST_PROJECT/.apr/analytics/default/metrics.json"
    jq '.rounds=[
        {round:1,output:{char_count:1000}},
        {round:2,output:{char_count:500},changes_from_previous:{diff_ratio:0,similarity_score:2}},
        {round:3,output:{char_count:400},changes_from_previous:{diff_ratio:0,similarity_score:2}}] |
        .convergence={detected:true,confidence:1,estimated_rounds_remaining:null,
            signals:{output_size_trend:1,change_velocity:1,similarity_trend:1}}' \
        "$metrics_path" > "$TEST_DIR/stale-metrics.json"
    cp "$TEST_DIR/stale-metrics.json" "$metrics_path"

    capture_streams "$APR_SCRIPT" stats --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local report="$CAPTURED_STDOUT"
    jq -e '(.convergence | (.detected|not) and .confidence==0.7 and .signals.similarity_trend==0)
        and .rounds[1].changes_from_previous.similarity_score==2' <<< "$report"
    capture_streams "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --argjson report "$report" '.ok and .data.convergence==$report.convergence' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" stats --export json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --argjson report "$report" '.convergence==$report.convergence' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" stats --export md
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == *'| Convergence | 70% |'* ]]
    capture_streams "$APR_SCRIPT" stats
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *'70%'* ]]
    [[ "$CAPTURED_STDERR" != *'Consider stopping soon.'* ]]

    # The interactive dashboard receives the same report snapshot. Verify its
    # renderer without requiring a terminal or starting an input loop.
    load_apr_functions
    capture_streams dashboard_render_convergence "$(metrics_read_with_execution default)"
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *'70%'* ]]
    [[ "$CAPTURED_STDERR" != *'Nearly Converged'* && "$CAPTURED_STDERR" != *' - Converged'* ]]
    cmp "$TEST_DIR/stale-metrics.json" "$metrics_path"
}

@test "convergence: a failed requested acknowledgement breaks both sides of the comparison chain" {
    setup_test_metrics default
    local path=.apr/analytics/default/metrics.json
    jq '.rounds=[range(1;4) | . as $n | {round:$n,output:{char_count:(1000/$n|floor)},
        changes_from_previous:{diff_ratio:0,similarity_score:1,identical:true}}] |
        .rounds[1].trust={ack_requested:true,ack:{ack_present:true,ack_complete:true,ack_matches_manifest:false}}' \
        "$path" > "$TEST_DIR/observed.json"
    cp "$TEST_DIR/observed.json" "$path"
    capture_streams "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.convergence | .reason=="unverified_document_ack" and .unverified_round==2 and
        .eligible_rounds==1 and .confidence==0 and (.detected|not) and .estimated_rounds_remaining==null' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" stats --detailed
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *"Convergence unavailable"* &&
        "$CAPTURED_STDERR" != *"Consider stopping soon"* ]]
    cmp "$path" "$TEST_DIR/observed.json"

    # New eligible reviews can establish a fresh trend. The initial
    # transition from the unverified predecessor must not enter its score.
    jq '.rounds[2].changes_from_previous={diff_ratio:1,similarity_score:0} |
        .rounds += [range(4;6)|. as $n|{round:$n,output:{char_count:(1000/$n|floor)},
            changes_from_previous:{diff_ratio:0.05,similarity_score:0.95}}]' \
        "$TEST_DIR/observed.json" > "$path"
    capture_streams "$APR_SCRIPT" stats --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '(.rounds|length)==5 and .convergence.detected and .convergence.confidence==1' <<< "$CAPTURED_STDOUT"
}

@test "convergence: filtered exports derive confidence and changes from selected review evidence" {
    setup_test_metrics default
    local path=.apr/analytics/default/metrics.json
    jq '.rounds=[range(1;6)|. as $n|{round:$n,timestamp:("2026-01-0"+($n|tostring)+"T00:00:00Z"),
        output:{char_count:(1000/$n|floor)},changes_from_previous:{diff_ratio:0.05,similarity_score:0.95}}]' \
        "$path" > "$TEST_DIR/full-metrics.json"
    cp "$TEST_DIR/full-metrics.json" "$path"
    capture_streams "$APR_SCRIPT" stats --export json --rounds 2-2
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '(.rounds|length)==1 and .rounds[0].changes_from_previous==null and
        .convergence.reason=="insufficient_rounds" and .convergence.confidence==0' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" stats --export json --rounds 1,3,5
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e 'all(.rounds[]; .changes_from_previous==null) and (.convergence.detected|not) and
        .convergence.signals.similarity_trend==0 and .convergence.signals.change_velocity==0' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" stats --export json --since 2026-01-03
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '[.rounds[].round]==[3,4,5] and .rounds[0].changes_from_previous==null and
        .rounds[1].changes_from_previous.similarity_score==0.95 and .convergence.detected' <<< "$CAPTURED_STDOUT"
    cmp "$path" "$TEST_DIR/full-metrics.json"
}

@test "convergence: retargeted workflows need three reviews of the current specification" {
    setup_test_metrics default
    local path=.apr/analytics/default/metrics.json
    # Simulate live rows and a rebuilt row whose document path is retained
    # only in its recorded manifest. Content hashes change with every edit.
    jq '.rounds=[range(1;7)|. as $n|
        (if $n<=2 or $n>=4 then "SPEC.md" else "OTHER.md" end) as $spec |
        {round:$n,documents:(if $n==4 then null else {spec:{path:$spec}} end),
         trust:{files:[{role:"spec",path:$spec,sha256:($n|tostring)}]},
         output:{char_count:(2000/$n|floor)},changes_from_previous:{diff_ratio:0.05,similarity_score:0.95}}]' \
        "$path" > "$TEST_DIR/target-series.json"
    jq '.rounds|=.[0:4]' "$TEST_DIR/target-series.json" > "$path"
    capture_streams "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.convergence | .detected==false and .confidence==0 and
        .reason=="specification_changed" and .eligible_rounds==1' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" stats --detailed
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *'specification changed'* ]]
    cp "$TEST_DIR/target-series.json" "$path"
    # Removing the intervening review from an export cannot join the two
    # independent sequences on either side of a workflow reconfiguration.
    capture_streams "$APR_SCRIPT" stats --export json --rounds 1,2,4,5
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.convergence | .detected==false and .reason=="specification_changed" and .eligible_rounds==2' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" stats --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.convergence.detected' <<< "$CAPTURED_STDOUT"
    cmp "$path" "$TEST_DIR/target-series.json"
}

@test "apr stats: unreadable convergence observations cannot return empty successful JSON" {
    setup_test_metrics "default"
    local metrics_path="$TEST_PROJECT/.apr/analytics/default/metrics.json"
    jq '.rounds=[{round:1,output:[]},{round:2,output:[]},{round:3,output:[]}] |
        .convergence={detected:true,confidence:1}' "$metrics_path" > "$TEST_DIR/malformed-metrics.json"
    cp "$TEST_DIR/malformed-metrics.json" "$metrics_path"
    capture_streams "$APR_SCRIPT" stats --json
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]
    capture_streams "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="config_error"' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/malformed-metrics.json" "$metrics_path"
}

@test "apr stats: legacy no-bc and failed-diff fallbacks cannot become convergence evidence" {
    setup_test_metrics "default"
    local metrics_path="$TEST_PROJECT/.apr/analytics/default/metrics.json" total_changes
    for total_changes in 20 0; do
        jq --argjson changes "$total_changes" '.rounds=[
            {round:1,output:{char_count:1000}},
            {round:2,output:{char_count:500},changes_from_previous:{diff_ratio:0,similarity_score:1,total_changes:$changes,identical:false}},
            {round:3,output:{char_count:400},changes_from_previous:{diff_ratio:0,similarity_score:1,total_changes:$changes,identical:false}}] |
            .convergence={detected:false,confidence:0,signals:{}}' \
            "$metrics_path" > "$TEST_DIR/legacy-fallback.json"
        cp "$TEST_DIR/legacy-fallback.json" "$metrics_path"
        capture_streams "$APR_SCRIPT" stats --json
        [[ "$CAPTURED_STATUS" -eq 0 ]]
        jq -e '(.convergence | (.detected|not) and .confidence==0.35 and
            .signals.change_velocity==0 and .signals.similarity_trend==0)' <<< "$CAPTURED_STDOUT"
        capture_streams "$APR_SCRIPT" robot stats --compact
        [[ "$CAPTURED_STATUS" -eq 0 ]]
        jq -e '.ok and (.data.convergence | (.detected|not) and .confidence==0.35)' <<< "$CAPTURED_STDOUT"
        cmp "$TEST_DIR/legacy-fallback.json" "$metrics_path"
    done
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
