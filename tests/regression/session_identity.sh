#!/usr/bin/env bash
# Deterministic identity contract checks against APR's production functions.
# Run directly or through tests/unit/test_session_identity.bats. No Oracle,
# browser, network, wall-clock sleeps, or BATS dependencies are required here.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
APR_SOURCE=${APR_SCRIPT:-"$ROOT/apr"}
[[ -r "$APR_SOURCE" ]] || { echo "APR source not readable: $APR_SOURCE" >&2; exit 1; }
command -v jq >/dev/null || { echo 'jq is required' >&2; exit 1; }

# Isolate the real functions, rather than mock/reimplement the resolver or run
# APR's CLI entry point. Top-level closing braces delimit these shell functions.
for name in oracle_session_snapshot resolve_oracle_session_id oracle_session_for_run oracle_identified_session_observation oracle_hold_submitted_session recovery_session_evidence recovery_session_matches_guard iso_timestamp; do
    definition=$(awk -v name="$name" '
        $0 == name "() {" { inside=1 }
        inside { print }
        inside && $0 == "}" { exit }
    ' "$APR_SOURCE")
    [[ -n "$definition" ]] || { echo "Missing production function: $name" >&2; exit 1; }
    eval "$definition"
done

TMP=$(mktemp -d "${TMPDIR:-/tmp}/apr-session-identity.XXXXXX")
trap 'rm -rf -- "$TMP"' EXIT
# All timestamps are deterministic, including dates written by snapshot().
NOW=1792108800
CREATED=2026-10-16T00:00:00.123Z
date() {
    if [[ "$*" == '+%s' ]]; then printf '%s\n' "$NOW"; else command date "$@"; fi
}
print_warning() { printf '%s\n' "$*" >&2; }
print_info() { printf '%s\n' "$*" >&2; }

reset_case() {
    local name="$1"
    CASE="$TMP/$name"
    export ORACLE_HOME_DIR="$CASE/oracle home"
    export APR_LEDGER_DIR="$CASE/project with spaces/.apr/runs/Site.OVERVIEW_Independent/round_7.ABC123"
    export APR_RUN_OUTPUT="$APR_LEDGER_DIR/output.md"
    export APR_LEDGER_RECORD="$APR_LEDGER_DIR/started.json"
    export APR_RUN_WORKFLOW=Site.OVERVIEW_Independent
    export APR_LEDGER_RUN_ID=round_7.ABC123
    ORACLE_FAILURE_KIND=oracle_error
    ORACLE_RETRY_SESSION=''
    mkdir -p "$ORACLE_HOME_DIR/sessions" "$APR_LEDGER_DIR"
    MARKER="$APR_LEDGER_DIR/oracle-session-start"
}

session() {
    local id="$1" out="${2:-$APR_RUN_OUTPUT}" created="${3:-$CREATED}" status="${4:-completed}"
    mkdir -p "$ORACLE_HOME_DIR/sessions/$id"
    command jq -nc --arg id "$id" --arg out "$out" --arg created "$created" --arg status "$status" '
        {id:$id,createdAt:$created,status:$status,mode:"browser",
         options:{writeOutputPath:$out},browser:{}}
    ' > "$ORACLE_HOME_DIR/sessions/$id/meta.json"
}

expect() {
    local want="$1" actual
    # The unknown case must return success plus no identifier, not an error
    # that aborts APR under errexit or a guessed requested slug.
    actual=$(oracle_session_for_run)
    [[ "$actual" == "$want" ]] || {
        printf 'Expected identity <%s>, got <%s>\n' "$want" "$actual" >&2
        return 1
    }
}

case_running_retry_guard() {
    reset_case running-retry
    oracle_session_snapshot "$MARKER"
    session apr-running-review "$APR_RUN_OUTPUT" "$CREATED" running
    oracle_hold_submitted_session
    [[ "$ORACLE_FAILURE_KIND" == session_running ]]
    jq -e --arg created "$CREATED" '.session_id=="apr-running-review" and .status=="running" and
        .created_at==$created and (.observed_at|type=="string")' <<< "$ORACLE_RETRY_SESSION" >/dev/null
}

case_running_retry_guard_untrusted() {
    local change
    # These observations positively exclude a useful current browser review.
    # Invalid ID/creation fields instead belong to the unbound-metadata cases.
    for change in '.status="error"' '.mode="api"' \
        '.options.writeOutputPath="/unrelated/output.md"' '.createdAt="2020-01-01T00:00:00Z"'; do
        reset_case "running-guard-${change//\//_}"
        oracle_session_snapshot "$MARKER"
        session apr-running-review "$APR_RUN_OUTPUT" "$CREATED" running
        jq "$change" "$ORACLE_HOME_DIR/sessions/apr-running-review/meta.json" > "$CASE/changed.json"
        cp "$CASE/changed.json" "$ORACLE_HOME_DIR/sessions/apr-running-review/meta.json"
        if oracle_hold_submitted_session; then printf 'Unexpected hold for %s\n' "$change" >&2; return 1; fi
        [[ "$ORACLE_FAILURE_KIND" == oracle_error && -z "$ORACLE_RETRY_SESSION" ]]
    done
    reset_case running-guard-preexisting
    session apr-running-review "$APR_RUN_OUTPUT" "$CREATED" running
    oracle_session_snapshot "$MARKER"
    if oracle_hold_submitted_session; then return 1; fi
    reset_case running-guard-ambiguous
    oracle_session_snapshot "$MARKER"
    session apr-running-review "$APR_RUN_OUTPUT" "$CREATED" running
    session apr-running-review-2 "$APR_RUN_OUTPUT" "$CREATED" running
    oracle_hold_submitted_session
    [[ "$ORACLE_FAILURE_KIND" == session_uncertain ]]
    jq -e '.status=="uncertain" and .reason=="session_ambiguous" and
        .session_id==null and (.candidates|length)==2' <<< "$ORACLE_RETRY_SESSION" >/dev/null
}

case_normalized_collision() {
    reset_case normalized
    session apr-site-overview-independen-round /old/output.md
    oracle_session_snapshot "$MARKER"
    # A different round/workflow with the same five normalized words appears
    # after the snapshot too; both names and creation times are plausible.
    session apr-site-overview-independen-round-2 /other/current/output.md
    session apr-site-overview-independen-round-12
    expect apr-site-overview-independen-round-12
}

case_preexisting_rewritten() {
    reset_case preexisting
    session apr-site-overview-independen-round
    oracle_session_snapshot "$MARKER"
    # Even freshly rewritten, destination-matching metadata cannot turn a
    # session already present before launch into this invocation's session.
    session apr-site-overview-independen-round
    touch "$ORACLE_HOME_DIR/sessions/apr-site-overview-independen-round/meta.json"
    expect ''
}

case_creation_evidence() {
    local stamp
    for stamp in 2020-01-01T00:00:00Z 2099-01-01T00:00:00Z not-a-timestamp; do
        reset_case "creation-$stamp"
        oracle_session_snapshot "$MARKER"
        session apr-untrusted-round "$APR_RUN_OUTPUT" "$stamp"
        expect ''
    done
    reset_case missing-created
    oracle_session_snapshot "$MARKER"
    session apr-untrusted-round
    command jq 'del(.createdAt)' "$ORACLE_HOME_DIR/sessions/apr-untrusted-round/meta.json" > "$CASE/meta.next"
    mv "$CASE/meta.next" "$ORACLE_HOME_DIR/sessions/apr-untrusted-round/meta.json"
    expect ''
}

case_destination_and_id() {
    local change
    for change in 'del(.options.writeOutputPath)' '.options.writeOutputPath = "output.md"' '.options.writeOutputPath += ".other"' '.id = "apr-another-round"' 'del(.id)'; do
        reset_case "binding-${change//\//_}"
        oracle_session_snapshot "$MARKER"
        session apr-current-round
        command jq "$change" "$ORACLE_HOME_DIR/sessions/apr-current-round/meta.json" > "$CASE/meta.next"
        mv "$CASE/meta.next" "$ORACLE_HOME_DIR/sessions/apr-current-round/meta.json"
        expect ''
    done
}

case_ambiguous() {
    reset_case ambiguous
    oracle_session_snapshot "$MARKER"
    session apr-current-round
    session apr-current-round-2
    expect ''
}

case_retry() {
    reset_case retry
    oracle_session_snapshot "$MARKER"
    session apr-normalized-round
    expect apr-normalized-round
    # Retry keeps its private destination, but snapshots the previous attempt.
    # The clock deliberately does not tick: timestamps alone are insufficient.
    oracle_session_snapshot "$MARKER"
    expect ''
    session apr-normalized-round-2
    expect apr-normalized-round-2
}

case_interleaved_producers() {
    reset_case interleaved
    local a="$APR_LEDGER_DIR" b="$CASE/project with spaces/.apr/runs/Other/round_8.DEF456"
    mkdir -p "$b"
    # Both launches take inventories before either session is allocated.
    oracle_session_snapshot "$a/oracle-session-start"
    oracle_session_snapshot "$b/oracle-session-start"
    session apr-site-overview-independen-round "$b/output.md"
    session apr-site-overview-independen-round-2 "$a/output.md"
    # Resolve concurrently, with opposite allocation order and equal dates.
    (oracle_session_for_run > "$CASE/a.id") &
    local pid_a=$!
    (APR_LEDGER_DIR="$b" APR_RUN_OUTPUT="$b/output.md" oracle_session_for_run > "$CASE/b.id") &
    local pid_b=$!
    wait "$pid_a"
    wait "$pid_b"
    [[ "$(cat "$CASE/a.id")" == apr-site-overview-independen-round-2 ]]
    [[ "$(cat "$CASE/b.id")" == apr-site-overview-independen-round ]]
}

case_snapshot_changes_during_scan() {
    reset_case snapshot-race
    oracle_session_snapshot "$MARKER"
    session apr-current-round
    # Deterministically interleave a retry after the scan's metadata read.
    # Use a file side effect since resolution runs in command substitution.
    jq() {
        command jq "$@"
        printf '%s\napr-current-round\n' "$NOW" > "$MARKER.next"
        mv "$MARKER.next" "$MARKER"
    }
    expect ''
    unset -f jq
    session apr-current-round-2
    expect apr-current-round-2
}

case_atomic_metadata_publication() {
    reset_case publication
    oracle_session_snapshot "$MARKER"
    mkdir -p "$ORACLE_HOME_DIR/sessions/apr-current-round"
    printf '{"id":' > "$ORACLE_HOME_DIR/sessions/apr-current-round/meta.json"
    expect ''
    # Oracle writes metadata to a temporary file and atomically renames it.
    session apr-temporary-round
    command jq '.id = "apr-current-round"' "$ORACLE_HOME_DIR/sessions/apr-temporary-round/meta.json" > "$CASE/meta.next"
    rm -rf "$ORACLE_HOME_DIR/sessions/apr-temporary-round"
    mv "$CASE/meta.next" "$ORACLE_HOME_DIR/sessions/apr-current-round/meta.json"
    expect apr-current-round
}

case_symlinks() {
    reset_case symlink-directory
    oracle_session_snapshot "$MARKER"
    session apr-current-round
    mv "$ORACLE_HOME_DIR/sessions/apr-current-round" "$CASE/target"
    ln -s "$CASE/target" "$ORACLE_HOME_DIR/sessions/apr-current-round"
    expect ''
    reset_case symlink-metadata
    oracle_session_snapshot "$MARKER"
    session apr-current-round
    mv "$ORACLE_HOME_DIR/sessions/apr-current-round/meta.json" "$CASE/meta.target"
    ln -s "$CASE/meta.target" "$ORACLE_HOME_DIR/sessions/apr-current-round/meta.json"
    expect ''
}

case_invalid_inventory() {
    reset_case inventory
    session apr-current-round
    expect ''
    : > "$MARKER"
    expect ''
    printf 'not-an-epoch\n' > "$MARKER"
    expect ''
}

case_unsafe_identity() {
    reset_case unsafe
    oracle_session_snapshot "$MARKER"
    session 'apr.current.round'
    session '--harvest'
    expect ''
}


case_uncertain_submission_observations() {
    reset_case completed-without-conversation
    oracle_session_snapshot "$MARKER"
    session apr-completed-review
    oracle_hold_submitted_session
    [[ "$ORACLE_FAILURE_KIND" == session_uncertain ]]
    jq -e '.status=="uncertain" and .reason=="conversation_unavailable" and
        .session_id=="apr-completed-review" and .candidates[0].conversation_ids==[]' <<< "$ORACLE_RETRY_SESSION" >/dev/null

    reset_case running-conversation-pin
    oracle_session_snapshot "$MARKER"
    session apr-pinned-review "$APR_RUN_OUTPUT" "$CREATED" running
    command jq '.browser.runtime={conversationId:"conversation-A",submittedPromptHash:"prompt-A"}' \
        "$ORACLE_HOME_DIR/sessions/apr-pinned-review/meta.json" > "$CASE/changed.json"
    cp "$CASE/changed.json" "$ORACLE_HOME_DIR/sessions/apr-pinned-review/meta.json"
    oracle_hold_submitted_session
    [[ "$ORACLE_FAILURE_KIND" == session_running ]]
    jq -e '.conversation_id=="conversation-A" and .submitted_prompt_hash=="prompt-A"' <<< "$ORACLE_RETRY_SESSION" >/dev/null
    jq -nc --argjson guard "$ORACLE_RETRY_SESSION" '{retry_guard:$guard}' > "$APR_LEDGER_RECORD"
    local evidence
    evidence=$(jq -nc --arg created "$CREATED" \
        '{id:"apr-pinned-review",createdAt:$created,conversation_id:"conversation-A",submitted_prompt_hash:"prompt-A"}')
    recovery_session_matches_guard "$APR_LEDGER_RECORD" "$evidence"
    if recovery_session_matches_guard "$APR_LEDGER_RECORD" "$(jq '.conversation_id="conversation-B"' <<< "$evidence")"; then return 1; fi
    if recovery_session_matches_guard "$APR_LEDGER_RECORD" "$(jq '.submitted_prompt_hash="prompt-B"' <<< "$evidence")"; then return 1; fi
}

case_running_conversation_changes_during_scan() {
    reset_case conversation-changes-during-scan
    oracle_session_snapshot "$MARKER"
    session apr-changing-review "$APR_RUN_OUTPUT" "$CREATED" running
    command jq '.browser.runtime={conversationId:"conversation-A",submittedPromptHash:"prompt-A"}' \
        "$ORACLE_HOME_DIR/sessions/apr-changing-review/meta.json" > "$CASE/changed.json"
    cp "$CASE/changed.json" "$ORACLE_HOME_DIR/sessions/apr-changing-review/meta.json"
    jq() {
        if [[ "${1:-}" == -sce && "$*" == *'--arg observed'* ]]; then
            command jq '.status="completed" |
                .browser.runtime={conversationId:"conversation-B",submittedPromptHash:"prompt-B"}' \
                "$ORACLE_HOME_DIR/sessions/apr-changing-review/meta.json" > "$CASE/replaced.json"
            cp "$CASE/replaced.json" "$ORACLE_HOME_DIR/sessions/apr-changing-review/meta.json"
        fi
        command jq "$@"
    }
    oracle_hold_submitted_session
    [[ "$ORACLE_FAILURE_KIND" == session_uncertain ]]
    jq -e '.reason=="identity_changed" and .session_id=="apr-changing-review" and
        .candidates[0].status=="running" and .candidates[0].conversation_ids==["conversation-A"] and
        .candidates[0].submitted_prompt_hash=="prompt-A"' <<< "$ORACLE_RETRY_SESSION" >/dev/null
}


case_unbound_session_metadata() {
    local kind id metadata reason change
    for kind in missing malformed binding relative creation status symlink invalid_name; do
        reset_case "unbound-$kind"
        oracle_session_snapshot "$MARKER"
        id=apr-unattributed
        [[ "$kind" != invalid_name ]] || id=$'unsafe\nname'
        session "$id" "$APR_RUN_OUTPUT" "$CREATED" running
        metadata="$ORACLE_HOME_DIR/sessions/$id/meta.json"
        case "$kind" in
            missing) mv "$metadata" "$CASE/metadata.before"; reason=metadata_missing ;;
            malformed) printf '{"id":' > "$metadata"; reason=metadata_invalid ;;
            binding|relative|creation|status)
                case "$kind" in
                    binding) change='.id="different"'; reason=metadata_binding_invalid ;;
                    relative) change='.options.writeOutputPath="relative/output.md"'; reason=metadata_binding_invalid ;;
                    creation) change='del(.createdAt)'; reason=metadata_creation_invalid ;;
                    status) change='.status="unrecognized"'; reason=metadata_status_invalid ;;
                esac
                command jq "$change" "$metadata" > "$CASE/changed.json"
                cp "$CASE/changed.json" "$metadata" ;;
            symlink)
                mv "$metadata" "$CASE/metadata.before"
                ln -s "$CASE/metadata.before" "$metadata"
                reason=metadata_unsafe ;;
            invalid_name) reason=session_name_invalid ;;
        esac
        oracle_hold_submitted_session
        [[ "$ORACLE_FAILURE_KIND" == session_uncertain ]]
        jq -e --arg name "$id" --arg reason "$reason" '.status=="uncertain" and
            .reason=="session_metadata_unavailable" and .session_id==null and .created_at==null and
            .candidates==[] and .unbound_sessions==[{directory_name:$name,reason:$reason}]' \
            <<< "$ORACLE_RETRY_SESSION" >/dev/null
        jq -nc --argjson guard "$ORACLE_RETRY_SESSION" '{retry_guard:$guard}' > "$APR_LEDGER_RECORD"
        if recovery_session_matches_guard "$APR_LEDGER_RECORD" "$(jq -nc --arg id "$id" --arg created "$CREATED" \
            '{id:$id,createdAt:$created,conversation_id:"later-conversation",submitted_prompt_hash:null}')"; then
            printf 'Unbound metadata became a recovery identity: %s\n' "$kind" >&2
            return 1
        fi
    done

    # Historical malformed entries do not become current submission evidence.
    reset_case preexisting-unbound
    mkdir -p "$ORACLE_HOME_DIR/sessions/old-unpublished"
    oracle_session_snapshot "$MARKER"
    if oracle_hold_submitted_session; then return 1; fi
    [[ "$ORACLE_FAILURE_KIND" == oracle_error && -z "$ORACLE_RETRY_SESSION" ]]
}

case_known_session_with_unbound_peer() {
    reset_case known-with-unbound
    oracle_session_snapshot "$MARKER"
    session apr-known-review
    command jq '.browser.runtime.conversationId="known-conversation"' \
        "$ORACLE_HOME_DIR/sessions/apr-known-review/meta.json" > "$CASE/known.json"
    cp "$CASE/known.json" "$ORACLE_HOME_DIR/sessions/apr-known-review/meta.json"
    mkdir -p "$ORACLE_HOME_DIR/sessions/apr-unbound-peer"
    printf '{"id":' > "$ORACLE_HOME_DIR/sessions/apr-unbound-peer/meta.json"
    oracle_hold_submitted_session
    [[ "$ORACLE_FAILURE_KIND" == session_uncertain ]]
    jq -e '.reason=="session_metadata_unavailable" and .session_id==null and .created_at==null and
        (.candidates|length)==1 and .candidates[0].session_id=="apr-known-review" and
        .candidates[0].conversation_ids==["known-conversation"] and
        .unbound_sessions==[{directory_name:"apr-unbound-peer",reason:"metadata_invalid"}]' \
        <<< "$ORACLE_RETRY_SESSION" >/dev/null
    jq -nc --argjson guard "$ORACLE_RETRY_SESSION" '{retry_guard:$guard}' > "$APR_LEDGER_RECORD"
    mv "$ORACLE_HOME_DIR/sessions/apr-unbound-peer" "$CASE/disappeared-peer"
    local evidence
    evidence=$(recovery_session_evidence "$ORACLE_HOME_DIR/sessions/apr-known-review/meta.json" \
        apr-known-review "$APR_RUN_OUTPUT" completed)
    if recovery_session_matches_guard "$APR_LEDGER_RECORD" "$evidence"; then
        printf 'Disappearing unattributed peer authorized a recovery\n' >&2
        return 1
    fi
}

cases=(normalized_collision preexisting_rewritten creation_evidence destination_and_id
       ambiguous retry interleaved_producers snapshot_changes_during_scan
       atomic_metadata_publication symlinks invalid_inventory unsafe_identity
       running_retry_guard running_retry_guard_untrusted
       uncertain_submission_observations running_conversation_changes_during_scan
       unbound_session_metadata known_session_with_unbound_peer)
if (( $# > 0 )); then
    requested="$1"
    found=false
    for name in "${cases[@]}"; do [[ "$name" != "$requested" ]] || found=true; done
    [[ "$found" == true ]] || { echo "Unknown case: $requested" >&2; exit 2; }
    cases=("$requested")
fi
printf '1..%s\n' "${#cases[@]}"
i=0
for name in "${cases[@]}"; do
    # Deliberately NOT an if/&& condition: keep errexit active inside each
    # case so any failed assertion terminates instead of being masked later.
    ( "case_$name" )
    i=$((i + 1))
    printf 'ok %s - %s\n' "$i" "$name"
done
