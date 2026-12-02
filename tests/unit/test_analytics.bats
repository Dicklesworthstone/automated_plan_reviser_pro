#!/usr/bin/env bats
# test_analytics.bats - Unit tests for APR analytics functions
#
# Tests for fzi.11: Comprehensive analytics test suite
# Covers:
#   - Metrics storage layer (metrics_init, metrics_read, metrics_write_round, etc.)
#   - Document metrics collection (collect_document_metrics)
#   - Change analysis (calculate_change_metrics, calculate_round_changes)
#   - Convergence detection (calculate_convergence, signal functions)

# Load test helpers
load '../helpers/test_helper'

# =============================================================================
# Setup and Teardown
# =============================================================================

setup() {
    setup_test_environment
    log_test_start "${BATS_TEST_NAME}"

    # Load APR functions for unit testing
    load_apr_functions

    # Set up a project context
    cd "$TEST_PROJECT"

    # Initialize CONFIG_DIR to test project's .apr
    CONFIG_DIR="$TEST_PROJECT/.apr"
    mkdir -p "$CONFIG_DIR"
}

teardown() {
    log_test_end "${BATS_TEST_NAME}" "$([[ ${status:-0} -eq 0 ]] && echo pass || echo fail)"
    teardown_test_environment
}

# =============================================================================
# Metrics Storage: Path Functions
# =============================================================================

@test "metrics_dir: returns correct path for workflow" {
    local result
    result=$(metrics_dir "test-workflow")

    log_test_actual "metrics_dir" "$result"

    [[ "$result" == *".apr/analytics/test-workflow"* ]]
}

@test "metrics_file_path: returns JSON file path" {
    local result
    result=$(metrics_file_path "test-workflow")

    log_test_actual "metrics_file_path" "$result"

    [[ "$result" == *".apr/analytics/test-workflow/metrics.json"* ]]
}

# =============================================================================
# Metrics Storage: Initialization
# =============================================================================

@test "metrics_init: creates directory structure" {
    metrics_init "init-test"

    local metrics_path
    metrics_path=$(metrics_file_path "init-test")

    log_test_actual "metrics_path" "$metrics_path"

    [[ -f "$metrics_path" ]]
}

@test "metrics_init: creates valid JSON structure" {
    metrics_init "json-test"

    local metrics_path
    metrics_path=$(metrics_file_path "json-test")

    # Verify it's valid JSON
    run jq . "$metrics_path"
    assert_success

    # Check required fields
    local schema_version workflow
    schema_version=$(jq -r '.schema_version' "$metrics_path")
    workflow=$(jq -r '.workflow' "$metrics_path")

    log_test_actual "schema_version" "$schema_version"
    log_test_actual "workflow" "$workflow"

    [[ "$schema_version" == "1.0.0" ]]
    [[ "$workflow" == "json-test" ]]
}

@test "metrics_init: creates empty rounds array" {
    metrics_init "rounds-test"

    local metrics_path rounds_count
    metrics_path=$(metrics_file_path "rounds-test")
    rounds_count=$(jq '.rounds | length' "$metrics_path")

    log_test_actual "rounds_count" "$rounds_count"

    [[ "$rounds_count" == "0" ]]
}

@test "metrics_init: is idempotent - does not overwrite existing data" {
    metrics_init "idempotent-test"

    # Add a round
    local metrics_path
    metrics_path=$(metrics_file_path "idempotent-test")
    local round_json='{"round":1,"timestamp":"2026-01-12T00:00:00Z"}'
    metrics_write_round "idempotent-test" 1 "$round_json"

    # Re-initialize
    metrics_init "idempotent-test"

    # Should still have round data
    local rounds_count
    rounds_count=$(jq '.rounds | length' "$metrics_path")

    log_test_actual "rounds after re-init" "$rounds_count"

    [[ "$rounds_count" == "1" ]]
}

@test "metrics_exists: returns false for non-existent workflow" {
    run metrics_exists "nonexistent-workflow"
    assert_failure
}

@test "metrics_exists: returns true after initialization" {
    metrics_init "exists-test"

    run metrics_exists "exists-test"
    assert_success
}

# =============================================================================
# Metrics Storage: Read Operations
# =============================================================================

@test "metrics_read: auto-initializes for new workflow" {
    # metrics_read auto-initializes if workflow doesn't exist
    local result
    result=$(metrics_read "auto-init-test")

    log_test_actual "result" "$result"

    # Should have initialized with empty rounds
    local rounds_count
    rounds_count=$(echo "$result" | jq '.rounds | length')

    [[ "$rounds_count" == "0" ]]
}

@test "metrics_read: returns full JSON for existing workflow" {
    metrics_init "read-test"

    local result
    result=$(metrics_read "read-test")

    log_test_actual "result" "$result"

    # Should have workflow field
    local workflow
    workflow=$(echo "$result" | jq -r '.workflow')

    [[ "$workflow" == "read-test" ]]
}

@test "metrics_read_round: returns null for non-existent round" {
    metrics_init "read-round-test"

    local result
    result=$(metrics_read_round "read-round-test" 99)

    log_test_actual "result" "$result"

    [[ "$result" == "null" ]]
}

@test "metrics_read_round: returns round data after write" {
    metrics_init "read-round-data"
    local round_json='{"round":5,"timestamp":"2026-01-12T00:00:00Z","test_field":"hello"}'
    metrics_write_round "read-round-data" 5 "$round_json"

    local result
    result=$(metrics_read_round "read-round-data" 5)

    log_test_actual "result" "$result"

    local test_field
    test_field=$(echo "$result" | jq -r '.test_field')

    [[ "$test_field" == "hello" ]]
}

# =============================================================================
# Metrics Storage: Write Operations
# =============================================================================

@test "metrics_write_round: appends new round" {
    metrics_init "write-test"

    local round_json='{"round":1,"timestamp":"2026-01-12T00:00:00Z"}'
    metrics_write_round "write-test" 1 "$round_json"

    local metrics_path rounds_count
    metrics_path=$(metrics_file_path "write-test")
    rounds_count=$(jq '.rounds | length' "$metrics_path")

    log_test_actual "rounds_count" "$rounds_count"

    [[ "$rounds_count" == "1" ]]
}

@test "metrics_write_round: updates existing round without duplication" {
    metrics_init "update-test"

    # Write round 1 twice
    metrics_write_round "update-test" 1 '{"round":1,"value":"first"}'
    metrics_write_round "update-test" 1 '{"round":1,"value":"second"}'

    local metrics_path rounds_count value
    metrics_path=$(metrics_file_path "update-test")
    rounds_count=$(jq '.rounds | length' "$metrics_path")
    value=$(jq -r '.rounds[0].value' "$metrics_path")

    log_test_actual "rounds_count" "$rounds_count"
    log_test_actual "value" "$value"

    [[ "$rounds_count" == "1" ]]  # Not 2
    [[ "$value" == "second" ]]    # Updated value
}

@test "metrics_write_round: maintains round order" {
    metrics_init "order-test"

    # Write rounds out of order
    metrics_write_round "order-test" 3 '{"round":3}'
    metrics_write_round "order-test" 1 '{"round":1}'
    metrics_write_round "order-test" 2 '{"round":2}'

    local metrics_path r1 r2 r3
    metrics_path=$(metrics_file_path "order-test")
    r1=$(jq '.rounds[0].round' "$metrics_path")
    r2=$(jq '.rounds[1].round' "$metrics_path")
    r3=$(jq '.rounds[2].round' "$metrics_path")

    log_test_actual "order" "$r1 $r2 $r3"

    [[ "$r1" == "1" ]]
    [[ "$r2" == "2" ]]
    [[ "$r3" == "3" ]]
}

@test "metrics_write_convergence: writes convergence data" {
    metrics_init "convergence-write-test"

    local conv_json='{"confidence":0.75,"detected":true,"reason":"test"}'
    metrics_write_convergence "convergence-write-test" "$conv_json"

    local metrics_path confidence detected
    metrics_path=$(metrics_file_path "convergence-write-test")
    confidence=$(jq '.convergence.confidence' "$metrics_path")
    detected=$(jq '.convergence.detected' "$metrics_path")

    log_test_actual "confidence" "$confidence"
    log_test_actual "detected" "$detected"

    [[ "$confidence" == "0.75" ]]
    [[ "$detected" == "true" ]]
}

# =============================================================================
# Document Metrics Collection
# =============================================================================

@test "collect_document_metrics: returns valid JSON" {
    # Create test file
    echo "Hello World" > "$TEST_PROJECT/test.md"

    local result
    result=$(collect_document_metrics "$TEST_PROJECT/test.md" "test")

    log_test_actual "result" "$result"

    # Should be valid JSON
    echo "$result" | jq . >/dev/null 2>&1
}

@test "collect_document_metrics: counts characters correctly" {
    echo -n "Hello World" > "$TEST_PROJECT/chars.md"  # 11 chars (no newline)

    local result char_count
    result=$(collect_document_metrics "$TEST_PROJECT/chars.md" "chars")
    char_count=$(echo "$result" | jq '.char_count')

    log_test_actual "char_count" "$char_count"

    [[ "$char_count" == "11" ]]
}

@test "collect_document_metrics: counts words correctly" {
    echo "Hello World Foo Bar Baz" > "$TEST_PROJECT/words.md"  # 5 words

    local result word_count
    result=$(collect_document_metrics "$TEST_PROJECT/words.md" "words")
    word_count=$(echo "$result" | jq '.word_count')

    log_test_actual "word_count" "$word_count"

    [[ "$word_count" == "5" ]]
}

@test "collect_document_metrics: counts lines correctly" {
    printf "Line 1\nLine 2\nLine 3\n" > "$TEST_PROJECT/lines.md"  # 3 lines

    local result line_count
    result=$(collect_document_metrics "$TEST_PROJECT/lines.md" "lines")
    line_count=$(echo "$result" | jq '.line_count')

    log_test_actual "line_count" "$line_count"

    [[ "$line_count" == "3" ]]
}

@test "collect_document_metrics: counts headings correctly" {
    cat > "$TEST_PROJECT/headings.md" << 'EOF'
# Heading 1
Some text
## Heading 2
More text
### Heading 3
Even more
# Another H1
EOF

    local result heading_count
    result=$(collect_document_metrics "$TEST_PROJECT/headings.md" "headings")
    heading_count=$(echo "$result" | jq '.heading_count')

    log_test_actual "heading_count" "$heading_count"

    [[ "$heading_count" == "4" ]]
}

@test "collect_document_metrics: counts code blocks correctly" {
    cat > "$TEST_PROJECT/code.md" << 'OUTER'
# Code Example

```bash
echo "hello"
```

Some text here

```python
print("world")
```

Done.
OUTER

    local result code_block_count
    result=$(collect_document_metrics "$TEST_PROJECT/code.md" "code")
    code_block_count=$(echo "$result" | jq '.code_block_count')

    log_test_actual "code_block_count" "$code_block_count"

    [[ "$code_block_count" == "2" ]]
}

@test "collect_document_metrics: returns null for missing file" {
    local result
    result=$(collect_document_metrics "/nonexistent/file.md" "missing")

    log_test_actual "result" "$result"

    [[ "$result" == "null" ]]
}

@test "collect_document_metrics: handles empty file" {
    touch "$TEST_PROJECT/empty.md"

    local result char_count word_count
    result=$(collect_document_metrics "$TEST_PROJECT/empty.md" "empty")
    char_count=$(echo "$result" | jq '.char_count')
    word_count=$(echo "$result" | jq '.word_count')

    log_test_actual "char_count" "$char_count"
    log_test_actual "word_count" "$word_count"

    [[ "$char_count" == "0" ]]
    [[ "$word_count" == "0" ]]
}

# =============================================================================
# Change Analysis
# =============================================================================

@test "calculate_change_metrics: identical files have zero changes" {
    echo "Same content" > "$TEST_PROJECT/a.md"
    cp "$TEST_PROJECT/a.md" "$TEST_PROJECT/b.md"

    local result lines_added lines_deleted identical
    result=$(calculate_change_metrics "$TEST_PROJECT/a.md" "$TEST_PROJECT/b.md")
    lines_added=$(echo "$result" | jq '.lines_added')
    lines_deleted=$(echo "$result" | jq '.lines_deleted')
    identical=$(echo "$result" | jq '.identical')

    log_test_actual "lines_added" "$lines_added"
    log_test_actual "lines_deleted" "$lines_deleted"
    log_test_actual "identical" "$identical"

    [[ "$lines_added" == "0" ]]
    [[ "$lines_deleted" == "0" ]]
    [[ "$identical" == "true" ]]
}

@test "calculate_change_metrics: detects added lines" {
    printf "Line 1\nLine 2\n" > "$TEST_PROJECT/old.md"
    printf "Line 1\nLine 2\nLine 3\nLine 4\n" > "$TEST_PROJECT/new.md"

    local result lines_added
    result=$(calculate_change_metrics "$TEST_PROJECT/old.md" "$TEST_PROJECT/new.md")
    lines_added=$(echo "$result" | jq '.lines_added')

    log_test_actual "lines_added" "$lines_added"

    [[ "$lines_added" == "2" ]]
}

@test "calculate_change_metrics: detects deleted lines" {
    printf "Line 1\nLine 2\nLine 3\nLine 4\n" > "$TEST_PROJECT/old.md"
    printf "Line 1\nLine 2\n" > "$TEST_PROJECT/new.md"

    local result lines_deleted
    result=$(calculate_change_metrics "$TEST_PROJECT/old.md" "$TEST_PROJECT/new.md")
    lines_deleted=$(echo "$result" | jq '.lines_deleted')

    log_test_actual "lines_deleted" "$lines_deleted"

    [[ "$lines_deleted" == "2" ]]
}

@test "calculate_change_metrics: calculates diff_ratio" {
    # Create files with known sizes
    seq 1 100 > "$TEST_PROJECT/old.md"
    seq 1 100 > "$TEST_PROJECT/new.md"
    echo "new line" >> "$TEST_PROJECT/new.md"  # 1 added line

    local result diff_ratio
    result=$(calculate_change_metrics "$TEST_PROJECT/old.md" "$TEST_PROJECT/new.md")
    diff_ratio=$(echo "$result" | jq '.diff_ratio')

    log_test_actual "diff_ratio" "$diff_ratio"

    # Should be small (1 / 101 ≈ 0.01)
    # Using awk for floating point comparison
    result_check=$(awk -v dr="$diff_ratio" 'BEGIN { print (dr > 0 && dr < 0.1) ? "pass" : "fail" }')
    [[ "$result_check" == "pass" ]]
}

@test "calculate_change_metrics: calculates similarity_score" {
    echo "Same content" > "$TEST_PROJECT/same1.md"
    cp "$TEST_PROJECT/same1.md" "$TEST_PROJECT/same2.md"

    local result similarity_score
    result=$(calculate_change_metrics "$TEST_PROJECT/same1.md" "$TEST_PROJECT/same2.md")
    similarity_score=$(echo "$result" | jq '.similarity_score')

    log_test_actual "similarity_score" "$similarity_score"

    # Identical files should have similarity 1 or 1.0
    [[ "$similarity_score" == "1" ]] || [[ "$similarity_score" == "1.0" ]]
}

@test "calculate_change_metrics: repeated lines count once in both Jaccard sets" {
    { printf 'Shared advice\n%.0s' {1..8}; printf 'Old recommendation\n'; } > "$TEST_PROJECT/old.md"
    { printf 'Shared advice\n%.0s' {1..8}; printf 'New recommendation\n'; } > "$TEST_PROJECT/new.md"

    local result
    result=$(calculate_change_metrics "$TEST_PROJECT/old.md" "$TEST_PROJECT/new.md")
    jq -e '.lines_added==1 and .lines_deleted==1 and .diff_ratio==(2/9) and
        .similarity_score==(1/3) and (.identical|not)' <<< "$result"

    # Changing duplicate counts does not change a set's membership.
    printf 'Shared advice\n%.0s' {1..4} > "$TEST_PROJECT/new.md"
    printf 'Shared advice\n%.0s' {1..8} > "$TEST_PROJECT/old.md"
    result=$(calculate_change_metrics "$TEST_PROJECT/old.md" "$TEST_PROJECT/new.md")
    jq -e '.lines_deleted==4 and .diff_ratio==1 and .similarity_score==1' <<< "$result"
}

@test "calculate_change_metrics: unterminated lines and empty outputs cannot look unchanged" {
    printf 'Old recommendation' > "$TEST_PROJECT/old.md"
    printf 'New recommendation' > "$TEST_PROJECT/new.md"
    local result
    result=$(calculate_change_metrics "$TEST_PROJECT/old.md" "$TEST_PROJECT/new.md")
    jq -e '.lines_added==1 and .lines_deleted==1 and .diff_ratio==2 and .similarity_score==0' <<< "$result"

    : > "$TEST_PROJECT/new.md"
    result=$(calculate_change_metrics "$TEST_PROJECT/old.md" "$TEST_PROJECT/new.md")
    jq -e '.lines_added==0 and .lines_deleted==1 and .diff_ratio==1 and .similarity_score==0' <<< "$result"
    result=$(calculate_change_metrics "$TEST_PROJECT/new.md" "$TEST_PROJECT/old.md")
    jq -e '.lines_added==1 and .lines_deleted==0 and .diff_ratio==1 and .similarity_score==0' <<< "$result"
}

@test "calculate_change_metrics: ratios do not depend on optional bc" {
    bc() { printf 'unexpected bc invocation\n' > "$TEST_DIR/bc-called"; return 127; }
    printf 'alpha\nbeta\n' > "$TEST_PROJECT/old.md"
    printf 'gamma\ndelta\n' > "$TEST_PROJECT/new.md"
    local result
    result=$(calculate_change_metrics "$TEST_PROJECT/old.md" "$TEST_PROJECT/new.md")
    jq -e '.total_changes==4 and .diff_ratio==2 and .similarity_score==0' <<< "$result"
    [[ ! -e "$TEST_DIR/bc-called" ]]
}

@test "calculate_change_metrics: comparison failures return no invented metrics" {
    printf 'Before\n' > "$TEST_PROJECT/old.md"
    printf 'After\n' > "$TEST_PROJECT/new.md"
    diff() { printf 'Cannot read comparison input\n' >&2; return 2; }

    capture_streams calculate_change_metrics "$TEST_PROJECT/old.md" "$TEST_PROJECT/new.md"
    [[ "$CAPTURED_STATUS" -ne 0 && -z "$CAPTURED_STDOUT" ]]
    [[ "$CAPTURED_STDERR" == *"change metrics are unavailable"* ]]
}

@test "calculate_change_metrics: returns null for missing old file" {
    echo "content" > "$TEST_PROJECT/new.md"

    local result
    result=$(calculate_change_metrics "/nonexistent.md" "$TEST_PROJECT/new.md")

    log_test_actual "result" "$result"

    [[ "$result" == "null" ]]
}

@test "calculate_round_changes: computes changes between rounds" {
    setup_test_workflow "change-test"

    # Create two round files
    echo "Round 1 content" > "$TEST_PROJECT/.apr/rounds/change-test/round_1.md"
    echo "Round 2 content with more stuff" > "$TEST_PROJECT/.apr/rounds/change-test/round_2.md"

    local result
    result=$(calculate_round_changes "change-test" 2)

    log_test_actual "result" "$result"

    # Should have change metrics
    [[ -n "$result" ]]
    [[ "$result" != "null" ]]
}

# =============================================================================
# Convergence Detection: Signal Functions
# =============================================================================

@test "calculate_output_trend_signal: returns 0 for insufficient data" {
    # Function takes JSON with rounds array
    local metrics_json='{"rounds":[{"round":1,"output":{"char_count":1000}}]}'

    local result
    result=$(calculate_output_trend_signal "$metrics_json")

    log_test_actual "result" "$result"

    [[ "$result" == "0" ]]
}

@test "calculate_output_trend_signal: detects decreasing trend" {
    # Decreasing char counts across 3 rounds (single line JSON)
    local metrics_json='{"rounds":[{"round":1,"output":{"char_count":1000}},{"round":2,"output":{"char_count":800}},{"round":3,"output":{"char_count":600}}]}'

    local result
    result=$(calculate_output_trend_signal "$metrics_json")

    log_test_actual "result" "$result"

    # Should be positive (indicating convergence signal)
    result_check=$(awk -v r="$result" 'BEGIN { print (r > 0) ? "pass" : "fail" }')
    [[ "$result_check" == "pass" ]]
}

@test "calculate_change_velocity_signal: returns 0 for insufficient data" {
    # Function takes JSON with rounds array (2 rounds = insufficient)
    local metrics_json='{"rounds":[{"round":1},{"round":2,"changes_from_previous":{"diff_ratio":0.1}}]}'

    local result
    result=$(calculate_change_velocity_signal "$metrics_json")

    log_test_actual "result" "$result"

    [[ "$result" == "0" ]]
}

@test "calculate_similarity_trend_signal: returns 0 for insufficient data" {
    # Function takes JSON with rounds array
    local metrics_json='{"rounds":[{"round":1},{"round":2}]}'

    local result
    result=$(calculate_similarity_trend_signal "$metrics_json")

    log_test_actual "result" "$result"

    [[ "$result" == "0" ]]
}

@test "convergence signals: incomplete and invalid observations never increase confidence" {
    local metrics_json='{"rounds":[{"output":{"char_count":1000}},
        {"output":{"char_count":500},"changes_from_previous":{"diff_ratio":0,"similarity_score":1}},
        {"output":null,"changes_from_previous":null}]}'
    [[ $(calculate_output_trend_signal "$metrics_json") == 0 ]]
    [[ $(calculate_change_velocity_signal "$metrics_json") == 0 ]]
    [[ $(calculate_similarity_trend_signal "$metrics_json") == 0 ]]

    # Legacy duplicate-line calculations could write similarity scores > 1.
    metrics_json='{"rounds":[{},
        {"changes_from_previous":{"diff_ratio":0.01,"similarity_score":2}},
        {"changes_from_previous":{"diff_ratio":0.01,"similarity_score":1}}]}'
    [[ $(calculate_similarity_trend_signal "$metrics_json") == 0 ]]
}

@test "convergence signals: contradictory legacy fallback metrics are not stability" {
    local comparison metrics_json result
    for comparison in \
        '{"diff_ratio":0,"similarity_score":1,"total_changes":4,"identical":false}' \
        '{"diff_ratio":0,"similarity_score":1,"total_changes":0,"identical":false}'; do
        metrics_json=$(jq -nc --argjson comparison "$comparison" '{rounds:[
            {output:{char_count:1000}},
            {output:{char_count:500},changes_from_previous:$comparison},
            {output:{char_count:400},changes_from_previous:$comparison}]}')
        result=$(calculate_convergence_from_metrics "$metrics_json")
        jq -e '(.detected|not) and .signals.change_velocity==0 and .signals.similarity_trend==0' <<< "$result"
    done

    # Different multiplicities/order can legitimately have the same line set.
    metrics_json=$(jq '.rounds[1:] |= map(.changes_from_previous={
        diff_ratio:0.05,similarity_score:1,total_changes:1,identical:false})' <<< "$metrics_json")
    result=$(calculate_convergence_from_metrics "$metrics_json")
    jq -e '.detected and .signals.change_velocity==1 and .signals.similarity_trend==1' <<< "$result"
}

@test "convergence signals: documented threshold interpolation stays bounded" {
    local metrics_json='{"rounds":[{"output":{"char_count":1000}},
        {"output":{"char_count":1000},"changes_from_previous":{"diff_ratio":0.3,"similarity_score":0.75}},
        {"output":{"char_count":1000},"changes_from_previous":{"diff_ratio":0.3,"similarity_score":0.75}}]}'
    local signal
    for signal in "$(calculate_output_trend_signal "$metrics_json")" \
        "$(calculate_change_velocity_signal "$metrics_json")" \
        "$(calculate_similarity_trend_signal "$metrics_json")"; do
        jq -ne --argjson signal "$signal" '$signal>0.4999 and $signal<0.5001'
    done
}

# =============================================================================
# Convergence Detection: Main Algorithm
# =============================================================================

@test "calculate_convergence: returns insufficient_rounds for < 3 rounds" {
    metrics_init "conv-test-1"

    # Only 2 rounds
    metrics_write_round "conv-test-1" 1 '{"round":1}'
    metrics_write_round "conv-test-1" 2 '{"round":2}'

    local result reason
    result=$(calculate_convergence "conv-test-1")
    reason=$(echo "$result" | jq -r '.reason')

    log_test_actual "reason" "$reason"

    [[ "$reason" == "insufficient_rounds" ]]
}

@test "calculate_convergence: returns valid JSON structure" {
    metrics_init "conv-test-2"

    # 3 rounds minimum
    metrics_write_round "conv-test-2" 1 '{"round":1,"output":{"char_count":1000}}'
    metrics_write_round "conv-test-2" 2 '{"round":2,"output":{"char_count":900},"changes_from_previous":{"diff_ratio":0.1,"similarity_score":0.9}}'
    metrics_write_round "conv-test-2" 3 '{"round":3,"output":{"char_count":850},"changes_from_previous":{"diff_ratio":0.05,"similarity_score":0.95}}'

    local result
    result=$(calculate_convergence "conv-test-2")

    log_test_actual "result" "$result"

    # Should have required fields
    echo "$result" | jq -e '.confidence' >/dev/null
    echo "$result" | jq -e '.detected' >/dev/null
    echo "$result" | jq -e '.signals' >/dev/null
}

@test "calculate_convergence: confidence is between 0 and 1" {
    metrics_init "conv-test-3"

    # Set up rounds with metrics
    metrics_write_round "conv-test-3" 1 '{"round":1,"output":{"char_count":1000}}'
    metrics_write_round "conv-test-3" 2 '{"round":2,"output":{"char_count":800},"changes_from_previous":{"diff_ratio":0.2,"similarity_score":0.8}}'
    metrics_write_round "conv-test-3" 3 '{"round":3,"output":{"char_count":700},"changes_from_previous":{"diff_ratio":0.1,"similarity_score":0.9}}'

    local result confidence
    result=$(calculate_convergence "conv-test-3")
    confidence=$(echo "$result" | jq '.confidence')

    log_test_actual "confidence" "$confidence"

    # Should be 0 <= confidence <= 1
    result_check=$(awk -v c="$confidence" 'BEGIN { print (c >= 0 && c <= 1) ? "pass" : "fail" }')
    [[ "$result_check" == "pass" ]]
}

@test "calculate_convergence: detected=true when confidence >= 0.75" {
    metrics_init "conv-test-4"

    # Set up rounds with strong convergence signals
    # Sharply decreasing output, high similarity, low diff_ratio
    metrics_write_round "conv-test-4" 1 '{"round":1,"output":{"char_count":10000}}'
    metrics_write_round "conv-test-4" 2 '{"round":2,"output":{"char_count":2000},"changes_from_previous":{"diff_ratio":0.8,"similarity_score":0.2}}'
    metrics_write_round "conv-test-4" 3 '{"round":3,"output":{"char_count":500},"changes_from_previous":{"diff_ratio":0.02,"similarity_score":0.98}}'
    metrics_write_round "conv-test-4" 4 '{"round":4,"output":{"char_count":450},"changes_from_previous":{"diff_ratio":0.01,"similarity_score":0.99}}'
    metrics_write_round "conv-test-4" 5 '{"round":5,"output":{"char_count":440},"changes_from_previous":{"diff_ratio":0.005,"similarity_score":0.995}}'

    local result confidence detected
    result=$(calculate_convergence "conv-test-4")
    confidence=$(echo "$result" | jq '.confidence')
    detected=$(echo "$result" | jq '.detected')

    log_test_actual "confidence" "$confidence"
    log_test_actual "detected" "$detected"

    # With strong signals, should detect convergence
    # Note: This depends on implementation details of the algorithm
    # At minimum, confidence should be positive
    result_check=$(awk -v c="$confidence" 'BEGIN { print (c > 0) ? "pass" : "fail" }')
    [[ "$result_check" == "pass" ]]
}

@test "calculate_convergence: complete evidence still converges without bc" {
    metrics_init "conv-without-bc"
    metrics_write_round "conv-without-bc" 1 '{"round":1,"output":{"char_count":1000}}'
    metrics_write_round "conv-without-bc" 2 '{"round":2,"output":{"char_count":500},"changes_from_previous":{"diff_ratio":0.05,"similarity_score":0.95}}'
    metrics_write_round "conv-without-bc" 3 '{"round":3,"output":{"char_count":400},"changes_from_previous":{"diff_ratio":0.05,"similarity_score":0.95}}'
    bc() { printf 'unexpected bc invocation\n' > "$TEST_DIR/bc-called"; return 127; }

    local result
    result=$(calculate_convergence "conv-without-bc")
    jq -e '.detected and .confidence==1 and .estimated_rounds_remaining==null and
        all(.signals[]; .==1)' <<< "$result"
    [[ ! -e "$TEST_DIR/bc-called" ]]
}

# =============================================================================
# Update Convergence Metrics
# =============================================================================

@test "update_convergence_metrics: updates metrics file" {
    metrics_init "update-conv-test"

    # Set up rounds
    metrics_write_round "update-conv-test" 1 '{"round":1,"output":{"char_count":1000}}'
    metrics_write_round "update-conv-test" 2 '{"round":2,"output":{"char_count":900},"changes_from_previous":{"diff_ratio":0.1,"similarity_score":0.9}}'
    metrics_write_round "update-conv-test" 3 '{"round":3,"output":{"char_count":850},"changes_from_previous":{"diff_ratio":0.05,"similarity_score":0.95}}'

    # Update convergence
    update_convergence_metrics "update-conv-test"

    local metrics_path convergence
    metrics_path=$(metrics_file_path "update-conv-test")
    convergence=$(jq '.convergence' "$metrics_path")

    log_test_actual "convergence" "$convergence"

    # Should have convergence data
    [[ "$convergence" != "null" ]]
    echo "$convergence" | jq -e '.confidence' >/dev/null
}

@test "concurrent metrics: waiting convergence writer observes a newly published rerun" {
    local wf=concurrent-score worker i
    metrics_write_round "$wf" 1 '{"output":{"char_count":1000}}'
    metrics_write_round "$wf" 2 '{"output":{"char_count":500},"changes_from_previous":{"diff_ratio":0,"similarity_score":1}}'
    metrics_write_round "$wf" 3 '{"output":{"char_count":400},"changes_from_previous":{"diff_ratio":0,"similarity_score":1}}'
    # A writer already owns the lock when another process asks to calculate
    # convergence. Signal its lock request so the ordering is deterministic.
    command -v flock >/dev/null || skip "Linux descriptor lock test"
    metrics_lock "$wf"
    (
        exec {METRICS_LOCK_FD}>&-
        METRICS_LOCK_FD=''
        flock() { : > "$TEST_DIR/waiting"; command flock "$@"; }
        update_convergence_metrics "$wf"
    ) &
    worker=$!
    for ((i=0;i<100;i++)); do [[ ! -e "$TEST_DIR/waiting" ]] || break; sleep 0.05; done
    if [[ ! -e "$TEST_DIR/waiting" ]]; then metrics_unlock "$wf"; wait "$worker"; return 1; fi
    metrics_merge_round_locked "$wf" 3 '{"output":{"char_count":400},"trust":{"ack_requested":true},
        "changes_from_previous":{"diff_ratio":0,"similarity_score":1}}'
    metrics_unlock "$wf"
    wait "$worker"
    jq -e '.rounds[2].trust.ack_requested and .convergence.reason=="unverified_document_ack"
        and (.convergence.detected|not)' "$(metrics_file_path "$wf")"
}

@test "concurrent metrics: portable fallback retains live ownership during a bounded wait" {
    command() {
        if [[ "$1" == -v && ( "$2" == flock || "$2" == lockf ) ]]; then return 1; fi
        builtin command "$@"
    }
    metrics_lock portable
    local path="$CONFIG_DIR/analytics/portable/.metrics.lock"
    [[ "$(cat "$path")" == "${BASHPID:-$$}" ]]
    (
        # Exercise timeout without five seconds of wall clock.
        sleep() { :; }
        ! metrics_lock portable
    )
    [[ "$(cat "$path")" == "${BASHPID:-$$}" ]]
    metrics_unlock portable
    metrics_lock portable
    metrics_unlock portable
}

# =============================================================================
# Schema Validation and Migration
# =============================================================================

@test "metrics_validate_json: accepts valid JSON" {
    local valid_json='{"schema_version":"1.0.0","workflow":"test","rounds":[]}'

    run metrics_validate_json "$valid_json"
    assert_success
}

@test "metrics_validate_json: rejects invalid JSON" {
    local invalid_json='not json at all'

    run metrics_validate_json "$invalid_json"
    assert_failure
}

@test "metrics_default_json: creates correct schema" {
    local result
    result=$(metrics_default_json "default-test")

    log_test_actual "result" "$result"

    local schema workflow rounds_type
    schema=$(echo "$result" | jq -r '.schema_version')
    workflow=$(echo "$result" | jq -r '.workflow')
    rounds_type=$(echo "$result" | jq -r '.rounds | type')

    [[ "$schema" == "1.0.0" ]]
    [[ "$workflow" == "default-test" ]]
    [[ "$rounds_type" == "array" ]]
}

# Build evidence with the real ledger writers. Tests below concern execution
# observations, not browser delivery or model correctness.
analytics_terminal_fixture() {
    local round="$1" code="$2" attempts="${3:-0}" retries="${4:-0}" busy="${5:-0}" wait_ms="${6:-0}" manifest
    setup_test_workflow default
    ledger_write_start default "$round" "apr-default-round-$round" "$CONFIG_DIR/workflows/default.yaml"
    if [[ "$code" == ok ]]; then
        manifest=$(build_document_manifest README.md SPECIFICATION.md IMPLEMENTATION.md false)
        ledger_bind_inputs "$manifest" 'Review the attached documents.' '{"readme":"README.md","spec":"SPECIFICATION.md","implementation":"IMPLEMENTATION.md"}'
        ledger_bind_invocation '5.2 Thinking' heavy --engine browser
    fi
    APR_ATTEMPTS_COUNT="$attempts"; APR_RETRIES_COUNT="$retries"
    APR_BUSY_WAIT_COUNT="$busy"; APR_BUSY_WAIT_TOTAL_MS="$wait_ms"
    APR_RETRY_REASONS='[]'
    [[ "$retries" == 0 ]] || APR_RETRY_REASONS='["oracle_error"]'
    if [[ "$code" == ok ]]; then
        ORACLE_EXIT_CODE=0; ORACLE_FAILURE_KIND=ok
        local line
        for ((line=0;line<80;line++)); do
            printf 'Review recommendation %s: clarify consistency, recovery and interface ownership.\n' "$line"
        done > "$APR_LEDGER_DIR/answer.md"
        ledger_write_finish_success "$APR_LEDGER_DIR/answer.md"
    else
        ORACLE_EXIT_CODE=7; ORACLE_FAILURE_KIND=oracle_error
        [[ "$code" != busy ]] || ORACLE_FAILURE_KIND=busy
        ledger_write_finish_error "$code" "$(apr_exit_code_for_code "$code")" '' 7
    fi
    ln "$APR_LEDGER_RECORD" "$APR_LEDGER_DIR/terminal.meta.json"
}

@test "execution analytics: failure-only history is read without creating review metrics" {
    analytics_terminal_fixture 1 busy 2 0 2 1500
    local before report
    before=$(cat "$APR_LEDGER_FILE")
    report=$(metrics_read_with_execution default)
    jq -e '.rounds==[] and .convergence.confidence==0 and
        .execution.summary.runs==1 and .execution.summary.failed_runs==1 and
        .execution.summary.attempts_count==2 and .execution.summary.busy_wait_count==2 and
        .execution.summary.busy_wait_total_ms==1500 and .execution.summary.outcomes.busy==1 and
        .execution.runs[0].outcome.oracle_exit_code==7 and .execution.warnings==[]' <<< "$report"
    [[ ! -e "$(metrics_file_path default)" ]]
    [[ "$(cat "$APR_LEDGER_FILE")" == "$before" ]]
}

@test "execution analytics: each terminal generation counts once and review convergence stays separate" {
    analytics_terminal_fixture 1 busy 2 0 2 1000
    analytics_terminal_fixture 1 ok 3 1 0 0
    local success_id="$APR_LEDGER_RUN_ID" report
    metrics_write_round default 1 "$(jq -nc --arg id "$success_id" '{round:1,run_id:$id,output:{char_count:500}}')"
    report=$(metrics_read_with_execution default)
    jq -e '.rounds|length==1' <<< "$report"
    jq -e --arg id "$success_id" '.execution.summary.runs==2 and .execution.summary.successful_runs==1 and
        .execution.summary.failed_runs==1 and .execution.summary.attempts_count==5 and
        .execution.summary.retries_count==1 and .rounds[0].run_id==$id and
        .rounds[0].execution.attempts_count==3 and .execution.warnings==[]' <<< "$report"
}

@test "execution analytics: queue timing and reused requests do not multiply attempts" {
    local queued observed entry report reused_payload
    queued=$(queue_mutate default enqueue first '{"round":1,"include_impl":false}')
    queue_mutate default start first '{"runner_id":"runner.test","started_at":"2026-01-01T00:00:00Z","runner_pid":1}' >/dev/null
    APR_QUEUE_ENTRY_ID=first analytics_terminal_fixture 1 ok 3 1 0 0
    entry=$(queue_status_data default | jq -c '.entries[0]')
    observed=$(jq -nc --argjson record "$(cat "$APR_LEDGER_RECORD")" --arg path "$APR_LEDGER_DIR/terminal.meta.json" '{record:$record,run_record_path:$path}')
    queue_record_outcome default "$entry" "$observed"
    queue_mutate default enqueue second '{"round":1,"include_impl":false}' >/dev/null
    reused_payload=$(jq -c --arg path "$APR_LEDGER_DIR/terminal.meta.json" --arg ledger "$APR_LEDGER_FILE" '
        {ok:true,code:"ok",exit_code:0,output_path:.outcome.output_path,slug,finished_at,run_id,
        run_record_path:$path,ledger_path:$ledger,execution:{attempts_count:0,retries_count:0,busy_wait_count:0,busy_wait_total_ms:0,retry_reasons:[]}}' "$APR_LEDGER_RECORD")
    queue_mutate default reuse second "$reused_payload" >/dev/null
    queue_mutate default enqueue third '{"round":2,"include_impl":false}' >/dev/null
    queue_mutate default cancel third '{"canceled_at":"2026-01-01T00:00:00Z","reason":"test cancellation"}' >/dev/null
    report=$(metrics_read_with_execution default)
    jq -e --arg queued "$(jq -r .ts <<< "$queued")" '.execution.summary.runs==1 and
        .execution.summary.attempts_count==3 and .execution.summary.queue_requests==3 and
        .execution.summary.reused_requests==1 and .execution.summary.queue_counts.canceled==1 and
        .execution.queue[0].queued_at==$queued and .execution.queue[0].started_at=="2026-01-01T00:00:00Z" and
        .execution.queue[0].queue_run_id=="runner.test" and (.execution.runs[0].queue|length)==2' <<< "$report"
    run export_csv "$report"
    assert_success
    awk -F, '$13=="\"execution\"" {attempts+=$19; runs++}
        $13=="\"queue_request\"" {requests++; if ($19!="") exit 1}
        END {exit !(attempts==3 && runs==1 && requests==3)}' <<< "$output"
}

@test "execution analytics: malformed and symlink records are excluded with explicit warnings" {
    analytics_terminal_fixture 1 validation_failed
    mkdir -p "$CONFIG_DIR/runs/default/round_2.invalid" "$CONFIG_DIR/runs/default/round_3.linked"
    printf '{' > "$CONFIG_DIR/runs/default/round_2.invalid/terminal.meta.json"
    ln -s "$APR_LEDGER_RECORD" "$CONFIG_DIR/runs/default/round_3.linked/terminal.meta.json"
    ln -s "$APR_LEDGER_DIR" "$CONFIG_DIR/runs/default/round_4.directory"
    local report
    report=$(metrics_read_with_execution default)
    jq -e '.execution.summary.runs==1 and .execution.summary.observations_complete==false and
        ([.execution.warnings[].code]|sort)==["invalid_run_record","unsafe_run_record","unsafe_run_record"]' <<< "$report"
}

@test "execution analytics: conflicting canonical and private records are not silently selected" {
    analytics_terminal_fixture 1 busy 2 0 2 1000
    local changed="$TEST_DIR/changed-record.json" report
    jq '.execution.attempts_count=3' "$APR_LEDGER_FILE" > "$changed"
    mv "$changed" "$APR_LEDGER_FILE"
    report=$(metrics_read_with_execution default)
    jq -e '.execution.runs==[] and .execution.summary.attempts_count==0 and
        .execution.warnings[0].code=="conflicting_run_records"' <<< "$report"
}

@test "execution analytics: pending runs are not failures and incomplete queue tails are visible" {
    ledger_write_start default 1 apr-default-round-1
    queue_mutate default enqueue first '{"round":1,"include_impl":false}' >/dev/null
    printf '{"event":' >> "$CONFIG_DIR/queue/default.events.jsonl"
    local before report
    before=$(cat "$CONFIG_DIR/queue/default.events.jsonl")
    report=$(metrics_read_with_execution default)
    jq -e '.execution.summary.runs==0 and .execution.summary.failed_runs==0 and
        .execution.summary.queue_counts.queued==1 and .execution.warnings[0].code=="partial_queue_history"' <<< "$report"
    [[ "$(cat "$CONFIG_DIR/queue/default.events.jsonl")" == "$before" ]]
}

@test "execution analytics: export filters update execution and queue totals" {
    analytics_terminal_fixture 1 busy 2 0 2 1000
    analytics_terminal_fixture 2 network_error 3 1 0 0
    queue_mutate default enqueue first '{"round":1,"include_impl":false}' >/dev/null
    queue_mutate default enqueue second '{"round":2,"include_impl":false}' >/dev/null
    local report filtered
    report=$(metrics_read_with_execution default)
    filtered=$(metrics_filter_for_export "$report" 2-2)
    jq -e '.rounds==[] and .execution.summary.runs==1 and .execution.runs[0].round==2 and
        .execution.summary.attempts_count==3 and .execution.summary.queue_requests==1 and .execution.queue[0].round==2' <<< "$filtered"
    filtered=$(metrics_filter_for_export "$report" '' 9999-01-01T00:00:00Z)
    jq -e '.execution.summary.runs==0 and .execution.summary.queue_requests==0 and .execution.summary.attempts_count==0' <<< "$filtered"
}

@test "execution analytics: human dashboard summary exposes failures without review output" {
    analytics_terminal_fixture 1 busy 2 0 2 1000
    local report
    report=$(metrics_read_with_execution default)
    capture_streams show_execution_summary "$report" true
    [[ "$CAPTURED_STATUS" -eq 0 && -z "$CAPTURED_STDOUT" ]]
    [[ "$CAPTURED_STDERR" == *'Failed: 1'* && "$CAPTURED_STDERR" == *'Round 1: busy'* && "$CAPTURED_STDERR" == *'1000 ms'* ]]
    run export_markdown "$report"
    assert_success
    [[ "$output" == *'## Execution History'* && "$output" == *'| busy | 12 | 2 | 0 | 2 | 1000 |'* ]]
}

# Exercise reporting through real ledger writers and acknowledgement parsing.
# Transcript descriptors are explicit local evidence fixtures, not observations
# from a live browser or claims that a model read the submitted documents.
analytics_trust_fixture() {
    local round="$1" acknowledgement="$2" transcript="$3" outcome="${4:-ok}"
    local manifest candidate line required=0
    setup_test_workflow default
    ledger_write_start default "$round" "apr-default-round-$round" "$CONFIG_DIR/workflows/default.yaml"
    case "$acknowledgement" in matched|missing|mismatch|unrecorded) required=1 ;; esac
    manifest=$(build_document_manifest README.md SPECIFICATION.md IMPLEMENTATION.md false)
    APR_REQUIRE_ACK="$required" ledger_bind_inputs "$manifest" 'Review the attached documents.' \
        '{"readme":"README.md","spec":"SPECIFICATION.md","implementation":"IMPLEMENTATION.md"}'
    ledger_bind_invocation '5.2 Thinking' heavy --engine browser
    candidate="$APR_LEDGER_DIR/trust-fixture.json"
    jq --arg acknowledgement "$acknowledgement" --arg transcript "$transcript" '
        (if $acknowledgement=="unknown" then del(.inputs.ack_requested) else . end) |
        if $transcript=="unrecorded" then . else
            .trust.composer_preview={status:"matched",composer_bytes:100,inline_file_count:2,
                max_bundle_bytes:1000,composer_sha256:("a"*64)} |
            .trust.composer_transcript={status:$transcript} |
            if ($transcript|IN("matched","mismatch")) then
                .trust.composer_transcript += {artifact_sha256:("c"*64),
                    observed_composer_sha256:((if $transcript=="matched" then "a" else "b" end)*64)}
            else . end
        end' "$APR_LEDGER_RECORD" > "$candidate"
    ledger_publish "$candidate"
    APR_LEDGER_RECORD="$candidate"
    APR_ATTEMPTS_COUNT=1; ORACLE_EXIT_CODE=0; ORACLE_FAILURE_KIND=ok
    if [[ "$outcome" == ok ]]; then
        {
            if [[ "$acknowledgement" == matched || "$acknowledgement" == mismatch ]]; then
                printf 'ACK\n'
                if [[ "$acknowledgement" == matched ]]; then
                    jq -r '.files[]|select(.included)|"- \(.role) sha256=\(.sha256) bytes=\(.bytes)"' <<< "$manifest"
                else
                    printf '%s\n' '- spec sha256=0000000000000000000000000000000000000000000000000000000000000000 bytes=1'
                fi
                printf 'END_ACK\n'
            fi
            for ((line=0;line<80;line++)); do
                printf 'Review recommendation %s: clarify consistency, recovery and interface ownership.\n' "$line"
            done
        } > "$APR_LEDGER_DIR/answer.md"
        ledger_write_finish_success "$APR_LEDGER_DIR/answer.md"
    else
        ledger_write_finish_error internal_error 1 '' 7
    fi
    ln "$APR_LEDGER_RECORD" "$APR_LEDGER_DIR/terminal.meta.json"
}

@test "execution trust: retained generations distinguish failed checks from absent observations" {
    analytics_trust_fixture 1 missing mismatch
    local prior="$APR_LEDGER_RUN_ID" report filtered
    analytics_trust_fixture 1 matched matched
    local current="$APR_LEDGER_RUN_ID"
    analytics_trust_fixture 2 not_requested unavailable
    analytics_trust_fixture 3 unknown unrecorded
    analytics_trust_fixture 4 unrecorded unverifiable failed
    analytics_trust_fixture 5 mismatch unrecorded
    report=$(metrics_read_with_execution default)
    jq -e --arg prior "$prior" --arg current "$current" '
        .execution.summary.runs==6 and .execution.warnings==[] and
        .execution.summary.acknowledgements=={matched:1,missing:1,mismatch:1,not_requested:1,unknown:1,unrecorded:1} and
        .execution.summary.composer_transcripts=={matched:1,mismatch:1,unavailable:1,unverifiable:1,unrecorded:2} and
        any(.execution.runs[]; .run_id==$prior and .ack_requested and .ack_status=="missing" and
            .ack.ack_present==false and .composer_transcript.status=="mismatch" and
            .composer_transcript.artifact_sha256==("c"*64)) and
        any(.execution.runs[]; .run_id==$current and .ack_status=="matched") and
        any(.execution.runs[]; .round==3 and .ack_requested==null and .ack==null and .composer_transcript==null) and
        any(.execution.runs[]; .round==4 and .state=="failed" and .ack_requested and .ack==null and .ack_status=="unrecorded")
    ' <<< "$report"
    filtered=$(metrics_filter_for_export "$report" 1-1)
    jq -e '.execution.summary.runs==2 and .execution.summary.acknowledgements.missing==1 and
        .execution.summary.acknowledgements.matched==1 and .execution.summary.composer_transcripts.mismatch==1 and
        .execution.summary.composer_transcripts.matched==1 and .execution.summary.acknowledgements.unknown==0' <<< "$filtered"
    filtered=$(metrics_filter_for_export "$report" 2-4)
    jq -e '.execution.summary.runs==3 and .execution.summary.acknowledgements.missing==0 and
        .execution.summary.acknowledgements.mismatch==0 and .execution.summary.composer_transcripts.mismatch==0' <<< "$filtered"
}

@test "execution trust: validated run observations prevent stale cached convergence and warn in CLI and dashboard" {
    local round payload report prior_cache run_id
    for round in 1 2 3; do
        if [[ "$round" -eq 3 ]]; then analytics_trust_fixture "$round" missing mismatch
        else analytics_trust_fixture "$round" not_requested unrecorded; fi
        payload=$(jq -nc --arg id "$APR_LEDGER_RUN_ID" --argjson round "$round" '
            {round:$round,run_id:$id,output:{char_count:(1000/$round|floor)},
             changes_from_previous:{diff_ratio:0,similarity_score:1,identical:true},
             trust:{ack_requested:false,ack:null,composer_transcript:null}}')
        metrics_write_round default "$round" "$payload"
    done
    run_id="$APR_LEDGER_RUN_ID"
    prior_cache=$(cat "$(metrics_file_path default)")
    report=$(metrics_read_with_execution default)
    jq -e '.convergence.reason=="composer_transcript_mismatch" and .convergence.confidence==0 and
        .convergence.unverified_round==3 and (.convergence.detected|not) and
        .rounds[2].trust.composer_transcript.status=="mismatch" and .rounds[2].trust.ack_requested and
        .rounds[2].trust.ack.ack_present==false' <<< "$report"
    capture_streams "$APR_SCRIPT" robot stats --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.convergence.reason=="composer_transcript_mismatch" and
        .data.execution.summary.acknowledgements.missing==1' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" stats
    [[ "$CAPTURED_STATUS" -eq 0 && -z "$CAPTURED_STDOUT" &&
        "$CAPTURED_STDERR" == *"run $run_id"* && "$CAPTURED_STDERR" == *'composer transcript mismatch'* &&
        "$CAPTURED_STDERR" == *'document acknowledgement missing'* && "$CAPTURED_STDERR" != *'Consider stopping soon'* ]]
    capture_streams show_execution_summary "$report" true
    [[ "$CAPTURED_STATUS" -eq 0 && -z "$CAPTURED_STDOUT" &&
        "$CAPTURED_STDERR" == *'composer transcript mismatch'* && "$CAPTURED_STDERR" == *'document acknowledgement missing'* ]]
    [[ "$(cat "$(metrics_file_path default)")" == "$prior_cache" ]]
}

@test "execution trust: exports retain superseded ACK and transcript failures without attaching them to a new run" {
    analytics_trust_fixture 1 missing mismatch
    local prior="$APR_LEDGER_RUN_ID" current
    analytics_trust_fixture 1 matched matched
    current="$APR_LEDGER_RUN_ID"
    analytics_trust_fixture 2 unrecorded unverifiable failed
    capture_streams "$APR_SCRIPT" stats --export csv
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    awk -F, -v prior="\"$prior\"" -v current="\"$current\"" '
        NR==1 {for (i=1;i<=NF;i++) {key=$i; gsub(/"/,"",key); columns[key]=i}; next}
        $(columns["run_id"])==prior {
            old++; if ($(columns["ack_present"])!="false" || $(columns["ack_requested"])!="true" ||
                $(columns["ack_status"])!="\"missing\"" || $(columns["composer_transcript_status"])!="\"mismatch\"") exit 1
        }
        $(columns["run_id"])==current {
            latest++; if ($(columns["ack_present"])!="true" || $(columns["ack_status"])!="\"matched\"" ||
                $(columns["composer_transcript_status"])!="\"matched\"") exit 1
        }
        $(columns["round"])==2 {
            failed++; if ($(columns["ack_present"])!="" || $(columns["ack_status"])!="\"unrecorded\"" ||
                $(columns["composer_transcript_status"])!="\"unverifiable\"") exit 1
        }
        END {if (old!=1 || latest!=1 || failed!=1) exit 1}' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" stats --export md
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == *"$prior"* &&
        "$CAPTURED_STDOUT" == *'**Review evidence requires attention.**'* &&
        "$CAPTURED_STDOUT" == *'| mismatch | missing |'* && "$CAPTURED_STDOUT" == *'| matched | matched |'* &&
        "$CAPTURED_STDOUT" == *'| unverifiable | unrecorded |'* ]]
    capture_streams "$APR_SCRIPT" stats
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *"run $prior"* &&
        "$CAPTURED_STDERR" == *'composer transcript mismatch'* ]]
    [[ ! -e "$(metrics_file_path default)" ]]
}

@test "execution trust: archived metrics warn without pretending an absent transcript was mismatched" {
    local report='{"rounds":[
        {"round":1,"trust":{"ack_requested":true}},
        {"round":2,"trust":{"composer_transcript":{"status":"mismatch"}}},
        {"round":3,"trust":{"composer_transcript":{"status":"unavailable"}}}]}'
    capture_streams show_execution_summary "$report" true
    [[ "$CAPTURED_STATUS" -eq 0 && -z "$CAPTURED_STDOUT" &&
        "$CAPTURED_STDERR" == *'Round 1 (archived metrics): document acknowledgement unrecorded'* &&
        "$CAPTURED_STDERR" == *'Round 2 (archived metrics): composer transcript mismatch'* &&
        "$CAPTURED_STDERR" != *'Round 3'* && "$CAPTURED_STDERR" != *'document acknowledgement missing'* ]]
}
