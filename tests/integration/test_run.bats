#!/usr/bin/env bats
# test_run.bats - Integration tests for APR run command
#
# Tests the run command with dry-run and render modes (no actual Oracle calls)

# Load test helpers
load '../helpers/test_helper'

# =============================================================================
# Setup and Teardown
# =============================================================================

setup() {
    setup_test_environment
    log_test_start "${BATS_TEST_NAME}"

    # Set up a complete test workflow
    cd "$TEST_PROJECT" || return 1
    setup_render_oracle
    setup_test_workflow "default"
}

teardown() {
    log_test_end "${BATS_TEST_NAME}" "$([[ ${status:-0} -eq 0 ]] && echo pass || echo fail)"
    teardown_test_environment
}

# =============================================================================
# Oracle Mocks (Integration-Safe)
# =============================================================================

setup_render_oracle() {
    local bin_dir="$TEST_DIR/bin"
    mkdir -p "$bin_dir"

    cat > "$bin_dir/oracle" << 'EOF'
#!/usr/bin/env bash
echo "Mock Oracle called with: $*" >&2

if [[ "${1:-}" == "--version" ]]; then
    echo "oracle 0.0.0"
    exit 0
fi

if [[ "${1:-}" == "--help" ]]; then
    echo "Usage: oracle [options]"
    echo "  --notify"
    exit 0
fi

if [[ "$*" == *"--render"* ]]; then
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --file)
                shift
                if [[ -f "$1" ]]; then
                    cat "$1"
                    echo ""
                fi
                ;;
            -p)
                shift
                echo "$1"
                ;;
        esac
        shift
    done
    exit 0
fi

# By default this mock writes no --write-output file, so the recovery path
# runs (the GH #5 and harvest tests rely on that). Tests of a successful run
# set MOCK_ORACLE_WRITE_OUTPUT=1: a real Oracle run writes the answer there,
# and apr validates that file and fails closed without it (feb69aa).
out=""
while [[ $# -gt 0 ]]; do
    [[ "$1" == "--write-output" ]] && { shift; out="${1:-}"; }
    shift
done
if [[ "${MOCK_ORACLE_WRITE_OUTPUT:-0}" == "1" && -n "$out" ]]; then
    for i in $(seq 1 80); do echo "Line $i of the complete review answer from the mock Oracle."; done > "$out"
fi
exit 0
EOF
    chmod +x "$bin_dir/oracle"

    export PATH="$bin_dir:$PATH"
}

setup_flaky_oracle() {
    local bin_dir="$TEST_DIR/flaky_oracle"
    mkdir -p "$bin_dir"

    cat > "$bin_dir/oracle" << 'EOF'
#!/usr/bin/env bash
count_file="${TEST_DIR:-/tmp}/oracle_call_count"
count=0
if [[ -f "$count_file" ]]; then
    count=$(cat "$count_file" 2>/dev/null || echo "0")
fi
count=$((count + 1))
echo "$count" > "$count_file"

echo "Flaky Oracle args: $*" >&2

if [[ "${1:-}" == "--version" ]]; then
    echo "oracle 0.0.0"
    exit 0
fi

if [[ "${1:-}" == "--help" ]]; then
    echo "Usage: oracle [options]"
    echo "  --notify"
    exit 0
fi

if [[ "${ORACLE_FAIL_UNTIL:-0}" -ge "$count" ]]; then
    echo "Simulated failure $count" >&2
    exit 1
fi

if [[ "$*" == *"--render"* ]]; then
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --file)
                shift
                if [[ -f "$1" ]]; then
                    cat "$1"
                    echo ""
                fi
                ;;
            -p)
                shift
                echo "$1"
                ;;
        esac
        shift
    done
    exit 0
fi

# Success after the simulated failures writes the answer to --write-output,
# as a real Oracle run does (apr validates it; feb69aa).
out=""
while [[ $# -gt 0 ]]; do
    [[ "$1" == "--write-output" ]] && { shift; out="${1:-}"; }
    shift
done
if [[ -n "$out" ]]; then
    for i in $(seq 1 80); do echo "Line $i of the complete review answer from the flaky mock Oracle."; done > "$out"
fi
exit 0
EOF
    chmod +x "$bin_dir/oracle"

    export PATH="$bin_dir:$PATH"
}

# =============================================================================
# Dry Run Tests
# =============================================================================

@test "run --dry-run: shows oracle command" {
    run "$APR_SCRIPT" run 1 --dry-run

    log_test_output "$output"
    log_test_actual "exit code" "$status"

    assert_success
    assert_output --partial "oracle"
}

@test "run --dry-run: includes model selection" {
    run "$APR_SCRIPT" run 1 --dry-run

    log_test_output "$output"

    assert_success
    # Should mention the model
    [[ "$output" == *"5.2"* ]] || [[ "$output" == *"Thinking"* ]] || [[ "$output" == *"-m"* ]]
}

@test "run --dry-run: includes slug" {
    run "$APR_SCRIPT" run 1 --dry-run

    log_test_output "$output"

    assert_success
    [[ "$output" == *"slug"* ]] || [[ "$output" == *"apr-"* ]]
}

@test "run --dry-run: includes round number in slug" {
    run "$APR_SCRIPT" run 5 --dry-run

    log_test_output "$output"

    assert_success
    [[ "$output" == *"5"* ]] || [[ "$output" == *"round"* ]]
}

@test "run --dry-run: with --include-impl flag" {
    run "$APR_SCRIPT" run 1 --dry-run --include-impl

    log_test_output "$output"

    assert_success
    # Should mention implementation or impl
    [[ "$output" == *"impl"* ]] || [[ "$output" == *"IMPLEMENTATION"* ]] || [[ "$output" == *"with-impl"* ]]
}

# =============================================================================
# Render Mode Tests
# =============================================================================

@test "run --render: outputs prompt content" {
    run "$APR_SCRIPT" run 1 --render

    log_test_output "$output"

    assert_success
    # Should include content from README
    [[ "$output" == *"Test Project"* ]] || [[ "$output" == *"README"* ]]
}

@test "run --render: includes specification content" {
    run "$APR_SCRIPT" run 1 --render

    log_test_output "$output"

    assert_success
    [[ "$output" == *"Specification"* ]] || [[ "$output" == *"SPEC"* ]] || [[ "$output" == *"spec"* ]]
}

@test "run --render --include-impl: includes implementation" {
    run "$APR_SCRIPT" run 1 --render --include-impl

    log_test_output "$output"

    assert_success
    [[ "$output" == *"implementation"* ]] || [[ "$output" == *"IMPLEMENTATION"* ]] || [[ "$output" == *"impl"* ]]
}

@test "run --render --copy: passes copy flag to oracle" {
    capture_streams "$APR_SCRIPT" run 1 --render --copy

    log_test_actual "exit code" "$CAPTURED_STATUS"

    [[ "$CAPTURED_STATUS" -eq 0 ]]
    [[ "$CAPTURED_STDERR" == *"--copy"* ]]
}

# =============================================================================
# Round Number Validation Tests
# =============================================================================

@test "run: rejects non-numeric round" {
    run "$APR_SCRIPT" run abc --dry-run

    log_test_output "$output"
    log_test_actual "exit code" "$status"

    assert_failure
}

@test "run: rejects negative round" {
    run "$APR_SCRIPT" run -1 --dry-run

    log_test_actual "exit code" "$status"

    # Should fail or treat -1 as an option
    [[ $status -ne 0 ]] || [[ "$output" == *"invalid"* ]] || [[ "$output" == *"error"* ]]
}

@test "run: accepts zero round" {
    run "$APR_SCRIPT" run 0 --dry-run

    log_test_output "$output"

    # Zero is technically valid (edge case)
    # May succeed or may be rejected - either is acceptable
    [[ $status -eq 0 ]] || [[ $status -eq 1 ]]
}

@test "run: accepts large round number" {
    run "$APR_SCRIPT" run 999 --dry-run

    log_test_output "$output"

    assert_success
}

# =============================================================================
# Shorthand Tests
# =============================================================================

@test "shorthand: apr <number> works like apr run <number>" {
    run "$APR_SCRIPT" 1 --dry-run

    log_test_output "$output"

    assert_success
    [[ "$output" == *"oracle"* ]]
}

@test "shorthand: apr 5 --dry-run shows round 5" {
    run "$APR_SCRIPT" 5 --dry-run

    log_test_output "$output"

    assert_success
    [[ "$output" == *"5"* ]]
}

# =============================================================================
# Workflow Selection Tests
# =============================================================================

@test "run: -w selects workflow" {
    # Create a second workflow
    setup_test_workflow "secondary"

    run "$APR_SCRIPT" run 1 --dry-run -w secondary

    log_test_output "$output"

    assert_success
    [[ "$output" == *"secondary"* ]]
}

@test "run: --workflow selects workflow" {
    setup_test_workflow "another"

    run "$APR_SCRIPT" run 1 --dry-run --workflow another

    log_test_output "$output"

    assert_success
    [[ "$output" == *"another"* ]]
}

@test "run: fails for non-existent workflow" {
    run "$APR_SCRIPT" run 1 --dry-run -w nonexistent

    log_test_output "$output"
    log_test_actual "exit code" "$status"

    assert_failure
}

# =============================================================================
# Verbose/Quiet Mode Tests
# =============================================================================

@test "run: --verbose shows more output" {
    run "$APR_SCRIPT" run 1 --dry-run --verbose

    log_test_output "$output"

    assert_success
    # Verbose output should be longer or include debug info
    [[ ${#output} -gt 50 ]]
}

@test "run: --quiet shows less output" {
    run "$APR_SCRIPT" run 1 --dry-run --quiet

    log_test_output "$output"

    assert_success
}

@test "run: --wait shows retry messaging by default" {
    export MOCK_ORACLE_WRITE_OUTPUT=1
    run "$APR_SCRIPT" run 1 --wait

    log_test_output "$output"

    assert_success
    [[ "$output" == *"Auto-retry enabled"* ]] || [[ "$output" == *"retry"* ]]
}

@test "run: --wait --no-retry omits retry messaging" {
    export MOCK_ORACLE_WRITE_OUTPUT=1
    run "$APR_SCRIPT" run 1 --wait --no-retry

    log_test_output "$output"

    assert_success
    [[ "$output" != *"Auto-retry enabled"* ]]
}

@test "run: -v is alias for --verbose" {
    run "$APR_SCRIPT" run 1 --dry-run -v

    log_test_output "$output"

    assert_success
}

@test "run: -q is alias for --quiet" {
    run "$APR_SCRIPT" run 1 --dry-run -q

    log_test_output "$output"

    assert_success
}

@test "run: APR_RECOVERY_WAIT_SECS sets the truncation recovery wait (GH #5)" {
    # The mock Oracle writes no output file, so the recovery path runs.
    export APR_RECOVERY_WAIT_SECS=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry

    log_test_actual "stderr" "$CAPTURED_STDERR"

    [[ "$CAPTURED_STDERR" == *"Waiting 1s for 5.2 Thinking to complete generation"* ]]
    [[ "$CAPTURED_STDERR" != *"Waiting 30s"* ]]
}

@test "run: APR_RECOVERY_WAIT_SECS=0 skips the recovery wait (GH #5)" {
    export APR_RECOVERY_WAIT_SECS=0
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry

    log_test_actual "stderr" "$CAPTURED_STDERR"

    [[ "$CAPTURED_STDERR" == *"Attempting automatic recovery"* ]]
    [[ "$CAPTURED_STDERR" != *"to complete generation"* ]]
}

# Mirrors Oracle 0.21.x `session`: --write-output is refused unless --harvest or
# --live is given. The round itself writes nothing, so recovery always runs.
# A run reserves its session ID like Oracle does: --slug, or --slug-2, -3, ...
# when that ID is already taken.
setup_session_oracle() {
    local bin_dir="$TEST_DIR/session_oracle"
    mkdir -p "$bin_dir"

    cat > "$bin_dir/oracle" << 'EOF'
#!/usr/bin/env bash
echo "Session Oracle args: $*" >> "${TEST_DIR:-/tmp}/session_oracle_calls"
sessions="${ORACLE_HOME_DIR:-$HOME/.oracle}/sessions"
case "${1:-}" in
    --version) echo "oracle 0.21.3"; exit 0 ;;
    --help) echo "Usage: oracle [options]"; echo "  --notify"; exit 0 ;;
    session) ;;
    *)
        slug="" out=""
        while [[ $# -gt 0 ]]; do
            [[ "$1" == "--slug" ]] && { shift; slug="$1"; }
            [[ "$1" == "--write-output" ]] && { shift; out="$1"; }
            shift
        done
        if [[ -n "$slug" && -z "${SESSION_ORACLE_NO_STORE:-}" ]]; then
            mkdir -p "$sessions"
            slug="${SESSION_ORACLE_NORMALIZED_SLUG:-$slug}"
            id="$slug" n=2
            while ! mkdir "$sessions/$id" 2>/dev/null; do id="$slug-$n"; n=$((n + 1)); done
            jq -nc --arg id "$id" --arg out "${SESSION_ORACLE_UNBOUND:-$out}" --arg created "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" \
                '{id:$id,createdAt:$created,status:"completed",mode:"browser",options:{writeOutputPath:$out,slug:$id},
                  browser:{runtime:{conversationId:("conversation-"+$id)}}}' > "$sessions/$id/meta.json"
            echo "Reattach with: oracle session $id"
            if [[ -n "${SESSION_ORACLE_VALID_OUTPUT:-}" ]]; then
                for i in $(seq 1 80); do echo "Line $i of the complete producer review answer."; done > "$out"
            else
                { for i in $(seq 1 80); do echo "Line $i of the partial producer review answer."; done
                  printf 'The next critical recommendation is incomplet'
                } > "$out"
            fi
            if [[ -n "${SESSION_ORACLE_RETRY:-}" && "$id" == "$slug" ]]; then exit 7; fi
            [[ -z "${SESSION_ORACLE_DELAY:-}" ]] || sleep "$SESSION_ORACLE_DELAY"
        fi
        exit 0 ;;
esac
shift
id="${1:-}"
harvest=false live=false out=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --harvest) harvest=true ;;
        --live) live=true ;;
        --write-output) shift; out="$1" ;;
    esac
    shift
done
if [[ -n "$out" && "$harvest" != "true" && "$live" != "true" ]]; then
    echo "The --write-output flag requires --harvest or --live." >&2
    exit 1
fi
if [[ -n "${ORACLE_HARVEST_ERROR:-}" ]]; then
    echo "$ORACLE_HARVEST_ERROR" >&2
    exit 1
fi
answer="$(for i in $(seq 1 60); do echo "Line $i of the complete harvested review answer."; done)
Harvested from session $id."
if [[ -n "$out" ]]; then
    if [[ "${SESSION_ORACLE_SYMLINK_HARVEST:-0}" == 1 ]]; then
        printf '%s\n' "$answer" > "$out.target"
        ln -s "$out.target" "$out"
    else
        printf '%s\n' "$answer" > "$out"
    fi
    if [[ "${SESSION_ORACLE_CHANGE_IDENTITY:-0}" == 1 ]]; then
        jq '.browser.runtime.conversationId="changed-conversation"' "$sessions/$id/meta.json" > "$out.changed-meta"
        cp "$out.changed-meta" "$sessions/$id/meta.json"
    fi
    if [[ "${SESSION_ORACLE_CHANGE_MARKER:-0}" == 1 ]]; then
        printf 'another-attempt\n' >> "${out%/*}/../oracle-session-start"
    fi
    if [[ "${SESSION_ORACLE_REPLACE_PRODUCER:-0}" == 1 ]]; then
        destination=$(jq -r .options.writeOutputPath "$sessions/$id/meta.json")
        printf '%s\n' "$answer" > "$destination"
    fi
fi
printf 'Session: %s\nState: %s\nCapture identity: %s\n---\n' "$id" \
    "${SESSION_ORACLE_CAPTURE_STATE:-completed}" "${SESSION_ORACLE_CAPTURE_IDENTITY:-matched}"
printf '%s\n' "$answer"
EOF
    chmod +x "$bin_dir/oracle"
    export PATH="$bin_dir:$PATH" TEST_DIR
}

@test "run: truncation recovery harvests the Oracle session (GH #6)" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry

    log_test_actual "stderr" "$CAPTURED_STDERR"

    [[ "$CAPTURED_STATUS" -eq 0 ]]
    grep -q "session apr-default-round-1 --harvest --write-output" "$TEST_DIR/session_oracle_calls"
    [[ "$CAPTURED_STDERR" == *"Recovery successful"* ]]
    # The harvested answer goes to the round file, not to the terminal.
    [[ "$CAPTURED_STDOUT" != *"complete harvested review answer"* ]]
    grep -q "Line 60 of the complete harvested review answer." .apr/rounds/default/round_1.md
    [[ ! -e .apr/rounds/default/round_1.md.recovery.err ]]
}

@test "run: truncation recovery harvests this run's session, not an older one with the same slug (GH #6)" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0
    # An earlier run of round 1 already holds the plain slug, so Oracle names
    # this run's session apr-default-round-1-2.
    local old="$HOME/.oracle/sessions/apr-default-round-1"
    mkdir -p "$old"
    echo '{"status":"completed"}' > "$old/meta.json"
    touch -t 202001010000 "$old/meta.json"

    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry

    log_test_actual "stderr" "$CAPTURED_STDERR"

    [[ "$CAPTURED_STATUS" -eq 0 ]]
    grep -q "session apr-default-round-1-2 --harvest --write-output" "$TEST_DIR/session_oracle_calls"
    ! grep -q "session apr-default-round-1 --harvest" "$TEST_DIR/session_oracle_calls"
    grep -q "Harvested from session apr-default-round-1-2." .apr/rounds/default/round_1.md
}

@test "run: truncation recovery never harvests an older session when this run's is not found (GH #6)" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_NO_STORE=1
    local old="$HOME/.oracle/sessions/apr-default-round-1"
    mkdir -p "$old"
    echo '{"status":"completed"}' > "$old/meta.json"
    touch -t 202001010000 "$old/meta.json"

    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry

    log_test_actual "stderr" "$CAPTURED_STDERR"

    ! grep -q -- "--harvest" "$TEST_DIR/session_oracle_calls"
    [[ "$CAPTURED_STDERR" == *"refusing to harvest an unverified session"* ]]
    [[ "$CAPTURED_STDERR" == *"Automatic recovery failed"* ]]
    ! grep -q "Harvested from session" .apr/rounds/default/round_1.md 2>/dev/null
}

@test "run: truncation recovery with an Oracle lacking --harvest says to upgrade (GH #6)" {
    setup_session_oracle
    local bin_dir="$TEST_DIR/old_oracle"
    mkdir -p "$bin_dir"
    cat > "$bin_dir/oracle" << 'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    --version) echo "0.8.4"; exit 0 ;;
    --help) echo "Usage: oracle [options]"; exit 0 ;;
    session)
        for a in "$@"; do
            if [[ "$a" == --harvest || "$a" == --write-output ]]; then
                echo "error: unknown option '$a'" >&2
                echo "(use --help for usage)" >&2
                exit 1
            fi
        done
        exit 0 ;;
    *) exec "$SESSION_ORACLE_BIN" "$@" ;;
esac
EOF
    chmod +x "$bin_dir/oracle"
    export SESSION_ORACLE_BIN="$TEST_DIR/session_oracle/oracle"
    export PATH="$bin_dir:$PATH" APR_RECOVERY_WAIT_SECS=0

    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry

    log_test_actual "stderr" "$CAPTURED_STDERR"

    [[ "$CAPTURED_STDERR" == *"Automatic recovery failed"* ]]
    [[ "$CAPTURED_STDERR" == *"unknown option '--harvest'"* ]]
    [[ "$CAPTURED_STDERR" == *"npm install -g @steipete/oracle@latest"* ]]
}

@test "run: normalized colliding session recovers real truncated output (GH #9)" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_NORMALIZED_SLUG=apr-site-overview-independen-round
    local old="$HOME/.oracle/sessions/$SESSION_ORACLE_NORMALIZED_SLUG"
    mkdir -p "$old"
    echo '{"id":"apr-site-overview-independen-round","createdAt":"2020-01-01T00:00:00Z","options":{"writeOutputPath":"/another/round.md"}}' > "$old/meta.json"
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    grep -q "session apr-site-overview-independen-round-2 --harvest" "$TEST_DIR/session_oracle_calls"
    grep -q 'Harvested from session apr-site-overview-independen-round-2' .apr/rounds/default/round_1.md
    [[ "$CAPTURED_STDERR" == *"Output appears truncated"* ]]
    local retained
    retained=$(find .apr/runs/default -name producer.partial.md)
    [[ -n "$retained" ]]
    [[ "$(tail -c 9 "$retained")" == incomplet ]]
    [[ "$CAPTURED_STDOUT" == *"Reattach with: oracle session apr-site-overview-independen-round-2"* ]]
}

@test "run: monitoring and attach use the actual normalized ID (GH #9)" {
    setup_session_oracle
    export SESSION_ORACLE_NORMALIZED_SLUG=apr-normalized-round-2 SESSION_ORACLE_DELAY=2 SESSION_ORACLE_VALID_OUTPUT=1
    capture_streams "$APR_SCRIPT" run 1 --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    [[ "$CAPTURED_STDERR" == *"apr attach apr-normalized-round-2"* ]]
    [[ "$CAPTURED_STDERR" == *"session apr-normalized-round-2 --render"* ]]
    capture_streams "$APR_SCRIPT" attach apr-normalized-round-2
    grep -q 'session apr-normalized-round-2 --render' "$TEST_DIR/session_oracle_calls"
}

@test "run: retry recovery harvests the final actual session only (GH #9)" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=2 APR_INITIAL_BACKOFF=0
    export SESSION_ORACLE_NORMALIZED_SLUG=apr-retry-round SESSION_ORACLE_RETRY=1
    capture_streams "$APR_SCRIPT" run 1 --wait
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    grep -q 'session apr-retry-round-2 --harvest' "$TEST_DIR/session_oracle_calls"
    ! grep -q 'session apr-retry-round --harvest' "$TEST_DIR/session_oracle_calls"
    grep -q 'Harvested from session apr-retry-round-2' .apr/rounds/default/round_1.md
}

@test "robot run: unverified identity is null and run attach refuses unbound metadata (GH #9)" {
    setup_session_oracle
    export SESSION_ORACLE_NORMALIZED_SLUG=apr-other-round SESSION_ORACLE_UNBOUND=/other/run/output.md
    export SESSION_ORACLE_DELAY=1 SESSION_ORACLE_VALID_OUTPUT=1
    capture_streams "$APR_SCRIPT" robot run 1
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.slug == null and .data.session_id == null and .data.requested_slug == "apr-default-round-1"' <<< "$CAPTURED_STDOUT"
    [[ "$CAPTURED_STDOUT" != *"apr attach apr-default-round-1"* ]]
    local target
    target=$(jq -r .data.attach_target <<< "$CAPTURED_STDOUT")
    capture_streams "$APR_SCRIPT" attach "$target"
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    ! grep -q 'session apr-other-round --render' "$TEST_DIR/session_oracle_calls"
}

@test "robot run: long mixed case punctuation workflow with implementation returns actual identity (GH #9)" {
    setup_session_oracle
    local workflow="Site.OVERVIEW_Independent-$(printf 'LongName%.0s' {1..24})"
    setup_test_workflow "$workflow"
    export SESSION_ORACLE_NORMALIZED_SLUG=apr-site-overview-independen-round-3 SESSION_ORACLE_DELAY=1 SESSION_ORACLE_VALID_OUTPUT=1
    capture_streams "$APR_SCRIPT" robot run 7 -w "$workflow" --include-impl
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg requested "apr-$workflow-round-7-with-impl" '
        .data.session_id == "apr-site-overview-independen-round-3" and
        .data.slug == .data.session_id and .data.requested_slug == $requested and .data.include_impl
    ' <<< "$CAPTURED_STDOUT"
    [[ "$CAPTURED_STDOUT" == *"apr attach apr-site-overview-independen-round-3"* ]]
    local target
    target=$(jq -r .data.attach_target <<< "$CAPTURED_STDOUT")
    capture_streams "$APR_SCRIPT" attach "$target"
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    grep -q 'session apr-site-overview-independen-round-3 --render' "$TEST_DIR/session_oracle_calls"
}

@test "run: failed truncation recovery shows Oracle's reason (GH #6)" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 ORACLE_HARVEST_ERROR="No session found with ID apr-default-round-1."
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry

    log_test_actual "stderr" "$CAPTURED_STDERR"

    [[ "$CAPTURED_STDERR" == *"Automatic recovery failed"* ]]
    [[ "$CAPTURED_STDERR" == *"No session found with ID apr-default-round-1."* ]]
    [[ ! -e .apr/rounds/default/round_1.md.recovery.err ]]
}

@test "run: invalid APR_RECOVERY_WAIT_SECS warns and uses the default (GH #5)" {
    export APR_RECOVERY_WAIT_SECS=soon
    capture_streams "$APR_SCRIPT" run 1 --dry-run

    log_test_actual "stderr" "$CAPTURED_STDERR"

    [[ "$CAPTURED_STATUS" -eq 0 ]]
    [[ "$CAPTURED_STDERR" == *"APR_RECOVERY_WAIT_SECS must be a non-negative integer, got 'soon'"* ]]
}

# =============================================================================
# Preflight Tests
# =============================================================================

@test "run: --no-preflight skips Oracle check but not file validation" {
    # --no-preflight skips Oracle availability check but still validates
    # that required files exist (basic safety check)
    rm -f README.md

    run "$APR_SCRIPT" run 1 --dry-run --no-preflight

    log_test_output "$output"
    log_test_actual "exit code" "$status"

    # File validation still occurs - this is intentional behavior
    # The script still fails when required files are missing
    assert_failure
    [[ "$output" == *"not found"* ]] || [[ "$output" == *"Required file"* ]]
}

@test "run: fails when required file missing (without --no-preflight)" {
    rm -f README.md

    run "$APR_SCRIPT" run 1 --dry-run

    log_test_output "$output"
    log_test_actual "exit code" "$status"

    # Should fail or warn about missing file
    [[ $status -ne 0 ]] || [[ "$output" == *"not found"* ]] || [[ "$output" == *"missing"* ]]
}

@test "run: preflight passes for valid files" {
    export MOCK_ORACLE_WRITE_OUTPUT=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry

    log_test_actual "exit code" "$CAPTURED_STATUS"

    [[ "$CAPTURED_STATUS" -eq 0 ]]
    [[ "$CAPTURED_STDERR" == *"Running pre-flight checks"* ]]
    # Since 0bd1872 the CLI validates documents before preflight, which then
    # reports only the Oracle check (no separate "All pre-flight checks passed").
    [[ "$CAPTURED_STDERR" == *"Oracle available (oracle 0.0.0)"* ]]
}

@test "run: preflight fails when required file missing" {
    rm -f README.md

    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry

    log_test_actual "exit code" "$CAPTURED_STATUS"

    [[ "$CAPTURED_STATUS" -eq 4 ]]
    # Since ca57646 the document manifest reports the missing required file.
    [[ "$CAPTURED_STDERR" == *"README not found: README.md"* ]]
}

# =============================================================================
# Output File Handling Tests
# =============================================================================

@test "run: existing output file refuses a noninteractive duplicate without explicit force" {
    mkdir -p .apr/rounds/default
    printf '%s\n' "existing output" > .apr/rounds/default/round_1.md

    export MOCK_ORACLE_WRITE_OUTPUT=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry

    log_test_actual "exit code" "$CAPTURED_STATUS"

    [[ "$CAPTURED_STATUS" -eq 4 ]]
    [[ "$CAPTURED_STDERR" == *"output already exists"* ]] || [[ "$CAPTURED_STDERR" == *"Round 1 output already exists"* ]]
    [[ $(cat .apr/rounds/default/round_1.md) == 'existing output' ]]
    [[ ! -e .apr/rounds/default/round_1.meta.json ]]
}

# =============================================================================
# Previous Round Tests
# =============================================================================

@test "run: round 2 references round 1 if it exists" {
    # Create round 1 output
    create_mock_round 1 "default" "# Round 1 Content\n\nPrevious analysis here."

    run "$APR_SCRIPT" run 2 --render

    log_test_output "$output"

    assert_success
    # Should include previous round content or reference
    [[ "$output" == *"Round 1"* ]] || [[ "$output" == *"Previous"* ]] || [[ "$output" == *"round"* ]]
}

# =============================================================================
# Stream Separation Tests
# =============================================================================

@test "run --dry-run: progress to stderr, command to stdout or stderr" {
    # In dry-run mode, output structure should be clean
    capture_streams "$APR_SCRIPT" run 1 --dry-run

    log_test_actual "stdout" "$CAPTURED_STDOUT"
    log_test_actual "stderr" "$CAPTURED_STDERR"

    # Should have some output
    [[ -n "$CAPTURED_STDOUT" ]] || [[ -n "$CAPTURED_STDERR" ]]
}

@test "run --render: prompt content format is correct" {
    run "$APR_SCRIPT" run 1 --render

    log_test_output "$output"

    assert_success

    # Should have structured sections
    [[ "$output" == *"readme"* ]] || [[ "$output" == *"README"* ]] || [[ "$output" == *"<"* ]]
}

# =============================================================================
# Retry Wrapper Tests
# =============================================================================

@test "run: retries Oracle on transient failures (--wait)" {
    setup_flaky_oracle

    # Export variables so they're available to the oracle subprocess
    # Note: ORACLE_FAIL_UNTIL=3 because calls 1/2 are --version/--help during preflight.
    export TEST_DIR APR_MAX_RETRIES=3 APR_INITIAL_BACKOFF=0 ORACLE_FAIL_UNTIL=3

    # Clear any previous call count
    rm -f "$TEST_DIR/oracle_call_count"

    capture_streams "$APR_SCRIPT" run 1 --wait

    log_test_actual "exit code" "$CAPTURED_STATUS"
    log_test_actual "stderr" "$CAPTURED_STDERR"

    [[ "$CAPTURED_STATUS" -eq 0 ]]
    [[ "$CAPTURED_STDERR" == *"Attempt 1/3 failed"* ]]
    [[ "$CAPTURED_STDERR" == *"Retrying in 0s"* ]]
}

@test "run: missing output and failed recovery exits 1 (fail-closed, feb69aa)" {
    local bin_dir="$TEST_DIR/silent_oracle"
    mkdir -p "$bin_dir"
    cat > "$bin_dir/oracle" << 'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then echo "oracle 0.0.0"; exit 0; fi
if [[ "${1:-}" == "--help" ]]; then echo "Usage: oracle [options]"; echo "  --notify"; exit 0; fi
# Exits 0 but never writes the --write-output file.
exit 0
EOF
    chmod +x "$bin_dir/oracle"
    export PATH="$bin_dir:$PATH" APR_RECOVERY_WAIT_SECS=0

    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry

    log_test_actual "exit code" "$CAPTURED_STATUS"

    [[ "$CAPTURED_STATUS" -eq 1 ]]
    [[ "$CAPTURED_STDERR" == *"Output validation failed: Output file does not exist"* ]]
    [[ "$CAPTURED_STDERR" == *"Automatic recovery failed"* ]]
}

# =============================================================================
# Session Slug Format Tests
# =============================================================================

@test "run --dry-run: slug format is apr-{workflow}-round-{N}" {
    run "$APR_SCRIPT" run 3 --dry-run

    log_test_output "$output"

    assert_success
    # Slug should follow the pattern apr-{workflow}-round-{N}
    [[ "$output" == *"apr-default-round-3"* ]] || [[ "$output" == *"--slug"* ]]
}

@test "run --dry-run --include-impl: slug includes with-impl suffix" {
    run "$APR_SCRIPT" run 2 --dry-run --include-impl

    log_test_output "$output"

    assert_success
    # When --include-impl is used, slug should include with-impl
    [[ "$output" == *"with-impl"* ]] || [[ "$output" == *"impl"* ]]
}

@test "run --dry-run: slug handles workflow with hyphen" {
    setup_test_workflow "my-workflow"

    run "$APR_SCRIPT" run 1 --dry-run -w my-workflow

    log_test_output "$output"

    assert_success
    [[ "$output" == *"my-workflow"* ]]
}

@test "run --dry-run: slug handles workflow with underscore" {
    setup_test_workflow "my_workflow"

    run "$APR_SCRIPT" run 1 --dry-run -w my_workflow

    log_test_output "$output"

    assert_success
    [[ "$output" == *"my_workflow"* ]]
}

@test "run --dry-run: slug handles workflow with dot" {
    setup_test_workflow "special.name"

    run "$APR_SCRIPT" run 3 --dry-run -w special.name

    log_test_output "$output"

    assert_success
    [[ "$output" == *"apr-special.name-round-3"* ]] || [[ "$output" == *"special.name"* ]]
}

# =============================================================================
# Option Combination Tests
# =============================================================================

@test "run: --dry-run --verbose combined" {
    run "$APR_SCRIPT" run 1 --dry-run --verbose

    log_test_output "$output"

    assert_success
    # Verbose dry-run should show more details
    [[ ${#output} -gt 100 ]]
}

@test "run: --dry-run --quiet combined" {
    run "$APR_SCRIPT" run 1 --dry-run --quiet

    log_test_output "$output"

    assert_success
    # Quiet mode should still show the command
    [[ "$output" == *"oracle"* ]] || [[ "$output" == *"Mock"* ]]
}

@test "run: --render --quiet combined" {
    run "$APR_SCRIPT" run 1 --render --quiet

    log_test_output "$output"

    assert_success
    # Should output the rendered prompt even in quiet mode
    [[ -n "$output" ]]
}

@test "run: --render --verbose --include-impl combined" {
    run "$APR_SCRIPT" run 1 --render --verbose --include-impl

    log_test_output "$output"

    assert_success
    # Should include all components
    [[ "$output" == *"README"* ]] || [[ "$output" == *"readme"* ]]
}

@test "run: -w and --include-impl combined" {
    setup_test_workflow "combo-test"

    run "$APR_SCRIPT" run 1 --dry-run -w combo-test --include-impl

    log_test_output "$output"

    assert_success
    [[ "$output" == *"combo-test"* ]]
    [[ "$output" == *"impl"* ]] || [[ "$output" == *"with-impl"* ]]
}

@test "run: multiple workflows in sequence" {
    setup_test_workflow "workflow-a"
    setup_test_workflow "workflow-b"

    run "$APR_SCRIPT" run 1 --dry-run -w workflow-a
    assert_success
    [[ "$output" == *"workflow-a"* ]]

    run "$APR_SCRIPT" run 1 --dry-run -w workflow-b
    assert_success
    [[ "$output" == *"workflow-b"* ]]
}

@test "run: rejects concurrent background run for same round" {
    setup_mock_oracle
    export MOCK_ORACLE_SLEEP=3

    capture_streams "$APR_SCRIPT" run 1 -w default
    log_test_actual "first exit code" "$CAPTURED_STATUS"
    [[ "$CAPTURED_STATUS" -eq 0 ]]

    capture_streams "$APR_SCRIPT" run 1 -w default
    log_test_actual "second exit code" "$CAPTURED_STATUS"
    log_test_actual "second stderr" "$CAPTURED_STDERR"
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    [[ "$CAPTURED_STDERR" == *"already running"* ]]
}

# =============================================================================
# Oracle Command Construction Tests
# =============================================================================

@test "run --dry-run: includes --write-output flag" {
    run "$APR_SCRIPT" run 1 --dry-run

    log_test_output "$output"

    assert_success
    # Oracle command should include write-output for saving results
    [[ "$output" == *"write-output"* ]] || [[ "$output" == *"round_1"* ]]
}

@test "run --dry-run: includes --notify flag if Oracle supports it" {
    run "$APR_SCRIPT" run 1 --dry-run

    log_test_output "$output"

    assert_success
    # The mock Oracle advertises --notify in --help.
    assert_output --partial "--notify"
}

@test "run --dry-run: includes engine browser flag" {
    run "$APR_SCRIPT" run 1 --dry-run

    log_test_output "$output"

    assert_success
    # Should specify browser engine
    [[ "$output" == *"browser"* ]] || [[ "$output" == *"engine"* ]] || [[ "$output" == *"oracle"* ]]
}

# =============================================================================
# Error Handling Tests
# =============================================================================

@test "run: handles missing oracle gracefully" {
    # Temporarily override PATH to hide oracle
    local original_path="$PATH"
    PATH="/nonexistent:$PATH"

    run "$APR_SCRIPT" run 1 --dry-run --no-preflight

    PATH="$original_path"

    log_test_output "$output"
    log_test_actual "exit code" "$status"

    # Should either fail gracefully or use npx fallback
    [[ $status -eq 0 ]] || [[ "$output" == *"Oracle"* ]] || [[ "$output" == *"oracle"* ]]
}

@test "run: provides helpful message on config error" {
    # Remove workflow config
    rm -f .apr/workflows/default.yaml

    run "$APR_SCRIPT" run 1 --dry-run

    log_test_output "$output"
    log_test_actual "exit code" "$status"

    assert_failure
    [[ "$output" == *"not found"* ]] || [[ "$output" == *"config"* ]] || [[ "$output" == *"workflow"* ]]
}


# Observe the retained terminal evidence; launch acknowledgement is not success.
wait_for_recovery_terminal() {
    local round="$1" count
    for count in {1..240}; do
        if [[ -f ".apr/rounds/default/round_${round}.meta.json" ]] &&
            jq -e '.state!="started"' ".apr/rounds/default/round_${round}.meta.json" >/dev/null; then
            return 0
        fi
        sleep 0.05
    done
    printf 'No terminal recovery record for round %s\n' "$round" >&2
    return 1
}

assert_recovered_run() {
    local round="$1" ledger attempt
    ledger=".apr/rounds/default/round_${round}.meta.json"
    wait_for_recovery_terminal "$round"
    jq -e '.state=="finished" and .outcome.ok and .execution.attempts_count==1 and
        .execution.retries_count==0 and .recovery.status=="recovered" and
        .recovery.output_sha256==.output_observation.sha256' "$ledger"
    attempt=$(jq -r .recovery.attempt_path "$ledger")
    cmp "$attempt/output.md" ".apr/rounds/default/round_${round}.md"
    [[ ! "$attempt/output.md" -ef "$attempt/harvest.md" ]]
    [[ -s "$attempt/producer.partial.md" && -s "$attempt/session.before.json" ]]
    grep -q 'incomplet$' "$attempt/producer.partial.md"
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    [[ $(grep -c -- ' --harvest --write-output ' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
}

@test "recovery: detached human review harvests the same session without another producer" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_DELAY=2
    capture_streams "$APR_SCRIPT" run 1 --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    assert_recovered_run 1
}

@test "recovery: detached robot review publishes only completed identity-matched output" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_DELAY=2
    capture_streams "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and (.data.status=="running" or .data.status=="completed")' <<< "$CAPTURED_STDOUT"
    assert_recovered_run 1
}

@test "recovery: queue waits for recovered completion and records one producer" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0
    capture_streams "$APR_SCRIPT" robot queue add 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.counts.done==1 and .data.counts.failed==0' <<< "$CAPTURED_STDOUT"
    assert_recovered_run 1
}

@test "recovery: a running capture cannot succeed when Oracle also changes the original sink" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_CAPTURE_STATE=running SESSION_ORACLE_REPLACE_PRODUCER=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 1 ]]
    local ledger=.apr/rounds/default/round_1.meta.json attempt
    jq -e '.state=="failed" and (.outcome.ok|not) and .recovery.status=="unconfirmed_capture" and
        .execution.attempts_count==1 and .recovery.output_path==null' "$ledger"
    attempt=$(jq -r .recovery.attempt_path "$ledger")
    [[ -s "$attempt/harvest.md" && -s "$attempt/producer.partial.md" ]]
    grep -q 'incomplet$' "$attempt/producer.partial.md"
}

@test "recovery: mismatched capture identity remains failed with harvest evidence retained" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_CAPTURE_IDENTITY=mismatch
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 1 ]]
    jq -e '.state=="failed" and .recovery.status=="unconfirmed_capture"' .apr/rounds/default/round_1.meta.json
}

@test "recovery: a changed conversation after harvest cannot qualify the captured answer" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_CHANGE_IDENTITY=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 1 ]]
    jq -e '.state=="failed" and .recovery.status=="identity_changed"' .apr/rounds/default/round_1.meta.json
}

@test "recovery: changed producer creation evidence cannot rebind the captured answer" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_CHANGE_MARKER=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 1 ]]
    jq -e '.state=="failed" and .recovery.status=="identity_changed"' .apr/rounds/default/round_1.meta.json
}

@test "recovery: symlink harvest output is retained but never accepted" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_SYMLINK_HARVEST=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 1 ]]
    local ledger=.apr/rounds/default/round_1.meta.json attempt
    jq -e '.state=="failed" and .recovery.status=="incomplete_output"' "$ledger"
    attempt=$(jq -r .recovery.attempt_path "$ledger")
    [[ -L "$attempt/harvest.md" && -s "$attempt/harvest.md.target" ]]
}
