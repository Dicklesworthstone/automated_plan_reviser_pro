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
    printf 'producer\n' >> "$TEST_DIR/flaky-producers"
    if [[ $(wc -l < "$TEST_DIR/flaky-producers") -eq 1 ]]; then
        echo "Transient connection reset" >&2
        exit 1
    fi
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
            state="${SESSION_ORACLE_STATE:-completed}"
            if [[ "$id" == "$slug" && -n "${SESSION_ORACLE_FIRST_STATE:-}" ]]; then
                state="$SESSION_ORACLE_FIRST_STATE"
            fi
            jq -nc --arg id "$id" --arg out "${SESSION_ORACLE_UNBOUND:-$out}" --arg created "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" \
                --arg status "$state" --argjson submitted "${SESSION_ORACLE_PROMPT_SUBMITTED:-null}" \
                '{id:$id,createdAt:$created,status:$status,mode:"browser",options:{writeOutputPath:$out,slug:$id},
                  browser:{runtime:({conversationId:("conversation-"+$id)} +
                    (if $submitted==null then {} else {promptSubmitted:$submitted} end))}}' > "$sessions/$id/meta.json"
            if [[ "${SESSION_ORACLE_CONVERSATION:-}" == missing ]]; then
                jq 'del(.browser.runtime.conversationId)' "$sessions/$id/meta.json" > "$sessions/$id/changed.json"
                cp "$sessions/$id/changed.json" "$sessions/$id/meta.json"
            elif [[ "${SESSION_ORACLE_CONVERSATION:-}" == ambiguous ]]; then
                jq '.browser.harvest.conversationId="another-conversation"' "$sessions/$id/meta.json" > "$sessions/$id/changed.json"
                cp "$sessions/$id/changed.json" "$sessions/$id/meta.json"
            fi
            if [[ -n "${SESSION_ORACLE_SUBMITTED_HASH:-}" ]]; then
                jq --arg hash "$SESSION_ORACLE_SUBMITTED_HASH" '.browser.runtime.submittedPromptHash=$hash' "$sessions/$id/meta.json" > "$sessions/$id/changed.json"
                cp "$sessions/$id/changed.json" "$sessions/$id/meta.json"
            fi
            if [[ "${SESSION_ORACLE_SECOND_SESSION:-0}" == 1 ]]; then
                mkdir -p "$sessions/$id-shadow"
                jq --arg id "$id-shadow" '.id=$id | .options.slug=$id |
                    .browser.runtime.conversationId=("conversation-"+$id)' "$sessions/$id/meta.json" > "$sessions/$id-shadow/meta.json"
            fi
            echo "Reattach with: oracle session $id"
            if [[ -n "${SESSION_ORACLE_VALID_OUTPUT:-}" ]]; then
                for i in $(seq 1 80); do echo "Line $i of the complete producer review answer."; done > "$out"
            else
                { for i in $(seq 1 80); do echo "Line $i of the partial producer review answer."; done
                  printf 'The next critical recommendation is incomplet'
                } > "$out"
            fi
            if [[ -n "${SESSION_ORACLE_RETRY:-}" && "$id" == "$slug" ]]; then
                if [[ -n "${SESSION_ORACLE_METADATA:-}" ]]; then
                    cp "$sessions/$id/meta.json" "$TEST_DIR/session-metadata.original.json"
                    case "$SESSION_ORACLE_METADATA" in
                        missing) mv "$sessions/$id/meta.json" "$sessions/$id/meta.retained.json" ;;
                        malformed) printf '{"id":' > "$sessions/$id/meta.json" ;;
                        binding)
                            jq 'del(.options.writeOutputPath)' "$sessions/$id/meta.json" > "$sessions/$id/changed.json"
                            cp "$sessions/$id/changed.json" "$sessions/$id/meta.json" ;;
                    esac
                fi
                if [[ "${SESSION_ORACLE_PUBLISH_ON_BACKOFF:-0}" == 1 ]]; then
                    # Publish the whole directory during backoff. A directory
                    # visible without metadata is now an immediate safety hold.
                    mv "$sessions/$id" "$TEST_DIR/session-awaiting-backoff"
                fi
                if [[ "${SESSION_ORACLE_BUSY_DIAGNOSTIC:-0}" == 1 ]]; then
                    printf 'ERROR: busy: a review was already accepted\n' >&2
                fi
                exit 7
            fi
            [[ -z "${SESSION_ORACLE_DELAY:-}" ]] || sleep "$SESSION_ORACLE_DELAY"
            if [[ "${SESSION_ORACLE_SIGNAL_OWNER:-0}" == 1 ]]; then
                kill -TERM "$PPID"
            fi
            if [[ -n "${SESSION_ORACLE_RELEASE:-}" ]]; then
                for i in {1..300}; do
                    [[ -e "$SESSION_ORACLE_RELEASE" ]] && break
                    sleep 0.1
                done
                [[ -e "$SESSION_ORACLE_RELEASE" ]] || exit 90
            fi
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
    if [[ "${SESSION_ORACLE_BLOCK_CAPTURE:-0}" == 1 ]]; then
        # A directory/non-directory collision fails for root and normal users.
        mkdir -p "${out%/*}/output.md/harvest.md"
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
    # A completed first session is held for recovery, even when the client
    # exits nonzero. Exercise a retryable first failure and a completed retry.
    export SESSION_ORACLE_NORMALIZED_SLUG=apr-retry-round SESSION_ORACLE_RETRY=1 SESSION_ORACLE_FIRST_STATE=error
    capture_streams "$APR_SCRIPT" run 1 --wait
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    grep -q 'session apr-retry-round-2 --harvest' "$TEST_DIR/session_oracle_calls"
    [[ $(grep -c '^Session Oracle args: session .* --harvest' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    grep -q 'Harvested from session apr-retry-round-2' .apr/rounds/default/round_1.md
    jq -e '.state=="finished" and .execution.attempts_count==2 and .execution.retries_count==1' .apr/rounds/default/round_1.meta.json
}

@test "submitted browser error: a positive submit marker overrides a busy diagnostic and prevents a duplicate" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=2 APR_INITIAL_BACKOFF=0
    export SESSION_ORACLE_NORMALIZED_SLUG=apr-submitted-error SESSION_ORACLE_STATE=error SESSION_ORACLE_PROMPT_SUBMITTED=true
    export SESSION_ORACLE_RETRY=1 SESSION_ORACLE_BUSY_DIAGNOSTIC=1 SESSION_ORACLE_VALID_OUTPUT=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    local ledger=.apr/rounds/default/round_1.meta.json run_id metadata
    jq -e '.state=="started" and .outcome.oracle_exit_code==7 and .execution.attempts_count==1 and
        .execution.retries_count==0 and .retry_guard.reason=="error_after_submission" and
        .retry_guard.candidates[0].submission_observed and .busy_refusal==null' "$ledger"
    run_id=$(jq -r .run_id "$ledger")
    capture_streams "$APR_SCRIPT" run 1 --force --wait --no-preflight
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    capture_streams "$APR_SCRIPT" robot result "run:default:$run_id" --compact
    jq -e '.data.status=="unresolved" and .data.submission_hold.reason=="error_after_submission"' <<< "$CAPTURED_STDOUT"
    [[ ! -e .apr/rounds/default/round_1.md && ! -e ".apr/runs/default/$run_id/terminal.meta.json" ]]

    metadata="${ORACLE_HOME_DIR:-$HOME/.oracle}/sessions/apr-submitted-error/meta.json"
    cp "$metadata" "$TEST_DIR/submitted-error.json"
    jq '.browser.runtime.conversationId="replacement"' "$TEST_DIR/submitted-error.json" > "$metadata"
    capture_streams "$APR_SCRIPT" robot recover "run:default:$run_id" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    ! grep -q -- ' --harvest --write-output ' "$TEST_DIR/session_oracle_calls"

    cp "$TEST_DIR/submitted-error.json" "$metadata"
    export SESSION_ORACLE_CAPTURE_STATE=running
    capture_streams "$APR_SCRIPT" robot recover "run:default:$run_id" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e .apr/rounds/default/round_1.md ]]
    export SESSION_ORACLE_CAPTURE_STATE=completed
    capture_streams "$APR_SCRIPT" robot recover "run:default:$run_id" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.new_producer_attempts==0' <<< "$CAPTURED_STDOUT"
    jq -e '.state=="finished" and .outcome.oracle_exit_code==7 and .execution.attempts_count==1' "$ledger"
    grep -q 'Harvested from session apr-submitted-error' .apr/rounds/default/round_1.md
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
}

@test "submitted browser error: a fingerprint and native zero block queue advancement and publication until harvest" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_NORMALIZED_SLUG=apr-errored-queue
    export SESSION_ORACLE_STATE=error SESSION_ORACLE_VALID_OUTPUT=1
    export SESSION_ORACLE_SUBMITTED_HASH=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/first-request.json"
    "$APR_SCRIPT" queue add 2 --json > "$TEST_DIR/second-request.json"
    capture_streams "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    local ledger=.apr/rounds/default/round_1.meta.json
    jq -e --arg hash "$SESSION_ORACLE_SUBMITTED_HASH" '.state=="started" and .outcome.oracle_exit_code==0 and
        .retry_guard.reason=="error_after_submission" and .retry_guard.candidates[0].submitted_prompt_hash==$hash' "$ledger"
    capture_streams "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    "$APR_SCRIPT" queue status --json | jq -e '.counts=={queued:1,running:1,done:0,failed:0,canceled:0}'
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    [[ ! -e .apr/rounds/default/round_1.md && ! -e .apr/rounds/default/round_2.md ]]
    export SESSION_ORACLE_STATE=completed
    capture_streams "$APR_SCRIPT" robot queue run --recover --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.counts=={queued:0,running:0,done:2,failed:0,canceled:0}' <<< "$CAPTURED_STDOUT"
    grep -q 'Harvested from session apr-errored-queue' .apr/rounds/default/round_1.md
    jq -e '.state=="finished" and .outcome.oracle_exit_code==0 and .execution.attempts_count==1' "$ledger"
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 2 ]]
}

@test "submitted browser error: a zero exit with a running session never publishes plausible partial bytes" {
    setup_session_oracle
    export SESSION_ORACLE_STATE=running SESSION_ORACLE_VALID_OUTPUT=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -eq 12 && ! -e .apr/rounds/default/round_1.md ]]
    jq -e '.state=="started" and .outcome.oracle_exit_code==0 and .retry_guard.status=="running"' .apr/rounds/default/round_1.meta.json
}

@test "submitted browser error: an explicit pre-submission failure still permits a transient retry" {
    setup_session_oracle
    export APR_MAX_RETRIES=2 APR_INITIAL_BACKOFF=0 SESSION_ORACLE_RETRY=1 SESSION_ORACLE_FIRST_STATE=error
    export SESSION_ORACLE_CONVERSATION=missing SESSION_ORACLE_PROMPT_SUBMITTED=false SESSION_ORACLE_VALID_OUTPUT=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.state=="finished" and .retry_guard==null and .execution.attempts_count==2 and
        .execution.retry_reasons==["oracle_error"]' .apr/rounds/default/round_1.meta.json
}

@test "retry: a disconnected running Oracle session blocks duplicate reviews and remains attachable" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=3 APR_INITIAL_BACKOFF=0
    export SESSION_ORACLE_NORMALIZED_SLUG=apr-disconnected-review SESSION_ORACLE_RETRY=1 SESSION_ORACLE_STATE=running
    capture_streams "$APR_SCRIPT" run 1 --wait
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    [[ $(grep -c 'Session Oracle args: --engine' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    [[ "$CAPTURED_STDERR" == *'APR_ERROR_CODE=busy'* && "$CAPTURED_STDERR" == *'apr attach run:default:'* ]]
    local record=.apr/rounds/default/round_1.meta.json run_id
    jq -e '.state=="started" and .finished_at==null and .outcome.ok==null and
        .outcome.oracle_exit_code==7 and .oracle_failure_kind=="session_running" and
        .execution.attempts_count==1 and .execution.retries_count==0 and
        .retry_guard.session_id=="apr-disconnected-review" and .retry_guard.status=="running"' "$record"
    run_id=$(jq -r .run_id "$record")
    [[ ! -e .apr/rounds/default/round_1.md && ! -e ".apr/runs/default/$run_id/terminal.meta.json" ]]
    [[ -s ".apr/runs/default/$run_id/output.md" ]]
    cp "$record" "$TEST_DIR/held-record.json"
    capture_streams "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e --arg id "$run_id" '.ok==false and .code=="busy" and .data.run_id==$id and
        .data.kind=="run_unresolved" and .data.attach_target==("run:default:"+$id)' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" run 1 --force --wait
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    [[ $(grep -c 'Session Oracle args: --engine' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    cmp "$record" "$TEST_DIR/held-record.json"
    capture_streams "$APR_SCRIPT" attach "run:default:$run_id"
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    grep -q 'session apr-disconnected-review --render' "$TEST_DIR/session_oracle_calls"
}

@test "retry: robot exposes an unresolved running session without certifying partial output" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=1 APR_INITIAL_BACKOFF=0
    export SESSION_ORACLE_NORMALIZED_SLUG=apr-robot-disconnected SESSION_ORACLE_RETRY=1 SESSION_ORACLE_STATE=running
    capture_streams "$APR_SCRIPT" robot run 1 --compact
    local run_id poll record=.apr/rounds/default/round_1.meta.json
    if [[ "$CAPTURED_STATUS" -eq 0 ]]; then
        # Startup is asynchronous: under load the worker may still be retaining
        # its session observation when the launcher returns. Completion is never
        # an acceptable acknowledgement of this deliberately partial review.
        jq -e '.ok and .data.status=="running" and .data.run_id!=null' <<< "$CAPTURED_STDOUT"
    else
        if [[ "$CAPTURED_STATUS" -ne 12 ]]; then
            printf 'Unexpected robot status %s\n%s\n%s\n' "$CAPTURED_STATUS" "$CAPTURED_STDOUT" "$CAPTURED_STDERR" >&2
            return 1
        fi
        jq -e '.ok==false and .code=="busy" and .data.reason=="oracle_session_running" and
            .data.busy and .data.status=="unresolved" and .data.oracle_exit==7 and
            .data.session_id=="apr-robot-disconnected" and .data.run_id!=null and
            .data.attach_target==("run:default:"+.data.run_id)' <<< "$CAPTURED_STDOUT"
    fi
    run_id=$(jq -r .data.run_id <<< "$CAPTURED_STDOUT")
    for ((poll=0;poll<200;poll++)); do
        if jq -e '.retry_guard!=null or .state!="started"' "$record" >/dev/null 2>&1; then break; fi
        sleep 0.05
    done
    [[ $(grep -c 'Session Oracle args: --engine' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    jq -e '.state=="started" and .outcome.ok==null and .outcome.oracle_exit_code==7 and
        .execution.attempts_count==1 and .execution.retries_count==0 and
        .retry_guard.session_id=="apr-robot-disconnected" and .oracle_failure_kind=="session_running"' "$record"
    [[ ! -e .apr/rounds/default/round_1.md && ! -e ".apr/runs/default/$run_id/terminal.meta.json" ]]
    capture_streams "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e --arg id "$run_id" '.ok==false and .code=="busy" and .data.run_id==$id and
        .data.busy and .data.attach_target==("run:default:"+$id)' <<< "$CAPTURED_STDOUT"
    [[ $(grep -c 'Session Oracle args: --engine' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
}

@test "retry: session metadata arriving during backoff prevents the next producer launch" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=3 APR_INITIAL_BACKOFF=1
    export SESSION_ORACLE_NORMALIZED_SLUG=apr-late-disconnected SESSION_ORACLE_RETRY=1 SESSION_ORACLE_STATE=running
    export SESSION_ORACLE_PUBLISH_ON_BACKOFF=1
    local sleep_command
    sleep_command=$(command -v sleep)
    export SESSION_ORACLE_REAL_SLEEP="$sleep_command"
    cat > "$TEST_DIR/session_oracle/sleep" <<'EOF'
#!/usr/bin/env bash
metadata="${ORACLE_HOME_DIR:-$HOME/.oracle}/sessions/$SESSION_ORACLE_NORMALIZED_SLUG"
if [[ "${1:-}" == 1 && -d "$TEST_DIR/session-awaiting-backoff" ]]; then
    mv "$TEST_DIR/session-awaiting-backoff" "$metadata"
    exit 0
fi
exec "$SESSION_ORACLE_REAL_SLEEP" "$@"
EOF
    chmod +x "$TEST_DIR/session_oracle/sleep"
    capture_streams "$APR_SCRIPT" run 1 --wait
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    [[ "$CAPTURED_STDERR" == *'Retrying in 1s'* ]]
    [[ $(grep -c 'Session Oracle args: --engine' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    jq -e '.state=="started" and .execution.attempts_count==1 and .execution.retries_count==0 and
        .retry_guard.session_id=="apr-late-disconnected" and .outcome.oracle_exit_code==7' .apr/rounds/default/round_1.meta.json
    [[ ! -e .apr/rounds/default/round_1.md ]]
}

@test "retry: detached no-retry execution retains an unresolved session instead of a terminal failure" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0
    export SESSION_ORACLE_NORMALIZED_SLUG=apr-detached-disconnected SESSION_ORACLE_RETRY=1 SESSION_ORACLE_STATE=running
    capture_streams "$APR_SCRIPT" run 1 --no-retry
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    [[ "$CAPTURED_STDERR" == *'APR_ERROR_CODE=busy'* && "$CAPTURED_STDERR" == *'apr attach run:default:'* ]]
    jq -e '.state=="started" and .outcome.oracle_exit_code==7 and .execution.attempts_count==1' .apr/rounds/default/round_1.meta.json
    [[ ! -e .apr/rounds/default/round_1.md ]]
    [[ $(grep -c 'Session Oracle args: --engine' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
}

@test "retry: queued running-session disconnect holds later work across controller restarts" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=3 APR_INITIAL_BACKOFF=0
    export SESSION_ORACLE_NORMALIZED_SLUG=apr-queue-disconnected SESSION_ORACLE_RETRY=1 SESSION_ORACLE_STATE=running
    "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/first-request.json"
    "$APR_SCRIPT" queue add 2 --json > "$TEST_DIR/second-request.json"
    capture_streams "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e '.ok==false and .code=="busy"' <<< "$CAPTURED_STDOUT"
    [[ $(grep -c 'Session Oracle args: --engine' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    capture_streams "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    [[ $(grep -c 'Session Oracle args: --engine' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    "$APR_SCRIPT" queue status --json | jq -e '.counts=={queued:1,running:1,done:0,failed:0,canceled:0}'
    jq -e '.state=="started" and .outcome.ok==null and .queue_entry_id!=null' .apr/rounds/default/round_1.meta.json
    [[ ! -e .apr/rounds/default/round_1.md && ! -e .apr/rounds/default/round_2.md ]]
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

    export TEST_DIR APR_MAX_RETRIES=3 APR_INITIAL_BACKOFF=0

    capture_streams "$APR_SCRIPT" run 1 --wait

    log_test_actual "exit code" "$CAPTURED_STATUS"
    log_test_actual "stderr" "$CAPTURED_STDERR"

    [[ "$CAPTURED_STATUS" -eq 0 ]]
    [[ "$CAPTURED_STDERR" == *"Attempt 1/3 failed"* ]]
    [[ "$CAPTURED_STDERR" == *"Retrying in 0s"* ]]
    [[ $(wc -l < "$TEST_DIR/flaky-producers") -eq 2 ]]
    jq -e '.state=="finished" and .outcome.ok and .execution.attempts_count==2 and .execution.retries_count==1' .apr/rounds/default/round_1.meta.json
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
    setup_session_oracle
    export SESSION_ORACLE_RELEASE="$TEST_DIR/release-producer" SESSION_ORACLE_VALID_OUTPUT=1

    capture_streams "$APR_SCRIPT" run 1 -w default
    log_test_actual "first exit code" "$CAPTURED_STATUS"
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local ledger=.apr/rounds/default/round_1.meta.json run_id
    run_id=$(jq -er .run_id "$ledger")

    capture_streams "$APR_SCRIPT" run 1 -w default
    log_test_actual "second exit code" "$CAPTURED_STATUS"
    log_test_actual "second stderr" "$CAPTURED_STDERR"
    : > "$SESSION_ORACLE_RELEASE"
    [[ "$CAPTURED_STATUS" -eq 12 && "$CAPTURED_STDERR" == *"APR_ERROR_CODE=busy"* ]]
    wait_for_recovery_terminal 1
    jq -e --arg id "$run_id" '.run_id==$id and .state=="finished" and .execution.attempts_count==1' "$ledger"
    [[ $(grep -c '^Session Oracle args: --engine' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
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

# Hold only the launcher's short startup polls until this real fixture worker
# publishes its terminal record. Slow hosts must exercise immediate completion
# deterministically without extending production waits or replacing finalizers.
hold_launcher_for_terminal() {
    APR_LAUNCH_TEST_REAL_SLEEP=$(command -v sleep)
    export APR_LAUNCH_TEST_REAL_SLEEP
    local bin_dir="$TEST_DIR/launch-observer"
    mkdir -p "$bin_dir"
    cat > "$bin_dir/sleep" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == 0.05 ]]; then
    deadline=$((SECONDS + 60))
    while ((SECONDS < deadline)); do
        for terminal in .apr/runs/default/round_1.*/terminal.meta.json; do
            if [[ -s "$terminal" ]]; then exec "$APR_LAUNCH_TEST_REAL_SLEEP" "$@"; fi
        done
        "$APR_LAUNCH_TEST_REAL_SLEEP" 0.01
    done
fi
exec "$APR_LAUNCH_TEST_REAL_SLEEP" "$@"
EOF
    chmod +x "$bin_dir/sleep"
    export PATH="$bin_dir:$PATH"
}

@test "launch completion: detached human preserves a real recovery storage failure" {
    setup_session_oracle
    hold_launcher_for_terminal
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_BLOCK_CAPTURE=1
    capture_streams "$APR_SCRIPT" run 1 --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    [[ "$CAPTURED_STDERR" == *"APR_ERROR_CODE=config_error"* ]]
    [[ "$CAPTURED_STDERR" != *"process failed to start"* ]]
    local ledger=.apr/rounds/default/round_1.meta.json run_id
    jq -e '.state=="failed" and .outcome.code=="config_error" and .outcome.exit_code==4 and
        .outcome.oracle_exit_code==0 and .execution.attempts_count==1' "$ledger"
    run_id=$(jq -r .run_id "$ledger")
    [[ "$CAPTURED_STDERR" == *"run:default:$run_id"* ]]
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    [[ $(grep -c -- ' --harvest --write-output ' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
}

@test "launch completion: robot preserves terminal code exit and exact result reference" {
    setup_session_oracle
    hold_launcher_for_terminal
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_BLOCK_CAPTURE=1
    capture_streams "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="config_error" and .data.status=="failed" and .data.terminal and
        .data.worker_exit_code==4 and .data.outcome.exit_code==4 and .data.outcome.oracle_exit_code==0 and
        .data.execution.attempts_count==1 and .data.result_target==.data.attach_target and
        .data.result_target==("run:default:"+.data.run_id) and (.data.log_file|type=="string")' <<< "$CAPTURED_STDOUT"
    local launch="$CAPTURED_STDOUT" target
    target=$(jq -r .data.result_target <<< "$launch")
    capture_streams "$APR_SCRIPT" robot result "$target" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e --argjson launch "$launch" '.code==$launch.code and .data.run_id==$launch.data.run_id and
        .data.outcome==$launch.data.outcome and .data.execution==$launch.data.execution' <<< "$CAPTURED_STDOUT"
}

@test "launch completion: robot preserves a real worker signal and retained execution" {
    setup_session_oracle
    hold_launcher_for_terminal
    # Error metadata provides no useful submitted session to retain. A signal
    # with a running/completed session is covered separately below.
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_SIGNAL_OWNER=1 SESSION_ORACLE_VALID_OUTPUT=1 SESSION_ORACLE_STATE=error
    capture_streams "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 143 ]]
    jq -e '.ok==false and .code=="internal_error" and .data.terminal and .data.status=="failed" and
        .data.worker_exit_code==143 and .data.outcome.exit_code==143 and .data.outcome.oracle_exit_code==null and
        .data.execution.attempts_count==1 and
        .data.result_target==("run:default:"+.data.run_id)' <<< "$CAPTURED_STDOUT"
    local target; target=$(jq -r .data.result_target <<< "$CAPTURED_STDOUT")
    capture_streams "$APR_SCRIPT" robot result "$target" --compact
    [[ "$CAPTURED_STATUS" -eq 143 ]]
    jq -e '.data.outcome.exit_code==143 and .data.outcome.oracle_exit_code==null and
        .data.execution.attempts_count==1' <<< "$CAPTURED_STDOUT"
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
}

@test "launch completion: unavailable or invalid evidence cannot become a startup failure or success" {
    load_apr_functions
    capture_streams apr_launch_result_data default round_1.missing 137
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.code=="config_error" and .exit_code==4 and .data.status=="evidence_unavailable" and
        .data.terminal==false and .data.worker_exit_code==137 and .data.result_target=="run:default:round_1.missing"' <<< "$CAPTURED_STDOUT"
    printf '{"state":"finished"}\n' > .apr/rounds/default/round_1.meta.json
    local before; before=$(document_sha256_stdin < .apr/rounds/default/round_1.meta.json)
    capture_streams apr_launch_result_data default round_1.missing 0
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.code=="config_error" and .exit_code==4 and .data.status=="evidence_unavailable" and
        .data.worker_exit_code==0 and .data.terminal==false' <<< "$CAPTURED_STDOUT"
    [[ "$before" == "$(document_sha256_stdin < .apr/rounds/default/round_1.meta.json)" && ! -d .apr/runs ]]
}

# Exercise the human CLI through a pseudo-terminal. script(1) on util-linux
# mirrors both input and stderr to the terminal and propagates the child status.
confirm_tty() {
    local answer="$1"
    shift
    command -v script >/dev/null || skip "script(1) unavailable"
    script --version 2>/dev/null | grep -q util-linux || skip "util-linux script(1) required"
    local command
    printf -v command '%q ' bash "$APR_SCRIPT" "$@"
    printf '%s\n' "$answer" | script -qec "$command" /dev/null
}

@test "run --confirm: declining shows the resolved bundle and leaves existing review evidence intact" {
    printf 'original review\n' > .apr/rounds/default/round_1.md
    cat > "$TEST_DIR/bin/oracle" <<'EOF'
#!/usr/bin/env bash
printf 'unexpected Oracle invocation\n' >> "$TEST_DIR/provider_calls"
exit 91
EOF
    run confirm_tty n run 1 --force --confirm --wait
    [ "$status" -eq 130 ]
    [[ "$output" == *'Start this review?'* ]]
    [[ "$output" == *'SPECIFICATION.md'* && "$output" == *'sha256='* ]]
    [[ ! -e "$TEST_DIR/provider_calls" && ! -e .apr/rounds/default/round_1.meta.json ]]
    [[ $(cat .apr/rounds/default/round_1.md) == 'original review' ]]
    local receipt=(.apr/confirmations/default/round_1.*)
    jq -e '.confirm_enabled and .user_confirmed==false and .round==1 and .workflow=="default"' "${receipt[0]}"
}

@test "run --confirm: approved prompt hash matches retained producer bytes and metrics" {
    export MOCK_ORACLE_WRITE_OUTPUT=1
    run confirm_tty y run 1 --confirm --wait --no-preflight --no-retry
    [ "$status" -eq 0 ]
    local ledger=.apr/rounds/default/round_1.meta.json
    jq -e '.state=="finished" and .launch_confirmation.user_confirmed and
           .launch_confirmation.prompt_sha256==.inputs.prompt_hash and .launch_confirmation.at!=null' "$ledger"
    local hash
    hash=$(jq -r .inputs.prompt_hash "$ledger")
    [[ "$output" == *"$hash"* ]]
    jq -e --slurpfile ledger "$ledger" '
        .rounds[0].launch_confirmation==$ledger[0].launch_confirmation
    ' .apr/analytics/default/metrics.json
}

@test "run --confirm: unattended and robot invocations refuse an interactive launch immediately" {
    run bash "$APR_SCRIPT" run 1 --confirm </dev/null
    [ "$status" -eq 2 ]
    [[ "$output" == *"requires interactive"* ]]
    run bash "$APR_SCRIPT" robot run 1 --confirm --compact </dev/null
    [ "$status" -eq 2 ]
    [[ "$output" == *'usage_error'* ]]
    [ ! -e .apr/rounds/default/round_1.meta.json ]
}

@test "interrupted producer: a retry never inherits the previous native exit" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=2 APR_INITIAL_BACKOFF=0
    export SESSION_ORACLE_RETRY=1 SESSION_ORACLE_FIRST_STATE=error SESSION_ORACLE_STATE=error SESSION_ORACLE_SIGNAL_OWNER=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -eq 143 ]]
    local ledger=.apr/rounds/default/round_1.meta.json run_id
    jq -e '.state=="failed" and .outcome.code=="internal_error" and .outcome.exit_code==143 and
        .outcome.oracle_exit_code==null and .execution.attempts_count==2 and
        .execution.retries_count==1 and .execution.retry_reasons==["oracle_error"]' "$ledger"
    run_id=$(jq -r .run_id "$ledger")
    cmp "$ledger" ".apr/runs/default/$run_id/terminal.meta.json"
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 2 ]]
    [[ ! -e .apr/rounds/default/round_1.md ]]
}

check_interrupted_session_hold() {
    local session_state="$1" ledger=.apr/rounds/default/round_1.meta.json run_id metadata
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_SIGNAL_OWNER=1
    export SESSION_ORACLE_STATE="$session_state" SESSION_ORACLE_NORMALIZED_SLUG=apr-interrupted-review
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 143 ]]
    jq -e --arg state "$session_state" '.state=="started" and .outcome.ok==null and .outcome.exit_code==null and
        .outcome.oracle_exit_code==null and .execution.attempts_count==1 and .execution.retries_count==0 and
        .oracle_failure_kind==("session_"+$state) and .retry_guard.status==$state and
        .retry_guard.session_id=="apr-interrupted-review"' "$ledger"
    run_id=$(jq -r .run_id "$ledger")
    [[ ! -e .apr/rounds/default/round_1.md && ! -e ".apr/runs/default/$run_id/terminal.meta.json" ]]
    cp "$ledger" "$TEST_DIR/interrupted-held.json"

    capture_streams "$APR_SCRIPT" run 1 --force --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    capture_streams "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e --arg id "$run_id" '.ok==false and .code=="busy" and .data.run_id==$id and
        .data.kind=="run_unresolved" and .data.attach_target==("run:default:"+$id)' <<< "$CAPTURED_STDOUT"
    cmp "$ledger" "$TEST_DIR/interrupted-held.json"
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]

    metadata="${ORACLE_HOME_DIR:-$HOME/.oracle}/sessions/apr-interrupted-review/meta.json"
    jq '.status="completed"' "$metadata" > "$TEST_DIR/interrupted-completed.json"
    cp "$TEST_DIR/interrupted-completed.json" "$metadata"
    capture_streams "$APR_SCRIPT" robot recover "run:default:$run_id" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .code=="ok" and .data.new_producer_attempts==0' <<< "$CAPTURED_STDOUT"
    jq -e --arg id "$run_id" '.run_id==$id and .state=="finished" and .outcome.exit_code==0 and
        .outcome.oracle_exit_code==null and .execution.attempts_count==1 and .execution.retries_count==0 and
        .recovery.status=="recovered" and .recovery.oracle_exit_code==0 and .recovery.producer_exit_unobserved' "$ledger"
    cmp "$ledger" ".apr/runs/default/$run_id/terminal.meta.json"
    grep -q 'Harvested from session apr-interrupted-review' .apr/rounds/default/round_1.md
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    [[ $(grep -c -- ' --harvest --write-output ' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
}

@test "interrupted producer: a running review remains held and recovers without another submission" {
    check_interrupted_session_hold running
}

@test "interrupted producer: a completed conversation remains held and recovers without another submission" {
    check_interrupted_session_hold completed
}

@test "interrupted producer: queue restarts retain the review and recover before later work" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_SIGNAL_OWNER=1 SESSION_ORACLE_STATE=running
    export SESSION_ORACLE_NORMALIZED_SLUG=apr-interrupted-queue
    "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/interrupted-first-request.json"
    "$APR_SCRIPT" queue add 2 --json > "$TEST_DIR/interrupted-second-request.json"
    capture_streams "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e '.ok==false and .code=="busy"' <<< "$CAPTURED_STDOUT"
    local ledger=.apr/rounds/default/round_1.meta.json run_id metadata
    run_id=$(jq -r .run_id "$ledger")
    jq -e '.state=="started" and .outcome.oracle_exit_code==null and .execution.attempts_count==1 and
        .queue_entry_id!=null and .retry_guard.session_id=="apr-interrupted-queue" and
        .retry_guard.status=="running"' "$ledger"
    capture_streams "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    "$APR_SCRIPT" queue status --json | jq -e '.counts=={queued:1,running:1,done:0,failed:0,canceled:0}'
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    [[ ! -e .apr/rounds/default/round_1.md && ! -e .apr/rounds/default/round_2.md ]]

    metadata="${ORACLE_HOME_DIR:-$HOME/.oracle}/sessions/apr-interrupted-queue/meta.json"
    jq '.status="completed"' "$metadata" > "$TEST_DIR/interrupted-queue-completed.json"
    cp "$TEST_DIR/interrupted-queue-completed.json" "$metadata"
    export SESSION_ORACLE_SIGNAL_OWNER=0 SESSION_ORACLE_STATE=completed SESSION_ORACLE_VALID_OUTPUT=1
    capture_streams "$APR_SCRIPT" robot queue run --recover --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.counts=={queued:0,running:0,done:2,failed:0,canceled:0}' <<< "$CAPTURED_STDOUT"
    jq -e --arg id "$run_id" '.run_id==$id and .state=="finished" and .outcome.oracle_exit_code==null and
        .execution.attempts_count==1 and .recovery.producer_exit_unobserved' "$ledger"
    jq -e '.state=="finished" and .outcome.oracle_exit_code==0 and .execution.attempts_count==1' .apr/rounds/default/round_2.meta.json
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 2 ]]
    [[ $(grep -c -- ' --harvest --write-output ' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    grep -q 'Harvested from session apr-interrupted-queue' .apr/rounds/default/round_1.md
}

@test "interrupted producer: terminal publication keeps its recorded success across a late signal" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_VALID_OUTPUT=1
    export APR_SIGNAL_REAL_LN
    APR_SIGNAL_REAL_LN=$(command -v ln)
    cat > "$TEST_DIR/session_oracle/ln" <<'EOF'
#!/usr/bin/env bash
case "${!#}" in
    */terminal.meta.json)
        if [[ ! -e "$TEST_DIR/terminal-link-signaled" ]]; then
            touch "$TEST_DIR/terminal-link-signaled"
            kill -TERM "$PPID"
            # The canonical outcome is already finished. Interrupt before
            # creating its private link, then permit cleanup to repair it.
            exit 73
        fi ;;
esac
exec "$APR_SIGNAL_REAL_LN" "$@"
EOF
    chmod +x "$TEST_DIR/session_oracle/ln"
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 143 && -f "$TEST_DIR/terminal-link-signaled" ]]
    local ledger=.apr/rounds/default/round_1.meta.json run_id
    jq -e '.state=="finished" and .outcome.ok and .outcome.exit_code==0 and .outcome.oracle_exit_code==0 and
        .execution.attempts_count==1 and .retry_guard==null' "$ledger"
    run_id=$(jq -r .run_id "$ledger")
    cmp "$ledger" ".apr/runs/default/$run_id/terminal.meta.json"
    capture_streams "$APR_SCRIPT" robot result "run:default:$run_id" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .code=="ok" and .data.terminal and .data.status=="completed" and
        .data.output_verified and .data.outcome.exit_code==0 and .data.outcome.oracle_exit_code==0' <<< "$CAPTURED_STDOUT"
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
}

@test "uncertain submission: completed metadata without a conversation never launches a duplicate review" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=2 APR_INITIAL_BACKOFF=0
    export SESSION_ORACLE_RETRY=1 SESSION_ORACLE_VALID_OUTPUT=1 SESSION_ORACLE_CONVERSATION=missing
    export SESSION_ORACLE_NORMALIZED_SLUG=apr-incomplete-conversation
    export SESSION_ORACLE_SUBMITTED_HASH=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight
    local producers ledger=.apr/rounds/default/round_1.meta.json run_id metadata
    producers=$(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls")
    if [[ "$producers" -ne 1 ]]; then
        printf 'Expected one paid producer, observed %s (CLI exit %s)\n' "$producers" "$CAPTURED_STATUS" >&2
        return 1
    fi
    [[ "$CAPTURED_STATUS" -eq 12 && "$CAPTURED_STDERR" == *'APR_ERROR_CODE=busy'* ]]
    jq -e '.state=="started" and .outcome.oracle_exit_code==7 and .outcome.ok==null and
        .execution.attempts_count==1 and .execution.retries_count==0 and
        .oracle_failure_kind=="session_uncertain" and .retry_guard.status=="uncertain" and
        .retry_guard.reason=="conversation_unavailable" and
        .retry_guard.session_id=="apr-incomplete-conversation" and
        .retry_guard.candidates[0].status=="completed"' "$ledger"
    run_id=$(jq -r .run_id "$ledger")
    [[ ! -e .apr/rounds/default/round_1.md && ! -e ".apr/runs/default/$run_id/terminal.meta.json" ]]
    cp "$ledger" "$TEST_DIR/uncertain-held.json"
    capture_streams "$APR_SCRIPT" run 1 --force --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    capture_streams "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    capture_streams "$APR_SCRIPT" robot run-status "run:default:$run_id" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.status=="unresolved" and .data.submission_hold.reason=="conversation_unavailable" and
        .data.submission_hold.candidates[0].session_id=="apr-incomplete-conversation"' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" run-status "run:default:$run_id"
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *'Submission hold: conversation_unavailable'* ]]
    [[ "$CAPTURED_STDERR" == *'Candidate: apr-incomplete-conversation (completed,'* ]]
    [[ "$CAPTURED_STDERR" == *'apr attach <session-id>'* && "$CAPTURED_STDERR" != *'Inspect: apr attach run:'* ]]
    capture_streams "$APR_SCRIPT" robot recover "run:default:$run_id" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    cmp "$ledger" "$TEST_DIR/uncertain-held.json"
    ! grep -q -- ' --harvest --write-output ' "$TEST_DIR/session_oracle_calls"

    metadata="${ORACLE_HOME_DIR:-$HOME/.oracle}/sessions/apr-incomplete-conversation/meta.json"
    local original_session="${metadata%/*}" sessions="${metadata%/*/*}"
    cp "$metadata" "$TEST_DIR/original-incomplete-metadata.json"
    mv "$original_session" "$TEST_DIR/original-incomplete-session"
    mkdir -p "$sessions/substitute-session"
    jq '.id="substitute-session" | .browser.runtime.conversationId="substitute-conversation"' \
        "$TEST_DIR/original-incomplete-metadata.json" > "$sessions/substitute-session/meta.json"
    capture_streams "$APR_SCRIPT" robot recover "run:default:$run_id" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    mv "$sessions/substitute-session" "$TEST_DIR/rejected-substitute-session"
    mv "$TEST_DIR/original-incomplete-session" "$original_session"
    jq '(.createdAt |= sub("[.]000Z$";".123Z")) | .browser.runtime.conversationId="recreated-conversation"' \
        "$TEST_DIR/original-incomplete-metadata.json" > "$metadata"
    capture_streams "$APR_SCRIPT" robot recover "run:default:$run_id" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq '.browser.runtime.conversationId="conversation-apr-incomplete-conversation" |
        .browser.runtime.submittedPromptHash="changed-prompt"' "$TEST_DIR/original-incomplete-metadata.json" > "$metadata"
    capture_streams "$APR_SCRIPT" robot recover "run:default:$run_id" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    cmp "$ledger" "$TEST_DIR/uncertain-held.json"
    ! grep -q -- ' --harvest --write-output ' "$TEST_DIR/session_oracle_calls"
    jq '.browser.runtime.conversationId="conversation-apr-incomplete-conversation"' \
        "$TEST_DIR/original-incomplete-metadata.json" > "$TEST_DIR/complete-conversation.json"
    cp "$TEST_DIR/complete-conversation.json" "$metadata"
    capture_streams "$APR_SCRIPT" robot recover "run:default:$run_id" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.new_producer_attempts==0' <<< "$CAPTURED_STDOUT"
    jq -e --arg id "$run_id" '.run_id==$id and .state=="finished" and .outcome.oracle_exit_code==7 and
        .execution.attempts_count==1 and .execution.retries_count==0 and .recovery.status=="recovered"' "$ledger"
    capture_streams "$APR_SCRIPT" robot run-status "run:default:$run_id" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.status=="completed" and .data.submission_hold==null' <<< "$CAPTURED_STDOUT"
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    [[ $(grep -c -- ' --harvest --write-output ' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
}

check_uncertain_ambiguity() {
    local kind="$1" ledger=.apr/rounds/default/round_1.meta.json run_id sessions metadata
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=2 APR_INITIAL_BACKOFF=0
    export SESSION_ORACLE_RETRY=1 SESSION_ORACLE_VALID_OUTPUT=1 SESSION_ORACLE_NORMALIZED_SLUG=apr-ambiguous-review
    if [[ "$kind" == session_ambiguous ]]; then
        export SESSION_ORACLE_SECOND_SESSION=1
    else
        export SESSION_ORACLE_CONVERSATION=ambiguous
    fi
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    jq -e --arg kind "$kind" '.state=="started" and .outcome.oracle_exit_code==7 and .outcome.ok==null and
        .execution.attempts_count==1 and .execution.retries_count==0 and
        .retry_guard.status=="uncertain" and .retry_guard.reason==$kind' "$ledger"
    run_id=$(jq -r .run_id "$ledger")
    cp "$ledger" "$TEST_DIR/ambiguous-held.json"
    sessions="${ORACLE_HOME_DIR:-$HOME/.oracle}/sessions"
    metadata="$sessions/apr-ambiguous-review/meta.json"
    if [[ "$kind" == session_ambiguous ]]; then
        jq -e '.retry_guard.session_id==null and (.retry_guard.candidates|length)==2' "$ledger"
        mv "$sessions/apr-ambiguous-review-shadow" "$TEST_DIR/disappeared-session"
    else
        jq -e '.retry_guard.candidates[0].conversation_ids|length==2' "$ledger"
        jq 'del(.browser.harvest)' "$metadata" > "$TEST_DIR/sole-conversation.json"
        cp "$TEST_DIR/sole-conversation.json" "$metadata"
    fi
    # Disappearance of a competing identity never proves which was submitted.
    capture_streams "$APR_SCRIPT" robot recover "run:default:$run_id" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    capture_streams "$APR_SCRIPT" attach "run:default:$run_id"
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    ! grep -q -- ' --harvest --write-output ' "$TEST_DIR/session_oracle_calls"
    ! grep -q '^Session Oracle args: session .* --render' "$TEST_DIR/session_oracle_calls"
    cmp "$ledger" "$TEST_DIR/ambiguous-held.json"

    # An unavailable ledger cannot make automatic attachment permissive.
    mv "$ledger" "$TEST_DIR/temporarily-missing-ledger.json"
    capture_streams "$APR_SCRIPT" attach "run:default:$run_id"
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    ! grep -q '^Session Oracle args: session .* --render' "$TEST_DIR/session_oracle_calls"
    mv "$TEST_DIR/temporarily-missing-ledger.json" "$ledger"
    capture_streams "$APR_SCRIPT" run 1 --force --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    # Explicit session selection remains an operator action, never an implicit
    # resolution of the run's uncertainty or permission for another producer.
    capture_streams "$APR_SCRIPT" attach apr-ambiguous-review
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    cmp "$ledger" "$TEST_DIR/ambiguous-held.json"
}

@test "uncertain submission: disappearing session candidates cannot authorize recovery or automatic attachment" {
    check_uncertain_ambiguity session_ambiguous
}

@test "uncertain submission: conflicting conversation evidence remains held after it becomes unique" {
    check_uncertain_ambiguity conversation_ambiguous
}

@test "uncertain submission: busy diagnostics do not defer or retry an already submitted review" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=2 APR_INITIAL_BACKOFF=0 APR_BUSY_WAIT_SECONDS=0
    export SESSION_ORACLE_RETRY=1 SESSION_ORACLE_CONVERSATION=missing SESSION_ORACLE_BUSY_DIAGNOSTIC=1
    capture_streams "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    if [[ "$CAPTURED_STATUS" -eq 0 ]]; then
        jq -e '.ok and .code=="ok" and .data.status=="running"' <<< "$CAPTURED_STDOUT"
    else
        [[ "$CAPTURED_STATUS" -eq 12 ]]
        jq -e '.ok==false and .code=="busy" and .data.status=="unresolved"' <<< "$CAPTURED_STDOUT"
    fi
    local target
    target=$(jq -er '.data.result_target' <<< "$CAPTURED_STDOUT")
    [[ "$target" == run:default:round_1.* ]]
    capture_streams "$APR_SCRIPT" robot result "$target" --wait --timeout 30 --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e '.ok==false and .code=="busy" and .data.status=="unresolved" and
        .data.submission_hold.reason=="conversation_unavailable" and .data.outcome.oracle_exit_code==7' <<< "$CAPTURED_STDOUT"
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    jq -e '.state=="started" and .outcome.oracle_exit_code==7 and .retry_guard.status=="uncertain" and
        .admission_refusals==null and .deferred_queue_entry_id==null and .execution.attempts_count==1' .apr/rounds/default/round_1.meta.json
    "$APR_SCRIPT" queue status --json | jq -e '.counts=={queued:0,running:0,done:0,failed:0,canceled:0}'
}

@test "uncertain submission: delayed incomplete metadata prevents the retry after backoff" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=2 APR_INITIAL_BACKOFF=1
    export SESSION_ORACLE_RETRY=1 SESSION_ORACLE_CONVERSATION=missing SESSION_ORACLE_PUBLISH_ON_BACKOFF=1
    export SESSION_ORACLE_NORMALIZED_SLUG=apr-late-uncertain SESSION_ORACLE_REAL_SLEEP
    SESSION_ORACLE_REAL_SLEEP=$(command -v sleep)
    cat > "$TEST_DIR/session_oracle/sleep" <<'EOF'
#!/usr/bin/env bash
metadata="${ORACLE_HOME_DIR:-$HOME/.oracle}/sessions/$SESSION_ORACLE_NORMALIZED_SLUG"
if [[ "${1:-}" == 1 && -d "$TEST_DIR/session-awaiting-backoff" ]]; then
    mv "$TEST_DIR/session-awaiting-backoff" "$metadata"
    exit 0
fi
exec "$SESSION_ORACLE_REAL_SLEEP" "$@"
EOF
    chmod +x "$TEST_DIR/session_oracle/sleep"
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -eq 12 && "$CAPTURED_STDERR" == *'Retrying in 1s'* ]]
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    jq -e '.state=="started" and .outcome.oracle_exit_code==7 and .execution.attempts_count==1 and
        .execution.retries_count==0 and .execution.retry_reasons==[] and
        .retry_guard.reason=="conversation_unavailable"' .apr/rounds/default/round_1.meta.json
}

@test "uncertain submission: an interrupted client retains uncertainty without inventing a native exit" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 SESSION_ORACLE_CONVERSATION=missing SESSION_ORACLE_SIGNAL_OWNER=1
    capture_streams "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 143 ]]
    jq -e '.state=="started" and .outcome.oracle_exit_code==null and .outcome.exit_code==null and
        .execution.attempts_count==1 and .retry_guard.reason=="conversation_unavailable"' .apr/rounds/default/round_1.meta.json
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
}

@test "uncertain submission: queue restart and explicit retry preserve the held review and later requests" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=2 APR_INITIAL_BACKOFF=0 APR_BUSY_WAIT_SECONDS=0
    export SESSION_ORACLE_RETRY=1 SESSION_ORACLE_CONVERSATION=ambiguous SESSION_ORACLE_BUSY_DIAGNOSTIC=1
    "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/uncertain-first-request.json"
    "$APR_SCRIPT" queue add 2 --json > "$TEST_DIR/uncertain-second-request.json"
    local entry
    entry=$(jq -r .entry_id "$TEST_DIR/uncertain-first-request.json")
    capture_streams "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    capture_streams "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    capture_streams "$APR_SCRIPT" robot queue retry "$entry" --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    "$APR_SCRIPT" queue status --json | jq -e '.counts=={queued:1,running:1,done:0,failed:0,canceled:0}'
    jq -e '.state=="started" and .outcome.oracle_exit_code==7 and .execution.attempts_count==1 and
        .retry_guard.reason=="conversation_ambiguous" and .admission_refusals==null' .apr/rounds/default/round_1.meta.json
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    [[ ! -e .apr/rounds/default/round_1.md && ! -e .apr/rounds/default/round_2.md ]]
}

# An unparseable or unpublished session is evidence of uncertain submission,
# not evidence that it belongs to this run. Never infer a recovery identity from
# later metadata after the producer's initial attribution was unavailable.
check_unbound_metadata_hold() {
    local mode="$1" reason="$2" ledger=.apr/rounds/default/round_1.meta.json producers run_id metadata reference
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=2 APR_INITIAL_BACKOFF=0
    export SESSION_ORACLE_RETRY=1 SESSION_ORACLE_VALID_OUTPUT=1
    export SESSION_ORACLE_METADATA="$mode" SESSION_ORACLE_NORMALIZED_SLUG=apr-unattributed-review
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight
    producers=$(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls")
    if [[ "$producers" -ne 1 ]]; then
        printf 'Expected one paid producer with %s metadata, observed %s (CLI exit %s)\n' \
            "$mode" "$producers" "$CAPTURED_STATUS" >&2
        return 1
    fi
    [[ "$CAPTURED_STATUS" -eq 12 && "$CAPTURED_STDERR" == *'APR_ERROR_CODE=busy'* ]]
    jq -e --arg reason "$reason" '.state=="started" and .outcome.oracle_exit_code==7 and .outcome.ok==null and
        .execution.attempts_count==1 and .execution.retries_count==0 and
        .oracle_failure_kind=="session_uncertain" and .retry_guard.status=="uncertain" and
        .retry_guard.reason=="session_metadata_unavailable" and .retry_guard.session_id==null and
        .retry_guard.created_at==null and .retry_guard.candidates==[] and
        .retry_guard.unbound_sessions==[{directory_name:"apr-unattributed-review",reason:$reason}]' "$ledger"
    run_id=$(jq -r .run_id "$ledger")
    reference="run:default:$run_id"
    [[ ! -e .apr/rounds/default/round_1.md && ! -e ".apr/runs/default/$run_id/terminal.meta.json" ]]
    cp "$ledger" "$TEST_DIR/unbound-held.json"

    capture_streams "$APR_SCRIPT" run 1 --force --wait --no-retry --no-preflight
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    capture_streams "$APR_SCRIPT" robot run 1 --resume --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    capture_streams "$APR_SCRIPT" robot run-status "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg reason "$reason" '.ok and .data.status=="unresolved" and
        .data.submission_hold.reason=="session_metadata_unavailable" and
        .data.submission_hold.unbound_sessions[0].reason==$reason and
        .data.submission_hold.session_id==null' <<< "$CAPTURED_STDOUT"
    capture_streams "$APR_SCRIPT" run-status "$reference"
    [[ "$CAPTURED_STATUS" -eq 0 &&
       "$CAPTURED_STDERR" == *'Unbound session directory: "apr-unattributed-review"'* &&
       "$CAPTURED_STDERR" == *'do not identify this review'* &&
       "$CAPTURED_STDERR" != *'apr attach <session-id>'* ]]

    # The newly readable file can point at any conversation. Even a matching
    # output sink cannot retrospectively prove which session was submitted.
    metadata="${ORACLE_HOME_DIR:-$HOME/.oracle}/sessions/apr-unattributed-review/meta.json"
    cp "$TEST_DIR/session-metadata.original.json" "$metadata"
    capture_streams "$APR_SCRIPT" robot recover "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq '.browser.runtime.conversationId="replacement-conversation"' \
        "$TEST_DIR/session-metadata.original.json" > "$metadata"
    capture_streams "$APR_SCRIPT" robot recover "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    capture_streams "$APR_SCRIPT" attach "$reference"
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    mv "${metadata%/*}" "$TEST_DIR/vanished-unbound-session"
    capture_streams "$APR_SCRIPT" robot recover "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    capture_streams "$APR_SCRIPT" robot result "$reference" --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    ! grep -q -- ' --harvest --write-output ' "$TEST_DIR/session_oracle_calls"
    ! grep -q '^Session Oracle args: session .* --render' "$TEST_DIR/session_oracle_calls"
    cmp "$ledger" "$TEST_DIR/unbound-held.json"
}

@test "unbound metadata: a fresh directory without metadata cannot launch another paid review" {
    check_unbound_metadata_hold missing metadata_missing
}

@test "unbound metadata: a partial JSON write cannot launch another paid review" {
    check_unbound_metadata_hold malformed metadata_invalid
}

@test "unbound metadata: missing output binding cannot launch another paid review" {
    check_unbound_metadata_hold binding metadata_binding_invalid
}

@test "unbound metadata: a provably unrelated session still permits ordinary transient retries" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=2 APR_INITIAL_BACKOFF=0
    export SESSION_ORACLE_RETRY=1 SESSION_ORACLE_VALID_OUTPUT=1
    export SESSION_ORACLE_UNBOUND=/unrelated/private/output.md
    capture_streams "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 2 ]]
    jq -e '.state=="finished" and .outcome.ok and .execution.attempts_count==2 and
        .execution.retries_count==1 and .retry_guard==null' .apr/rounds/default/round_1.meta.json
}

@test "unbound metadata: a queued malformed session holds later requests across controller restarts" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=2 APR_INITIAL_BACKOFF=0 APR_BUSY_WAIT_SECONDS=0
    export SESSION_ORACLE_RETRY=1 SESSION_ORACLE_METADATA=malformed SESSION_ORACLE_BUSY_DIAGNOSTIC=1
    "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/unbound-first-request.json"
    "$APR_SCRIPT" queue add 2 --json > "$TEST_DIR/unbound-second-request.json"
    local entry
    entry=$(jq -r .entry_id "$TEST_DIR/unbound-first-request.json")
    capture_streams "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    capture_streams "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    capture_streams "$APR_SCRIPT" robot queue retry "$entry" --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    "$APR_SCRIPT" queue status --json | jq -e '.counts=={queued:1,running:1,done:0,failed:0,canceled:0}'
    jq -e '.state=="started" and .outcome.oracle_exit_code==7 and .execution.attempts_count==1 and
        .retry_guard.reason=="session_metadata_unavailable" and .retry_guard.session_id==null and
        .retry_guard.unbound_sessions[0].reason=="metadata_invalid" and .admission_refusals==null' \
        .apr/rounds/default/round_1.meta.json
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    [[ ! -e .apr/rounds/default/round_1.md && ! -e .apr/rounds/default/round_2.md ]]
}

@test "unbound metadata: robot busy admission does not defer a malformed session" {
    setup_session_oracle
    export APR_RECOVERY_WAIT_SECS=0 APR_MAX_RETRIES=2 APR_INITIAL_BACKOFF=0 APR_BUSY_WAIT_SECONDS=0
    export SESSION_ORACLE_RETRY=1 SESSION_ORACLE_METADATA=malformed SESSION_ORACLE_BUSY_DIAGNOSTIC=1
    capture_streams "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 || "$CAPTURED_STATUS" -eq 12 ]]
    local target
    target=$(jq -er '.data.result_target' <<< "$CAPTURED_STDOUT")
    [[ "$target" == run:default:round_1.* ]]
    capture_streams "$APR_SCRIPT" robot result "$target" --wait --timeout 30 --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e '.ok==false and .code=="busy" and .data.status=="unresolved" and
        .data.submission_hold.reason=="session_metadata_unavailable" and .data.outcome.oracle_exit_code==7' <<< "$CAPTURED_STDOUT"
    [[ $(grep -c -- '--engine browser' "$TEST_DIR/session_oracle_calls") -eq 1 ]]
    jq -e '.state=="started" and .admission_refusals==null and .deferred_queue_entry_id==null' \
        .apr/rounds/default/round_1.meta.json
    "$APR_SCRIPT" queue status --json | jq -e '.counts=={queued:0,running:0,done:0,failed:0,canceled:0}'
}
