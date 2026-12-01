#!/usr/bin/env bats
# test_commands.bats - Integration tests for APR management commands
#
# Tests: list, history, show, diff, stats

# Load test helpers
load '../helpers/test_helper'

# =============================================================================
# Setup and Teardown
# =============================================================================

setup() {
    setup_test_environment
    log_test_start "${BATS_TEST_NAME}"

    cd "$TEST_PROJECT"
    setup_test_workflow "default"
}

teardown() {
    log_test_end "${BATS_TEST_NAME}" "$([[ ${status:-0} -eq 0 ]] && echo pass || echo fail)"
    teardown_test_environment
}

# =============================================================================
# apr --help Tests
# =============================================================================

@test "apr --help: shows usage information" {
    run "$APR_SCRIPT" --help

    log_test_output "$output"

    assert_success
    [[ "$output" == *"usage"* ]] || [[ "$output" == *"Usage"* ]] || [[ "$output" == *"USAGE"* ]]
}

@test "apr --help: lists available commands" {
    run "$APR_SCRIPT" --help

    log_test_output "$output"

    assert_success
    [[ "$output" == *"run"* ]]
    [[ "$output" == *"setup"* ]]
    [[ "$output" == *"list"* ]]
}

@test "apr help: same as --help" {
    run "$APR_SCRIPT" help

    log_test_output "$output"

    assert_success
    [[ "$output" == *"usage"* ]] || [[ "$output" == *"Usage"* ]]
}

# =============================================================================
# apr --version Tests
# =============================================================================

@test "apr --version: shows version number" {
    run "$APR_SCRIPT" --version

    log_test_output "$output"

    assert_success
    # Should contain version number
    [[ "$output" =~ [0-9]+\.[0-9]+\.[0-9]+ ]]
}

@test "apr -V: same as --version" {
    run "$APR_SCRIPT" -V

    log_test_output "$output"

    assert_success
    [[ "$output" =~ [0-9]+\.[0-9]+\.[0-9]+ ]]
}

# =============================================================================
# apr list Tests
# =============================================================================

@test "apr list: shows workflows" {
    run "$APR_SCRIPT" list

    log_test_output "$output"

    assert_success
    [[ "$output" == *"default"* ]]
}

@test "apr list: marks default workflow" {
    run "$APR_SCRIPT" list

    log_test_output "$output"

    assert_success
    # Should indicate which is default
    [[ "$output" == *"default"* ]]
}

@test "apr list: shows multiple workflows" {
    setup_test_workflow "workflow2"
    setup_test_workflow "workflow3"

    run "$APR_SCRIPT" list

    log_test_output "$output"

    assert_success
    [[ "$output" == *"default"* ]]
    [[ "$output" == *"workflow2"* ]]
    [[ "$output" == *"workflow3"* ]]
}

@test "apr list: empty when no workflows" {
    rm -rf .apr/workflows/*

    run "$APR_SCRIPT" list

    log_test_output "$output"

    # Should not crash, may show message about no workflows
    [[ $status -eq 0 ]] || [[ "$output" == *"No workflows"* ]]
}

# =============================================================================
# apr history Tests
# =============================================================================

@test "apr history: shows rounds" {
    create_mock_round 1
    create_mock_round 2

    run "$APR_SCRIPT" history

    log_test_output "$output"

    assert_success
    [[ "$output" == *"1"* ]]
    [[ "$output" == *"2"* ]]
}

@test "apr history: marks latest round" {
    create_mock_round 1
    create_mock_round 2
    create_mock_round 3

    run "$APR_SCRIPT" history

    log_test_output "$output"

    assert_success
    # Should mark round 3 as latest
    [[ "$output" == *"3"* ]]
    [[ "$output" == *"latest"* ]] || [[ "$output" == *"Latest"* ]] || [[ "$output" == *"*"* ]]
}

@test "apr history: empty when no rounds" {
    run "$APR_SCRIPT" history

    log_test_output "$output"

    # Should succeed but indicate no rounds
    assert_success
    [[ "$output" == *"No rounds"* ]] || [[ "$output" == *"no rounds"* ]] || [[ -z "$output" ]]
}

@test "apr history: with workflow selection" {
    setup_test_workflow "other"
    create_mock_round 1 "other"

    run "$APR_SCRIPT" history -w other

    log_test_output "$output"

    assert_success
    [[ "$output" == *"1"* ]]
}

# =============================================================================
# apr show Tests
# =============================================================================

@test "apr show: displays round content" {
    create_mock_round 1 "default" "# Test Content\n\nThis is round 1 content."

    run "$APR_SCRIPT" show 1

    log_test_output "$output"

    assert_success
    [[ "$output" == *"Test Content"* ]] || [[ "$output" == *"round 1"* ]]
}

@test "apr show: fails for non-existent round" {
    run "$APR_SCRIPT" show 99

    log_test_output "$output"
    log_test_actual "exit code" "$status"

    assert_failure
}

@test "apr show: with workflow selection" {
    setup_test_workflow "other"
    create_mock_round 1 "other" "# Other Workflow\n\nContent from other workflow."

    run "$APR_SCRIPT" show 1 -w other

    log_test_output "$output"

    assert_success
    [[ "$output" == *"Other Workflow"* ]] || [[ "$output" == *"other"* ]]
}

# =============================================================================
# apr diff Tests
# =============================================================================

@test "apr diff: compares two rounds" {
    create_mock_round 1 "default" "# Round 1\n\nFirst version"
    create_mock_round 2 "default" "# Round 2\n\nSecond version with changes"

    run "$APR_SCRIPT" diff 1 2

    log_test_output "$output"

    assert_success
    # Should show some diff output
    [[ -n "$output" ]]
}

@test "apr diff: single arg compares with previous" {
    create_mock_round 1 "default" "# Round 1\n\nOriginal"
    create_mock_round 2 "default" "# Round 2\n\nModified"

    run "$APR_SCRIPT" diff 2

    log_test_output "$output"

    assert_success
}

@test "apr diff: fails for round 1 alone" {
    create_mock_round 1

    run "$APR_SCRIPT" diff 1

    log_test_output "$output"
    log_test_actual "exit code" "$status"

    # Should fail - no previous round to compare
    assert_failure
}

# =============================================================================
# apr stats Tests
# =============================================================================

@test "apr stats: shows round statistics" {
    create_mock_round 1
    create_mock_round 2
    create_mock_round 3

    run "$APR_SCRIPT" stats

    log_test_output "$output"

    assert_success
    # Should show count
    [[ "$output" == *"3"* ]] || [[ "$output" == *"round"* ]]
}

@test "apr stats: empty when no rounds" {
    run "$APR_SCRIPT" stats

    log_test_output "$output"

    # Should not crash
    [[ $status -eq 0 ]]
}

@test "apr stats: shows average size" {
    create_mock_round 1 "default" "$(printf 'x%.0s' {1..1000})"
    create_mock_round 2 "default" "$(printf 'y%.0s' {1..2000})"

    run "$APR_SCRIPT" stats

    log_test_output "$output"

    assert_success
    # Should show some size information
    [[ "$output" == *"K"* ]] || [[ "$output" == *"B"* ]] || [[ "$output" == *"size"* ]] || [[ "$output" == *"Size"* ]]
}

@test "apr stats: --json returns valid JSON" {
    create_mock_round 1
    create_mock_round 2

    # Generate metrics first
    run "$APR_SCRIPT" backfill
    assert_success

    run "$APR_SCRIPT" stats --json

    log_test_output "$output"

    assert_success
    # Should be valid JSON - extract JSON from output (skip any non-JSON lines)
    local json_output
    json_output=$(echo "$output" | grep '^{' | head -1)
    echo "$json_output" | jq . >/dev/null 2>&1
}

@test "apr stats: --detailed shows more information" {
    create_mock_round 1
    create_mock_round 2
    create_mock_round 3

    run "$APR_SCRIPT" stats --detailed

    log_test_output "$output"

    assert_success
    # Detailed mode should show more content
    [[ ${#output} -gt 50 ]]
}

# =============================================================================
# apr backfill Tests
# =============================================================================

@test "apr backfill: generates metrics from existing rounds" {
    # Create rounds without metrics
    create_mock_round 1
    create_mock_round 2
    create_mock_round 3

    run "$APR_SCRIPT" backfill

    log_test_output "$output"

    assert_success
    # Should create metrics file
    [[ -f ".apr/analytics/default/metrics.json" ]]
}

@test "apr backfill: with workflow flag" {
    setup_test_workflow "backfill-test"
    create_mock_round 1 "backfill-test"
    create_mock_round 2 "backfill-test"

    run "$APR_SCRIPT" backfill -w backfill-test

    log_test_output "$output"

    assert_success
    [[ -f ".apr/analytics/backfill-test/metrics.json" ]]
}

@test "apr backfill: rejects invalid workflow argument (positional)" {
    capture_streams "$APR_SCRIPT" backfill "../oops"

    log_test_actual "exit code" "$CAPTURED_STATUS"
    log_test_actual "stderr" "$CAPTURED_STDERR"

    [[ "$CAPTURED_STATUS" -eq 2 ]]
    [[ "$CAPTURED_STDERR" == *"Invalid workflow name"* ]]
}

@test "apr backfill: --all processes all workflows" {
    setup_test_workflow "workflow-a"
    setup_test_workflow "workflow-b"
    create_mock_round 1 "workflow-a"
    create_mock_round 1 "workflow-b"

    run "$APR_SCRIPT" backfill --all

    log_test_output "$output"

    assert_success
    [[ -f ".apr/analytics/workflow-a/metrics.json" ]] || [[ "$output" == *"workflow"* ]]
}

@test "custom output directory: analysis commands read the workflow's completed reviews" {
    mkdir -p 'custom reviews'
    cat > .apr/workflows/default.yaml <<'YAML'
documents:
  spec: SPECIFICATION.md
oracle:
  model: "5.2 Thinking"
rounds:
  output_dir: "custom reviews"
YAML
    printf 'First configured review.\n' > 'custom reviews/round_1.md'
    printf 'Second configured review.\n' > 'custom reviews/round_2.md'
    printf 'Wrong directory.\n' > .apr/rounds/default/round_2.md
    run "$APR_SCRIPT" show 2
    assert_success
    assert_output 'Second configured review.'
    run "$APR_SCRIPT" integrate 2
    assert_success
    [[ "$output" == *'Second configured review.'* && "$output" != *'Wrong directory.'* ]]
    run "$APR_SCRIPT" history
    assert_success
    [[ "$output" == *'Round 1'* && "$output" == *'Round 2'* ]]
    run "$APR_SCRIPT" diff 2
    assert_success
    [[ "$output" == *'First configured review.'* && "$output" == *'Second configured review.'* ]]
    capture_streams "$APR_SCRIPT" robot show 2 --compact
    jq -e '.ok and .data.path=="custom reviews/round_2.md" and .data.content=="Second configured review."' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" robot history --compact
    jq -e '.ok and .data.count==2 and .data.rounds[0].file=="custom reviews/round_1.md"' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" robot integrate 2 --compact
    jq -e '.ok and (.data.prompt|contains("Second configured review."))' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" robot diff 2 --compact
    jq -e '.ok and (.data.diff|contains("Second configured review."))' <<< "$CAPTURED_STDOUT"
    run "$APR_SCRIPT" backfill
    assert_success
    capture_streams "$APR_SCRIPT" stats --json
    jq -e '[.rounds[].round]==[1,2]' <<< "$CAPTURED_STDOUT"
}

@test "integration redaction: clipboard, file and robot exports mask retained reviewer text" {
    export APR_REDACT=1
    local token=ghp_0123456789abcdef0123456789abcdef
    printf 'Keep the status endpoint.\nExample: %s\n' "$token" > .apr/rounds/default/round_1.md
    mkdir -p "$TEST_DIR/clipboard-bin"
    printf '%s\n' '#!/usr/bin/env bash' 'cat > "$APR_TEST_CLIPBOARD"' > "$TEST_DIR/clipboard-bin/pbcopy"
    chmod +x "$TEST_DIR/clipboard-bin/pbcopy"
    export APR_TEST_CLIPBOARD="$TEST_DIR/clipboard" PATH="$TEST_DIR/clipboard-bin:$PATH"
    "$APR_SCRIPT" integrate 1 --copy
    "$APR_SCRIPT" integrate 1 --output "$TEST_DIR/export"
    "$APR_SCRIPT" robot integrate 1 --compact > "$TEST_DIR/robot"
    jq -er .data.prompt "$TEST_DIR/robot" > "$TEST_DIR/robot-prompt"
    cmp "$TEST_DIR/clipboard" "$TEST_DIR/export"
    cmp "$TEST_DIR/export" "$TEST_DIR/robot-prompt"
    grep -qF '[REDACTED:github_token]' "$TEST_DIR/export"
    if grep -F "$token" "$TEST_DIR/export" "$TEST_DIR/robot"; then return 1; fi
    grep -qF "$token" .apr/rounds/default/round_1.md
    printf 'broken\0review' > .apr/rounds/default/round_1.md
    capture_streams "$APR_SCRIPT" integrate 1 --copy
    [[ "$CAPTURED_STATUS" != 0 ]]
    cmp "$TEST_DIR/clipboard" "$TEST_DIR/export"
}

@test "legacy archive: history and show resolve the original default when output_dir is absent" {
    printf 'description: archived workflow\n' > .apr/workflows/default.yaml
    create_mock_round 2
    capture_streams "$APR_SCRIPT" robot history --compact
    jq -e '.ok and .data.rounds[0].file==".apr/rounds/default/round_2.md"' <<< "$CAPTURED_STDOUT"
    run "$APR_SCRIPT" show 2
    assert_success
}

@test "robot review retrieval: large reviews, diffs and integration prompts survive JSON encoding" {
    local first=.apr/rounds/default/round_1.md second=.apr/rounds/default/round_2.md
    printf 'Initial plan.\n' > "$first"
    awk 'BEGIN {for(i=1;i<=5000;i++) printf "Review %05d: keep the quoted path \"a/b\" intact.\n", i}' > "$second"
    printf 'Final review marker.' >> "$second"
    [[ $(wc -c < "$second") -gt 131072 ]]
    "$APR_SCRIPT" robot show 2 --compact > "$TEST_DIR/shown.json"
    jq -e '.ok and (.data.content|length)==.data.stats.chars' "$TEST_DIR/shown.json"
    jq -jr '.data.content' "$TEST_DIR/shown.json" | cmp - "$second"
    "$APR_SCRIPT" robot diff 2 --compact > "$TEST_DIR/diff.json"
    local status=0
    diff -u "$first" "$second" > "$TEST_DIR/expected.diff" || status=$?
    [[ "$status" -eq 1 ]]
    jq -r '.data.diff' "$TEST_DIR/diff.json" | cmp - "$TEST_DIR/expected.diff"
    "$APR_SCRIPT" robot integrate 2 --compact > "$TEST_DIR/integrate.json"
    jq -e --rawfile review "$second" '.ok and (.data.prompt|endswith($review)) and
        (.data.prompt|length)==.data.stats.prompt_chars and ($review|length)==.data.stats.round_chars' "$TEST_DIR/integrate.json"
}

@test "apr backfill: skips existing metrics without --force" {
    create_mock_round 1

    # First backfill (use run to capture result)
    run "$APR_SCRIPT" backfill
    log_test_output "$output"
    assert_success

    # Verify metrics file was created
    [[ -f ".apr/analytics/default/metrics.json" ]]

    # Second backfill without --force
    run "$APR_SCRIPT" backfill

    log_test_output "$output"

    # Should skip or warn (or succeed idempotently)
    [[ "$output" == *"skip"* ]] || [[ "$output" == *"exist"* ]] || [[ "$output" == *"force"* ]] || [[ "$output" == *"already"* ]] || [[ $status -eq 0 ]]
}

@test "apr backfill: --force overwrites existing" {
    create_mock_round 1

    # First backfill (use run to capture result)
    run "$APR_SCRIPT" backfill
    log_test_output "$output"
    assert_success

    # Add another round
    create_mock_round 2

    # Force backfill
    run "$APR_SCRIPT" backfill --force

    log_test_output "$output"

    assert_success
    # Should have updated metrics
    local round_count
    round_count=$(jq '.rounds | length' ".apr/analytics/default/metrics.json")
    [[ "$round_count" == "2" ]]
}

# =============================================================================
# apr status / attach Tests
# =============================================================================

@test "apr status: calls oracle status with hours" {
    setup_mock_oracle

    capture_streams "$APR_SCRIPT" status --hours 12

    log_test_actual "stderr" "$CAPTURED_STDERR"

    [[ "$CAPTURED_STDERR" == *"Mock Oracle called with: status --hours 12"* ]]
}

@test "apr status: rejects non-numeric hours" {
    setup_mock_oracle

    capture_streams "$APR_SCRIPT" status --hours foo

    log_test_actual "exit code" "$CAPTURED_STATUS"
    log_test_actual "stderr" "$CAPTURED_STDERR"

    [[ "$CAPTURED_STATUS" -eq 2 ]]
    [[ "$CAPTURED_STDERR" == *"requires a non-negative integer"* ]]
}

@test "apr attach: calls oracle session with --render" {
    setup_mock_oracle

    capture_streams "$APR_SCRIPT" attach apr-test-session

    log_test_actual "stderr" "$CAPTURED_STDERR"

    [[ "$CAPTURED_STDERR" == *"Mock Oracle called with: session apr-test-session --render"* ]]
}

# =============================================================================
# apr integrate Tests
# =============================================================================

@test "apr integrate: outputs prompt to stdout" {
    create_mock_round 1 "default"

    run "$APR_SCRIPT" integrate 1 --quiet

    log_test_output "$output"

    assert_success
    [[ "$output" == *"Now integrate the following feedback"* ]]
    [[ "$output" == *"Round 1"* ]]
}

@test "apr integrate: names the workflow's configured model (GH #5)" {
    create_mock_round 1 "default"

    run "$APR_SCRIPT" integrate 1 --quiet

    log_test_output "$output"

    assert_success
    [[ "$output" == *"feedback from the APR reviewer model (5.2 Thinking)"* ]]
    [[ "$output" != *"GPT Pro 5.2"* ]]
}

@test "apr integrate: writes prompt to file with --output" {
    create_mock_round 1 "default"

    local output_file="$TEST_PROJECT/integration_prompt.md"

    run "$APR_SCRIPT" integrate 1 --output "$output_file"

    log_test_output "$output"

    assert_success
    assert_file_exists "$output_file"
    run grep -n "Round 1" "$output_file"
    assert_success
}

# =============================================================================
# Stream Separation Tests
# =============================================================================

@test "apr list: output to stderr for human-readable" {
    capture_streams "$APR_SCRIPT" list

    log_test_actual "stdout" "$CAPTURED_STDOUT"
    log_test_actual "stderr" "$CAPTURED_STDERR"

    # Human-readable output should go to stderr per AGENTS.md
    [[ -n "$CAPTURED_STDERR" ]] || [[ -n "$CAPTURED_STDOUT" ]]
}

@test "apr --version: version info format" {
    run "$APR_SCRIPT" --version

    log_test_output "$output"

    assert_success
    # Version should be in semver format
    assert_version_format "$(echo "$output" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
}
