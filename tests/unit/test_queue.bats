#!/usr/bin/env bats
# Queue validation/state/execution is a distinct product domain. Fixtures are
# local processes/files; no browser/model/provider correctness is implied.
load '../helpers/test_helper.bash'

setup() {
    setup_test_environment
    load_apr_functions
    cd "$TEST_PROJECT" || return
    export APR_NO_NPX=1
}

teardown() {
    if [[ -n "${APR_QUEUE_RELEASE_FILE:-}" ]]; then
        touch "$APR_QUEUE_RELEASE_FILE" 2>/dev/null || true
    fi
    teardown_test_environment
}

queue_test_workflow() {
    setup_test_workflow default
    mkdir -p "$TEST_DIR/probe-bin"
    cat > "$TEST_DIR/probe-bin/oracle" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$APR_QUEUE_PROBES"
exit 99
EOF
    cat > "$TEST_DIR/probe-bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$APR_QUEUE_NETWORK"
exit 99
EOF
    chmod +x "$TEST_DIR/probe-bin/oracle" "$TEST_DIR/probe-bin/curl"
    export APR_QUEUE_PROBES="$TEST_DIR/oracle-probes" APR_QUEUE_NETWORK="$TEST_DIR/network-probes"
    export PATH="$TEST_DIR/probe-bin:$PATH"
}

queue_test_failed_scalar_reader() {
    export APR_QUEUE_FAIL_FIELD="$1"
    APR_QUEUE_REAL_AWK=$(command -v awk)
    export APR_QUEUE_REAL_AWK
    cat > "$TEST_DIR/probe-bin/awk" <<'EOF'
#!/usr/bin/env bash
for argument in "$@"; do
    if [[ "$argument" == "key=$APR_QUEUE_FAIL_FIELD" ]]; then
        printf 'fixture reader failed for %s\n' "$APR_QUEUE_FAIL_FIELD" >&2
        exit 9
    fi
done
exec "$APR_QUEUE_REAL_AWK" "$@"
EOF
    chmod +x "$TEST_DIR/probe-bin/awk"
}

@test "queue lint: human and robot lint stay offline even with opt-in updates and leading robot flags" {
    queue_test_workflow
    export APR_CHECK_UPDATES=1
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.valid and .code=="ok" and (.errors|length)==0 and (.resolved.manifest.files|length)==3' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot --compact lint 1
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    assert_json_value "$CAPTURED_STDOUT" .data.valid true
    [[ ! -f "$APR_QUEUE_PROBES" && ! -f "$APR_QUEUE_NETWORK" ]]
    [[ ! -d .apr/runs && ! -d .apr/.locks && ! -d .apr/logs ]]
}

@test "queue lint: typed findings expose source and observed hashes without prompt text" {
    queue_test_workflow
    capture_streams validate_workflow_local default 1 false
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.valid and .resolved.include_impl_requested==false and .resolved.include_impl_effective==false and (.resolved.prompt_hash|test("^[a-f0-9]{64}$")) and (has("prompt")|not)' <<< "$CAPTURED_STDOUT"
    local result="$CAPTURED_STDOUT" prompt
    prompt=$(build_revision_prompt false .apr/workflows/default.yaml "$(jq -c .resolved.manifest <<< "$result")")
    [[ $(jq -r .resolved.prompt_hash <<< "$result") == "$(printf '%s' "$prompt" | document_sha256_stdin)" ]]
    [[ "$result" != *'Please analyze and provide feedback'* ]]
}

@test "queue lint: both variants are checked before any producer can run" {
    queue_test_workflow
    cp .apr/workflows/default.yaml "$TEST_DIR/valid-workflow.yaml"
    cat > .apr/workflows/default.yaml <<'EOF'
documents:
  readme: README.md
  spec: SPECIFICATION.md
oracle:
  model: "5.2 Thinking"
rounds:
  output_dir: .apr/rounds/default
template: |
  A valid base review prompt.
template_with_impl: |
  {{UNEXPANDED}}
EOF
    capture_streams bash "$APR_SCRIPT" robot lint 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    assert_json_value "$CAPTURED_STDOUT" .code validation_failed
    jq -e 'any(.data.errors[]; .source.label=="template_with_impl" and .source.line==10 and .code=="validation_failed" and .details.hits[0].line==1)' <<< "$CAPTURED_STDOUT"
    [[ ! -f "$APR_QUEUE_PROBES" ]]
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_QUEUE_PROBES" ]]
    jq -e '.state=="failed" and .outcome.code=="validation_failed" and .execution.attempts_count==0' .apr/rounds/default/round_1.meta.json
}

@test "queue lint: empty included documents fail while small real documents only warn" {
    queue_test_workflow
    cp README.md "$TEST_DIR/README.before"
    printf '' > README.md
    capture_streams validate_workflow_local default 1 false
    jq -e '.valid==false and any(.errors[]; .details.role=="readme" and .details.bytes==0)' <<< "$CAPTURED_STDOUT"
    printf 'Useful.\n' > README.md
    capture_streams validate_workflow_local default 1 false
    jq -e '.valid and any(.warnings[]; .details.role=="readme" and .details.bytes==8 and .details.threshold==64)' <<< "$CAPTURED_STDOUT"
}

@test "queue lint: invalid identity and oversized rounds cannot enter cadence or read arbitrary paths" {
    queue_test_workflow
    capture_streams validate_workflow_local ../../elsewhere 999999999999999999999999 true
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.valid==false and .code=="usage_error" and (.errors|length)==2 and .resolved=={}' <<< "$CAPTURED_STDOUT"
    capture_streams validate_workflow_local default 00000000000000000008 false
    jq -e '.valid and .resolved.round==8' <<< "$CAPTURED_STDOUT"
}

@test "queue lint: cadence and absent optional inputs preserve requested versus effective selection" {
    queue_test_workflow
    cp .apr/workflows/default.yaml "$TEST_DIR/valid-workflow.yaml"
    cat > .apr/workflows/default.yaml <<'EOF'
documents:
  readme: README.md
  spec: SPECIFICATION.md
  implementation: IMPLEMENTATION.md
oracle:
  model: "5.2 Thinking"
rounds:
  output_dir: .apr/rounds/default
  impl_every_n: 4
template: |
  A valid base review prompt.
EOF
    capture_streams validate_workflow_local default 4 false
    jq -e '.valid and .resolved.include_impl_requested==false and .resolved.include_impl_effective==true and .resolved.impl_reason=="impl_every_n" and any(.resolved.manifest.files[]; .role=="implementation" and .included)' <<< "$CAPTURED_STDOUT"
    cp .apr/workflows/default.yaml "$TEST_DIR/cadence-workflow.yaml"
    # A top-level scalar is supported by the existing configuration reader;
    # put this missing-path observation in its own real workflow.
    cat > .apr/workflows/missing.yaml <<'EOF'
readme: README.md
spec: SPECIFICATION.md
implementation: absent-implementation.md
model: "5.2 Thinking"
output_dir: .apr/rounds/missing
impl_every_n: 4
template: |
  A valid review prompt.
EOF
    capture_streams validate_workflow_local missing 4 false
    jq -e '.valid and .resolved.include_impl_effective==false and .resolved.impl_reason=="impl_every_n" and any(.resolved.manifest.files[]; .role=="implementation" and .included==false and .skip_reason=="missing_optional")' <<< "$CAPTURED_STDOUT"
}

@test "queue lint: actual unreadable config and failed reader cannot become default-template success" {
    queue_test_workflow
    chmod 000 .apr/workflows/default.yaml
    capture_streams validate_workflow_local default 1 false
    jq -e '.valid==false and .code=="config_error" and .resolved=={}' <<< "$CAPTURED_STDOUT"
    chmod 600 .apr/workflows/default.yaml
    get_config_value() { printf 'fixture reader failed\n' >&2; return 9; }
    capture_streams validate_workflow_local default 1 false
    [[ "$CAPTURED_STDERR" == *'fixture reader failed'* ]]
    jq -e '.valid==false and any(.errors[]; .message=="Cannot read workflow configuration")' <<< "$CAPTURED_STDOUT"
}

@test "queue lint: optional scalar reader failure keeps public JSON findings and diagnostics" {
    queue_test_workflow
    queue_test_failed_scalar_reader template_directives

    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.valid==false and .code=="config_error" and (.warnings|type)=="array" and .resolved=={} and any(.errors[]; .code=="config_error" and .message=="Cannot read workflow configuration" and .source.file==".apr/workflows/default.yaml")' <<< "$CAPTURED_STDOUT"
    [[ "$CAPTURED_STDERR" == *'fixture reader failed for template_directives'* ]]
    [[ "$CAPTURED_STDERR" == *'APR_ERROR_CODE=config_error'* ]]

    capture_streams bash "$APR_SCRIPT" robot validate 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="config_error" and .data.valid==false and .data.resolved=={} and any(.data.findings.errors[]; .code=="config_error" and .message=="Cannot read workflow configuration")' <<< "$CAPTURED_STDOUT"
    [[ "$CAPTURED_STDERR" == *'fixture reader failed for template_directives'* ]]
    [[ ! -f "$APR_QUEUE_PROBES" && ! -f "$APR_QUEUE_NETWORK" ]]
}

@test "queue run: failed document policy reader gates human and robot producers with config error" {
    queue_test_workflow
    queue_test_failed_scalar_reader readme_warn_bytes

    capture_streams validate_workflow_local default 1 false
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.valid==false and .code=="config_error" and (.warnings|type)=="array" and (.resolved|type)=="object" and any(.errors[]; .code=="config_error" and .source.label=="readme_warn_bytes")' <<< "$CAPTURED_STDOUT"
    [[ "$CAPTURED_STDERR" == *'fixture reader failed for readme_warn_bytes'* ]]

    capture_streams bash "$APR_SCRIPT" run 1 --wait
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    [[ "$CAPTURED_STDERR" == *'APR_ERROR_CODE=config_error'* ]]
    [[ "$CAPTURED_STDERR" == *'fixture reader failed for readme_warn_bytes'* ]]

    capture_streams bash "$APR_SCRIPT" robot run 2 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="config_error"' <<< "$CAPTURED_STDOUT"
    [[ "$CAPTURED_STDERR" == *'fixture reader failed for readme_warn_bytes'* ]]
    [[ ! -f "$APR_QUEUE_PROBES" && ! -f "$APR_QUEUE_NETWORK" ]]
}

@test "queue events: enqueue start finish and cancel retain exact history and FIFO identities" {
    queue_test_workflow
    queue_append_event default enqueue entry-one '{"round":1,"include_impl":false}'
    cp .apr/queue/default.events.jsonl "$TEST_DIR/enqueue-prefix"
    queue_append_event default enqueue entry-two '{"round":2,"include_impl":true}'
    queue_append_event default start entry-one "$(jq -nc --arg stamp "$(iso_timestamp)" '{runner_id:"runner-one",started_at:$stamp}')"
    queue_append_event default finish entry-one "$(jq -nc --arg stamp "$(iso_timestamp)" '{ok:true,code:"ok",exit_code:0,output_path:".apr/rounds/default/round_1.md",slug:"apr-default-round-1",finished_at:$stamp}')"
    queue_append_event default cancel entry-two "$(jq -nc --arg stamp "$(iso_timestamp)" '{canceled_at:$stamp,reason:"retain history"}')"
    [[ $(head -n 1 .apr/queue/default.events.jsonl) == "$(cat "$TEST_DIR/enqueue-prefix")" ]]
    capture_streams queue_status_data default
    jq -e '.counts=={queued:0,running:0,done:1,failed:0,canceled:1} and [.entries[].entry_id]==["entry-one","entry-two"]' <<< "$CAPTURED_STDOUT"
    [[ $(wc -l < .apr/queue/default.events.jsonl) -eq 5 && ! -f "$APR_QUEUE_PROBES" ]]
}

@test "queue events: real concurrent writers serialize whole events without lost requests" {
    queue_test_workflow
    local id pid pids=()
    for id in one two three four; do
        (
            local attempt=0 result=12
            while [[ "$result" -eq 12 && "$attempt" -lt 50 ]]; do
                result=0
                queue_append_event default enqueue "$id" '{"round":1,"include_impl":false}' > "$TEST_DIR/event-$id" || result=$?
                attempt=$((attempt+1))
                [[ "$result" -ne 12 ]] || sleep 0.05
            done
            exit "$result"
        ) &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do wait "$pid"; done
    capture_streams queue_status_data default
    jq -e '.counts.queued==4 and ([.entries[].entry_id]|sort)==["four","one","three","two"]' <<< "$CAPTURED_STDOUT"
    queue_validate_events <<< "$(queue_load default)"
    [[ $(wc -l < .apr/queue/default.events.jsonl) -eq 4 ]]
}

@test "queue events: an exact retained pending prefix recovers by appending only its missing bytes" {
    queue_test_workflow
    queue_append_event default enqueue entry-one '{"round":1,"include_impl":false}'
    local pending partial before
    mkdir -p .apr/queue/.pending/default
    pending=.apr/queue/.pending/default/retained-second
    jq -nc --arg stamp "$(iso_timestamp)" '{schema_version:"1.0.0",ts:$stamp,sequence:2,event:"enqueue",event_id:"retained-second",entry_id:"entry-two",workflow:"default",round:2,include_impl:false}' > "$pending"
    partial=$(head -c 43 "$pending")
    printf '%s' "$partial" >> .apr/queue/default.events.jsonl
    cp .apr/queue/default.events.jsonl "$TEST_DIR/partial-before"
    before=$(wc -c < "$TEST_DIR/partial-before")
    capture_streams queue_status_data default
    jq -e '.counts.queued==1 and (.warnings|length)==1' <<< "$CAPTURED_STDOUT"
    queue_append_event default enqueue entry-three '{"round":3,"include_impl":false}'
    head -c "$before" .apr/queue/default.events.jsonl > "$TEST_DIR/preserved-prefix"
    cmp "$TEST_DIR/partial-before" "$TEST_DIR/preserved-prefix"
    [[ -f "$pending" && $(wc -l < .apr/queue/default.events.jsonl) -eq 3 ]]
    capture_streams queue_status_data default
    jq -e '.counts.queued==3 and (.warnings|length)==0' <<< "$CAPTURED_STDOUT"
}

@test "queue events: unknown trailing bytes remain readable but block mutation without history rewrite" {
    queue_test_workflow
    queue_append_event default enqueue entry-one '{"round":1,"include_impl":false}'
    printf 'UNKNOWN USEFUL TRAILING BYTES' >> .apr/queue/default.events.jsonl
    cp .apr/queue/default.events.jsonl "$TEST_DIR/unknown-before"
    capture_streams queue_status_data default
    jq -e '.counts.queued==1 and (.warnings|length)==1' <<< "$CAPTURED_STDOUT"
    run queue_append_event default enqueue entry-two '{"round":2,"include_impl":false}'
    [[ "$status" -eq 4 ]]
    cmp "$TEST_DIR/unknown-before" .apr/queue/default.events.jsonl
}

@test "queue events: invalid completed earlier event and duplicate terminal mutation are rejected" {
    queue_test_workflow
    queue_append_event default enqueue entry-one '{"round":1,"include_impl":false}'
    queue_append_event default cancel entry-one "$(jq -nc --arg stamp "$(iso_timestamp)" '{canceled_at:$stamp,reason:"cancel queued request"}')"
    cp .apr/queue/default.events.jsonl "$TEST_DIR/canceled-before"
    run queue_append_event default start entry-one "$(jq -nc --arg stamp "$(iso_timestamp)" '{runner_id:"runner",started_at:$stamp}')"
    [[ "$status" -eq 12 ]]
    cmp "$TEST_DIR/canceled-before" .apr/queue/default.events.jsonl
    printf '{broken earlier line}\n' > .apr/queue/bad.events.jsonl
    cat .apr/queue/default.events.jsonl >> .apr/queue/bad.events.jsonl
    run queue_status_data bad
    [[ "$status" -eq 4 ]]
}

@test "queue events: omitted terminal fields preserve binding and conflicting identities cannot append" {
    queue_test_workflow
    queue_append_event default enqueue bound '{"round":1,"include_impl":false}'
    queue_append_event default start bound "$(jq -nc --arg stamp "$(iso_timestamp)" '{runner_id:"runner",started_at:$stamp}')"
    queue_append_event default bind bound '{"run_id":"run-a","run_record_path":"private-a","ledger_path":"canonical-a"}'
    cp .apr/queue/default.events.jsonl "$TEST_DIR/bound-before"
    run queue_append_event default bind bound '{"run_id":"run-b","run_record_path":"private-b","ledger_path":"canonical-b"}'
    [[ "$status" -eq 4 ]]
    cmp "$TEST_DIR/bound-before" .apr/queue/default.events.jsonl
    run queue_append_event default finish bound "$(jq -nc --arg stamp "$(iso_timestamp)" '{ok:true,code:"ok",exit_code:0,output_path:"answer.md",slug:"slug",finished_at:$stamp,run_id:"other"}')"
    [[ "$status" -eq 4 ]]
    cmp "$TEST_DIR/bound-before" .apr/queue/default.events.jsonl
    queue_append_event default finish bound "$(jq -nc --arg stamp "$(iso_timestamp)" '{ok:true,code:"ok",exit_code:0,output_path:"answer.md",slug:"slug",finished_at:$stamp}')"
    queue_status_data default | jq -e '.entries[0]|.status=="done" and .run_id=="run-a" and .run_record_path=="private-a" and .ledger_path=="canonical-a"'
}

@test "queue events: cancellation retains a started execution binding and eventual useful outcome" {
    queue_test_workflow
    queue_append_event default enqueue canceled '{"round":1,"include_impl":false}'
    queue_append_event default start canceled "$(jq -nc --arg stamp "$(iso_timestamp)" '{runner_id:"runner",started_at:$stamp}')"
    queue_append_event default cancel canceled "$(jq -nc --arg stamp "$(iso_timestamp)" '{canceled_at:$stamp,reason:"retain active work"}')"
    queue_append_event default bind canceled '{"run_id":"run-a","run_record_path":"private-a","ledger_path":"canonical-a"}'
    queue_append_event default finish canceled "$(jq -nc --arg stamp "$(iso_timestamp)" '{ok:true,code:"ok",exit_code:0,output_path:"answer.md",slug:"slug",finished_at:$stamp}')"
    queue_status_data default | jq -e '.counts.canceled==1 and .entries[0].status=="canceled" and .entries[0].execution_status=="done" and .entries[0].run_id=="run-a" and .entries[0].output_path=="answer.md"'
    run queue_append_event default start canceled "$(jq -nc --arg stamp "$(iso_timestamp)" '{runner_id:"another",started_at:$stamp}')"
    [[ "$status" -eq 12 ]]
}

@test "queue events: dangling links and unknown blank tails are held without changing bytes" {
    queue_test_workflow
    mkdir -p .apr/queue
    ln -s "$TEST_DIR/absent-target" .apr/queue/default.events.jsonl
    run queue_append_event default enqueue linked '{"round":1,"include_impl":false}'
    [[ "$status" -eq 4 && -L .apr/queue/default.events.jsonl && ! -e "$TEST_DIR/absent-target" ]]
    queue_append_event blank enqueue entry-one '{"round":1,"include_impl":false}'
    printf '\n' >> .apr/queue/blank.events.jsonl
    cp .apr/queue/blank.events.jsonl "$TEST_DIR/blank-before"
    run queue_append_event blank enqueue entry-two '{"round":2,"include_impl":false}'
    [[ "$status" -eq 4 ]]
    cmp "$TEST_DIR/blank-before" .apr/queue/blank.events.jsonl
    queue_status_data blank | jq -e '.counts.queued==1 and (.warnings|length)==1'
}

@test "queue events: a known pending prefix split inside UTF-8 recovers exact bytes" {
    queue_test_workflow
    queue_append_event default enqueue entry-one '{"round":1,"include_impl":false}'
    mkdir -p .apr/queue/.pending/default
    local pending=.apr/queue/.pending/default/utf8-pending bytes
    jq -nc --arg stamp "$(iso_timestamp)" '{schema_version:"1.0.0",ts:$stamp,sequence:2,event:"cancel",event_id:"utf8-pending",entry_id:"entry-one",workflow:"default",canceled_at:$stamp,reason:"café"}' > "$pending"
    # Trim the final é byte plus closing quote/brace/newline, leaving C3 alone.
    bytes=$(( $(wc -c < "$pending") - 4 ))
    head -c "$bytes" "$pending" >> .apr/queue/default.events.jsonl
    cp .apr/queue/default.events.jsonl "$TEST_DIR/utf8-before"
    local before; before=$(wc -c < "$TEST_DIR/utf8-before")
    queue_append_event default enqueue entry-two '{"round":2,"include_impl":false}'
    head -c "$before" .apr/queue/default.events.jsonl > "$TEST_DIR/utf8-preserved"
    cmp "$TEST_DIR/utf8-before" "$TEST_DIR/utf8-preserved"
    queue_status_data default | jq -e '.counts.canceled==1 and .counts.queued==1 and .entries[0].reason=="café" and (.warnings|length)==0'
}

queue_test_producer() {
    queue_test_workflow
    cat > "$TEST_DIR/probe-bin/oracle" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
    --version) printf 'oracle 1.0.0\n'; exit 0 ;;
    --help) printf '%s\n' '--dry-run --notify --browser-attachments --write-output'; exit 0 ;;
    --dry-run)
        files=(); prompt=''
        while [[ $# -gt 0 ]]; do
            case "$1" in --file) files+=("$2"); shift ;; -p) prompt="$2"; shift ;; esac
            shift
        done
        printf 'Preview JSON\n'
        {
            printf '%s\n' "$(printf '%s' "$prompt" | jq -Rsj 'sub("\\s+\\z";"")')"
            for path in "${files[@]}"; do
                printf '\n### File: %s\n````md\n%s\n````\n' "$path" "$(cat "$path")"
            done
        } | jq -Rs --argjson n "${#files[@]}" '{engine:"browser",attachments:[],inlineFileCount:$n,composerText:rtrimstr("\n")}'
        exit 0 ;;
    status) printf 'No active sessions\n'; exit 0 ;;
    session) exit 19 ;;
esac
for argument in "$@"; do [[ "$argument" != --render ]] || exit 0; done
output='' slug=''
while [[ "$#" -gt 0 ]]; do
    case "$1" in --write-output) output="$2"; shift ;; --slug) slug="$2"; shift ;; esac
    shift
done
count=0
[[ ! -f "$APR_QUEUE_COUNT" ]] || count=$(cat "$APR_QUEUE_COUNT")
count=$((count+1)); printf '%s\n' "$count" > "$APR_QUEUE_COUNT"
printf '%s\n' "$slug" >> "$APR_QUEUE_STARTS"
if [[ -n "${APR_QUEUE_VERIFY_LOG:-}" ]]; then printf '%s\n' "${APR_VERIFY_COMPOSER:-0}" >> "$APR_QUEUE_VERIFY_LOG"; fi
if [[ -n "${APR_QUEUE_REDACT_LOG:-}" ]]; then printf '%s\n' "${APR_REDACT:-0}" >> "$APR_QUEUE_REDACT_LOG"; fi
if [[ "$APR_QUEUE_MODE" == late_busy ]]; then
    for ((i=0; i<300; i++)); do [[ ! -f "$APR_QUEUE_RELEASE_FILE" ]] || break; sleep 0.1; done
    printf 'ERROR: queue_full\n' >&2; exit 7
fi
if [[ "$APR_QUEUE_MODE" == require_binding ]]; then
    directory=${output%/*}
    jq -se --arg entry "$APR_QUEUE_ENTRY_ID" --arg run "${directory##*/}" '
        any(.[];.event=="bind" and .entry_id==$entry and .run_id==$run)
    ' .apr/queue/default.events.jsonl >/dev/null || exit 90
fi
if [[ "$APR_QUEUE_MODE" == prior_failure_busy ]]; then
    if [[ "$count" == 1 ]]; then printf 'Transient error\n' >&2; exit 19; fi
    printf 'ERROR: busy\n' >&2; exit 7
fi
if [[ "$APR_QUEUE_MODE" == new_session_busy ]]; then
    mkdir -p "$HOME/.oracle/sessions/new-session"
    printf 'ERROR: busy\n' >&2; exit 7
fi
if [[ "$APR_QUEUE_MODE" == partial_busy ]]; then
    printf 'Partial provider answer' > "$output"
    printf 'ERROR: busy\n' >&2; exit 7
fi
if [[ "$APR_QUEUE_MODE" == always_busy || ( "$APR_QUEUE_MODE" == busy && "$count" -eq 1 ) ]]; then printf 'ERROR: busy: another review is active\n' >&2; exit 7; fi
if [[ "$APR_QUEUE_MODE" == failed ]]; then
    printf 'The producer stopped before completing this review' > "$output"
    printf 'Deliberate fixture producer failure.\n' >&2
    exit 19
fi
if [[ "$APR_QUEUE_MODE" == slow ]]; then
    if [[ -n "${APR_QUEUE_RELEASE_FILE:-}" ]]; then
        waited=0
        while [[ ! -f "$APR_QUEUE_RELEASE_FILE" && "$waited" -lt 300 ]]; do
            sleep 0.1
            waited=$((waited + 1))
        done
    else
        sleep 2
    fi
fi
for ((i=0;i<100;i++)); do printf '%s %s.\n' "${APR_QUEUE_TEXT:-A complete useful queue review for}" "$slug"; done > "$output"
EOF
    chmod +x "$TEST_DIR/probe-bin/oracle"
    export APR_QUEUE_COUNT="$TEST_DIR/paid-count" APR_QUEUE_STARTS="$TEST_DIR/paid-starts" APR_QUEUE_MODE="${1:-success}"
    export APR_MAX_RETRIES=1 APR_INITIAL_BACKOFF=0 APR_BUSY_MIN_SLEEP=1 APR_BUSY_MAX_SLEEP=1 APR_BUSY_WAIT_SECONDS=8 APR_RECOVERY_WAIT_SECS=0
}

@test "queue CLI: offline add status cancel and doctor share human and robot state" {
    queue_test_workflow
    export APR_CHECK_UPDATES=1
    capture_streams bash "$APR_SCRIPT" queue add 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local first; first=$(jq -r .entry_id <<< "$CAPTURED_STDOUT")
    capture_streams bash "$APR_SCRIPT" robot queue add 2 --include-impl --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.round==2 and .data.include_impl' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot queue cancel "$first" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" queue doctor --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.counts.queued==1 and .counts.canceled==1 and (.entries|length)==2' <<< "$CAPTURED_STDOUT"
    [[ ! -f "$APR_QUEUE_PROBES" && ! -f "$APR_QUEUE_NETWORK" && ! -d .apr/runs ]]
}

@test "queue CLI: retained history larger than an OS argument still accepts and drains new work" {
    queue_test_workflow
    mkdir -p .apr/queue
    jq -nc --arg stamp "$(iso_timestamp)" '
        range(0;400) as $i | {schema_version:"1.0.0",ts:$stamp,workflow:"default",entry_id:("request-"+($i|tostring))} as $base |
        ($base+{event:"enqueue",event_id:("add-"+($i|tostring)),sequence:(2*$i+1),round:$i,include_impl:false}),
        ($base+{event:"cancel",event_id:("cancel-"+($i|tostring)),sequence:(2*$i+2),canceled_at:$stamp,
            reason:("Superseded after operator review. "+("archived "*20))})
    ' > .apr/queue/default.events.jsonl
    (( $(wc -c < .apr/queue/default.events.jsonl) > 131072 ))

    bash "$APR_SCRIPT" robot queue status --compact > "$TEST_DIR/status.json"
    jq -e '.ok and .data.counts.canceled==400 and (.data.entries|length)==400' "$TEST_DIR/status.json"
    (( $(wc -c < "$TEST_DIR/status.json") > 131072 ))
    bash "$APR_SCRIPT" queue add 401 --json > "$TEST_DIR/next.json"
    : > SPECIFICATION.md
    local result=0
    bash "$APR_SCRIPT" robot queue run --until-empty --compact > "$TEST_DIR/drained.json" || result=$?
    [[ "$result" -eq 4 && ! -f "$APR_QUEUE_PROBES" ]]
    jq -e '.code=="validation_failed" and .data.processed==1 and .data.failures==1 and
        .data.counts=={queued:0,running:0,done:0,failed:1,canceled:400}' "$TEST_DIR/drained.json"
}

@test "queue runner: actual public FIFO execution produces two bound useful answers and ledgers" {
    queue_test_producer
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/first-enqueue.json"
    bash "$APR_SCRIPT" robot queue add 2 --compact > "$TEST_DIR/second-enqueue.json"
    capture_streams bash "$APR_SCRIPT" robot queue run --until-empty --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.processed==2 and .data.counts.done==2 and all(.data.entries[];.execution.attempts_count==1 and .run_id!=null and .run_record_path!=null)' <<< "$CAPTURED_STDOUT"
    [[ $(cat "$APR_QUEUE_COUNT") -eq 2 ]]
    [[ $(cat "$APR_QUEUE_STARTS") == $'apr-default-round-1\napr-default-round-2' ]]
    local round id output_record
    for round in 1 2; do
        ledger_validate < ".apr/rounds/default/round_$round.meta.json"
        id=$(jq -r .queue_entry_id ".apr/rounds/default/round_$round.meta.json")
        output_record=$(jq -c --arg id "$id" '.data.entries[]|select(.entry_id==$id)' <<< "$CAPTURED_STDOUT")
        [[ $(jq -r .run_id <<< "$output_record") == "$(jq -r .run_id ".apr/rounds/default/round_$round.meta.json")" ]]
        [[ $(jq -r .output_observation.sha256 ".apr/rounds/default/round_$round.meta.json") == "$(document_sha256_stdin < ".apr/rounds/default/round_$round.md")" ]]
        [[ $(wc -c < ".apr/rounds/default/round_$round.md") -gt 2000 ]]
    done
    capture_streams bash "$APR_SCRIPT" queue run --once --json
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") -eq 2 ]]
    jq -e '.processed==0 and .counts.done==2' <<< "$CAPTURED_STDOUT"
}

@test "queue runner: once max and canceled scheduling execute only selected FIFO work" {
    queue_test_producer
    local round first
    for round in 1 2 3; do bash "$APR_SCRIPT" queue add "$round" --json > "$TEST_DIR/enqueue-$round.json"; done
    first=$(jq -r .entry_id "$TEST_DIR/enqueue-1.json")
    bash "$APR_SCRIPT" queue cancel "$first"
    capture_streams bash "$APR_SCRIPT" queue run --once --json
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") -eq 1 ]]
    jq -e '.processed==1 and .counts=={queued:1,running:0,done:1,failed:0,canceled:1}' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot queue run --max 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") -eq 2 ]]
    jq -e '.data.processed==1 and .data.counts.queued==0' <<< "$CAPTURED_STDOUT"
    [[ ! -f .apr/rounds/default/round_1.md ]]
    run bash "$APR_SCRIPT" robot queue run --max 0 --compact
    [[ "$status" -eq 2 ]]
}

@test "queue runner: local lint failure records failed queue and early ledger without Oracle" {
    queue_test_workflow
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/enqueue.json"
    cp SPECIFICATION.md "$TEST_DIR/spec-before"
    printf '' > SPECIFICATION.md
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_QUEUE_PROBES" ]]
    jq -e '.ok==false and .code=="validation_failed" and .data.counts.failed==1 and .data.entries[0].execution.attempts_count==0' <<< "$CAPTURED_STDOUT"
    jq -e '.state=="failed" and .outcome.code=="validation_failed" and .outcome.exit_code==4 and .queue_entry_id!=null and .execution.attempts_count==0' .apr/rounds/default/round_1.meta.json
}

@test "queue runner: actual busy producer waits then succeeds with matching wait counters" {
    queue_test_producer busy
    export APR_BUSY_WAIT_SECONDS=08
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/enqueue.json"
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") -eq 2 ]]
    jq -e '.ok and .data.entries[0].execution.attempts_count==2 and .data.entries[0].execution.busy_wait_count>0' <<< "$CAPTURED_STDOUT"
    [[ $(jq -c .execution .apr/rounds/default/round_1.meta.json) == "$(jq -c .data.entries[0].execution <<< "$CAPTURED_STDOUT")" ]]
}

@test "queue admission: await a direct worker and reuse its completed review without a second launch" {
    queue_test_producer slow
    export APR_QUEUE_RELEASE_FILE="$TEST_DIR/release-direct"
    unset APR_BUSY_WAIT_SECONDS
    bash "$APR_SCRIPT" robot run 1 --compact > "$TEST_DIR/direct.json"
    local run_id; run_id=$(jq -er .data.run_id "$TEST_DIR/direct.json")
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/add.json"
    bash "$APR_SCRIPT" robot queue run --once --compact > "$TEST_DIR/run.json" 2> "$TEST_DIR/wait.stderr" &
    local runner=$!
    for ((i=0;i<300;i++)); do
        if grep -q 'waiting for round 1' "$TEST_DIR/wait.stderr"; then break; fi
        kill -0 "$runner" 2>/dev/null || break
        sleep 0.05
    done
    grep -q 'waiting for round 1' "$TEST_DIR/wait.stderr"
    touch "$APR_QUEUE_RELEASE_FILE"
    wait "$runner"
    jq -e --arg id "$run_id" '.ok and .data.processed==1 and
        (.data.entries[0]|.run_id==$id and .status=="done" and .reused and .execution.attempts_count==0)' "$TEST_DIR/run.json"
    [[ $(cat "$APR_QUEUE_COUNT") == 1 ]]
}

@test "queue admission: busy timeout preserves untouched FIFO entries and canceled waits unblock later work" {
    queue_test_producer
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/add.json"
    local id; id=$(jq -er .entry_id "$TEST_DIR/add.json")
    bash "$APR_SCRIPT" queue add 2 --json > "$TEST_DIR/later.json"
    acquire_lock default 1
    cp .apr/queue/default.events.jsonl "$TEST_DIR/history"
    capture_streams env APR_BUSY_WAIT_SECONDS=01 bash "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" == 12 && ! -f "$APR_QUEUE_COUNT" ]]
    jq -e --arg id "$id" '.code=="busy" and .data.processed==0 and .data.counts.queued==2 and
        .data.blocked=={kind:"queue_admission",entry_id:$id,round:1}' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/history" .apr/queue/default.events.jsonl

    APR_BUSY_WAIT_SECONDS=infinite bash "$APR_SCRIPT" queue run --once --json > "$TEST_DIR/run.json" 2> "$TEST_DIR/wait.stderr" &
    local runner=$!
    for ((i=0;i<300;i++)); do
        if grep -q 'waiting for round 1' "$TEST_DIR/wait.stderr"; then break; fi
        kill -0 "$runner" 2>/dev/null || break
        sleep 0.05
    done
    bash "$APR_SCRIPT" queue cancel "$id"
    wait "$runner"
    jq -e '.counts.canceled==1 and .counts.done==1 and .entries[1].round==2 and .processed==1' "$TEST_DIR/run.json"
    [[ $(cat "$APR_QUEUE_COUNT") == 1 ]]
}

@test "queue runner: completed controller interruption reconciles same run without another producer" {
    queue_test_producer
    queue_append_event default enqueue interrupted '{"round":1,"include_impl":false}'
    queue_append_event default start interrupted "$(jq -nc --arg stamp "$(iso_timestamp)" '{runner_id:"interrupted-controller",started_at:$stamp}')"
    export APR_QUEUE_ENTRY_ID=interrupted
    bash "$APR_SCRIPT" robot run 1 --compact > "$TEST_DIR/original-launch.json"
    local record; record=$(jq -r .data.run_record_path "$TEST_DIR/original-launch.json")
    for ((i=0;i<100;i++)); do [[ ! -f "$record" ]] || break; sleep 0.1; done
    [[ -f "$record" && $(cat "$APR_QUEUE_COUNT") -eq 1 ]]
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") -eq 1 ]]
    jq -e '.data.counts.done==1 and .data.entries[0].run_id!=null' <<< "$CAPTURED_STDOUT"
    [[ $(jq -r .data.entries[0].run_id <<< "$CAPTURED_STDOUT") == "$(jq -r .run_id "$record")" ]]
}

# Stop the real drain just after it appends start, before it can invoke robot_run.
interrupt_queue_after_claim() {
    capture_streams bash -c '
        source "$1"
        eval "$(declare -f queue_mutate | sed "1s/queue_mutate/saved_queue_mutate/")"
        queue_mutate() {
            saved_queue_mutate "$@" || return $?
            [[ "$2" != start ]] || exit 77
        }
        queue_run_data default 1
    ' _ "$TEST_DIR/apr_functions.bash"
    [[ "$CAPTURED_STATUS" -eq 77 && ! -f "$APR_QUEUE_COUNT" ]]
    queue_status_data default | jq -e '.counts.running==1 and .entries[0].run_id==null'
}

@test "queue claim recovery: restart returns an undispatched head to FIFO and submits each round once" {
    queue_test_producer require_binding
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/head"
    bash "$APR_SCRIPT" queue add 2 --json > "$TEST_DIR/next"
    interrupt_queue_after_claim
    capture_streams bash "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") == 2 ]]
    jq -e '.data.counts.done==2 and [.data.entries[].round]==[1,2]' <<< "$CAPTURED_STDOUT"
    [[ $(cat "$APR_QUEUE_STARTS") == $'apr-default-round-1\napr-default-round-2' ]]
    jq -se --arg id "$(jq -r .entry_id "$TEST_DIR/head")" '
        [.[]|select(.entry_id==$id)|.event][:4]==["enqueue","start","release","start"]
    ' .apr/queue/default.events.jsonl
}

@test "queue claim recovery: a canceled undispatched claim releases later work without launching the canceled review" {
    queue_test_producer
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/head"
    bash "$APR_SCRIPT" queue add 2 --json > "$TEST_DIR/next"
    interrupt_queue_after_claim
    bash "$APR_SCRIPT" queue cancel "$(jq -r .entry_id "$TEST_DIR/head")"
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e '.data.counts.canceled==1 and .data.counts.done==1 and .data.entries[0].run_id==null' <<< "$CAPTURED_STDOUT"
    [[ $(cat "$APR_QUEUE_STARTS") == apr-default-round-2 ]]
}

@test "queue claim recovery: a durable run binding holds a missing ledger without duplicating work" {
    queue_test_producer
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/head"
    interrupt_queue_after_claim
    local entry
    entry=$(jq -r .entry_id "$TEST_DIR/head")
    queue_append_event default bind "$entry" '{"run_id":"round_1.Fixture","ledger_path":".apr/rounds/default/round_1.meta.json","run_record_path":".apr/runs/default/round_1.Fixture/terminal.meta.json"}' >/dev/null
    cp .apr/queue/default.events.jsonl "$TEST_DIR/uncertain-before"
    capture_streams bash "$APR_SCRIPT" robot queue run --recover --compact
    [[ "$CAPTURED_STATUS" -eq 12 && ! -f "$APR_QUEUE_COUNT" ]]
    cmp "$TEST_DIR/uncertain-before" .apr/queue/default.events.jsonl
}

@test "queue runner: unresolved started execution holds later work and never relaunches" {
    queue_test_producer
    queue_append_event default enqueue uncertain '{"round":1,"include_impl":false}'
    queue_append_event default start uncertain "$(jq -nc --arg stamp "$(iso_timestamp)" '{runner_id:"unknown-controller",started_at:$stamp}')"
    bash "$APR_SCRIPT" queue add 2 --json > "$TEST_DIR/later-enqueue.json"
    cp .apr/queue/default.events.jsonl "$TEST_DIR/uncertain-before"
    capture_streams bash "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 12 && ! -f "$APR_QUEUE_COUNT" ]]
    assert_json_value "$CAPTURED_STDOUT" .code busy
    cmp "$TEST_DIR/uncertain-before" .apr/queue/default.events.jsonl
    queue_status_data default | jq -e '.counts.running==1 and .counts.queued==1'
}

@test "queue runner: a competing controller is refused while the actual slow worker is preserved" {
    queue_test_producer slow
    export APR_QUEUE_RELEASE_FILE="$TEST_DIR/release-competing"
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/enqueue.json"
    bash "$APR_SCRIPT" robot queue run --once --compact > "$TEST_DIR/first-run.json" 2> "$TEST_DIR/first-run.stderr" &
    local runner_pid=$!
    for ((i=0;i<600;i++)); do [[ ! -f "$APR_QUEUE_COUNT" ]] || break; sleep 0.05; done
    [[ -f "$APR_QUEUE_COUNT" ]]
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    assert_json_value "$CAPTURED_STDOUT" .code busy
    touch "$APR_QUEUE_RELEASE_FILE"
    wait "$runner_pid"
    jq -e '.ok and .data.counts.done==1' "$TEST_DIR/first-run.json"
    [[ $(cat "$APR_QUEUE_COUNT") -eq 1 ]]
}

@test "queue runner: a private terminal published at dead-owner check reconciles without another producer" {
    queue_test_producer
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/enqueue.json"
    bash "$APR_SCRIPT" robot queue run --once --compact > "$TEST_DIR/completed.json"
    local entry record private run_id
    entry=$(queue_status_data default | jq -c .entries[0])
    record=.apr/rounds/default/round_1.meta.json
    run_id=$(jq -r .run_id "$record")
    private=".apr/runs/default/$run_id/terminal.meta.json"
    cp "$private" "$TEST_DIR/known-terminal"
    mv -n "$private" "$TEST_DIR/retained-terminal"
    cp "$record" "$TEST_DIR/known-canonical"
    mv -n "$record" "$TEST_DIR/retained-canonical"
    jq '.state="started"|.owner_pid=99999999|.finished_at=null|.duration_ms=null|.outcome={ok:null,code:null,exit_code:null,oracle_exit_code:null,output_path:null}|del(.output_observation)' "$TEST_DIR/known-canonical" > "$record"
    ledger_validate < "$record"
    kill() {
        [[ "$1" == -0 && "$2" == 99999999 ]] || return 1
        cp "$TEST_DIR/known-terminal" "$private"
        return 1
    }
    capture_streams queue_observe_run default "$entry"
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") -eq 1 ]]
    jq -e '.record.state=="finished" and .record.outcome.ok and .record.output_observation.bytes>2000' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/known-terminal" "$private"
    cmp "$TEST_DIR/retained-terminal" "$private"
}

@test "busy handoff: immediate refusal durably queues the requested inputs once and drains" {
    queue_test_producer always_busy
    export APR_MAX_RETRIES=3 APR_BUSY_WAIT_SECONDS=infinite
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --include-impl --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e '.ok and .code=="ok" and .data.status=="queued" and .data.policy=="enqueue" and .data.oracle_exit==7 and .data.include_impl' <<< "$CAPTURED_STDOUT"
    local id; id=$(jq -er .data.queue_entry_id <<< "$CAPTURED_STDOUT")
    jq -e --arg id "$id" '.deferred_queue_entry_id==$id and .state=="failed" and .outcome.code=="busy"' .apr/rounds/default/round_1.meta.json
    export APR_QUEUE_MODE=success
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") == 2 ]]
    jq -e --arg id "$id" '.data.counts.done==1 and (.data.entries|length)==1 and .data.entries[0].entry_id==$id and .data.entries[0].include_impl' <<< "$CAPTURED_STDOUT"
}

@test "busy handoff: lost receipts reuse the same pending request after capacity returns" {
    queue_test_producer always_busy
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local id origin target before="$TEST_DIR/initial-ledger"
    id=$(jq -er .data.queue_entry_id <<< "$CAPTURED_STDOUT")
    origin=$(jq -er .data.run_id <<< "$CAPTURED_STDOUT")
    target=$(jq -er --arg id "$id" '.data.result_target | select(.=="queue:default:"+$id)' <<< "$CAPTURED_STDOUT")
    capture_streams bash "$APR_SCRIPT" robot result "$target" --compact
    [[ "$CAPTURED_STATUS" == 12 ]]
    jq -e '.code=="busy" and .data.status=="queued" and .data.run_id==null and .data.terminal==false' <<< "$CAPTURED_STDOUT"
    cp .apr/rounds/default/round_1.meta.json "$before"
    export APR_QUEUE_MODE=success
    local caller jobs=()
    for caller in 1 2 3; do
        bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact > "$TEST_DIR/repeated-$caller" 2> "$TEST_DIR/repeated-$caller.err" &
        jobs+=($!)
    done
    for caller in "${jobs[@]}"; do wait "$caller"; done
    for caller in 1 2 3; do
        jq -e --arg id "$id" --arg origin "$origin" '.ok and .data.status=="queued" and .data.reused and
            .data.queue_entry_id==$id and .data.run_id==$origin and .data.result_target==("queue:default:"+$id)' "$TEST_DIR/repeated-$caller"
    done
    cmp "$before" .apr/rounds/default/round_1.meta.json
    [[ $(cat "$APR_QUEUE_COUNT") == 1 && $(wc -l < .apr/queue/default.events.jsonl) -eq 1 ]]
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") == 2 ]]
    bash "$APR_SCRIPT" robot result "$target" --compact | jq -e --arg origin "$origin" --arg id "$id" '
        .ok and .data.output_verified and .data.queue_entry_id==$id and .data.run_id!=$origin and .data.answer.bytes>0'
    capture_streams bash "$APR_SCRIPT" robot run 1 --resume --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") == 2 ]]
    jq -e '.data.status=="completed"' <<< "$CAPTURED_STDOUT"
}

@test "busy handoff: policy or input drift holds the original request until cancellation" {
    queue_test_producer always_busy
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local id; id=$(jq -er .data.queue_entry_id <<< "$CAPTURED_STDOUT")
    export APR_QUEUE_MODE=success APR_REQUIRE_ACK=1
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 12 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e --arg id "$id" '.data.kind=="deferred_request_conflict" and .data.queue_entry_id==$id' <<< "$CAPTURED_STDOUT"
    unset APR_REQUIRE_ACK
    printf 'A newly edited requirement.\n' >> SPECIFICATION.md
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 12 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e --arg id "$id" '.data.kind=="deferred_request_conflict" and .data.queue_entry_id==$id' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot queue cancel "$id" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") == 2 ]]
}

@test "busy handoff: draining an edited approved plan cannot submit different inputs" {
    queue_test_producer always_busy
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local id; id=$(jq -er .data.queue_entry_id <<< "$CAPTURED_STDOUT")
    printf 'A requirement introduced after the original review request.\n' >> SPECIFICATION.md
    export APR_QUEUE_MODE=success
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ $(cat "$APR_QUEUE_COUNT") == 1 ]]
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e --arg id "$id" '.code=="attachment_mismatch" and .data.counts.failed==1 and
        .data.entries[0].entry_id==$id and .data.entries[0].execution.attempts_count==0' <<< "$CAPTURED_STDOUT"
}

@test "busy handoff: a changed Oracle route cannot receive an approved review" {
    queue_test_producer always_busy
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    export APR_QUEUE_MODE=success ORACLE_REMOTE_HOST=localhost:9443 ORACLE_REMOTE_TOKEN=queue-fixture-token
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 4 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e '.code=="attachment_mismatch" and .data.entries[0].execution.attempts_count==0' <<< "$CAPTURED_STDOUT"
}

@test "busy handoff: a completed answer to a different plan cannot settle the queue" {
    queue_test_producer always_busy
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    printf '\nA different revision request for the separately submitted review.\n' >> SPECIFICATION.md
    export APR_QUEUE_MODE=success
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") == 2 ]]
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 4 && $(cat "$APR_QUEUE_COUNT") == 2 ]]
    jq -e '.data.counts.failed==1 and .data.counts.done==0 and .data.entries[0].execution.attempts_count==0' <<< "$CAPTURED_STDOUT"
}

@test "busy handoff: a worker may redact identical approved sources but cannot send an edited directive" {
    queue_test_producer always_busy
    printf '\nA synthetic credential ghp_%036d for the review fixture.\n' 17 >> SPECIFICATION.md
    printf 'A directive source present at handoff.\n' > policy.md
    sed -i '/^template: |/a\  [[APR:FILE policy.md]]' .apr/workflows/default.yaml
    printf '\ntemplate_directives: true\n' >> .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot run 2 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    export APR_REDACT=1 APR_QUEUE_MODE=success
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") == 3 ]]
    jq -e 'any(.inputs.manifest.files[];.role=="spec" and .redaction.original_sha256!=.sha256)' .apr/rounds/default/round_1.meta.json
    printf 'An instruction changed after enqueueing.\n' > policy.md
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 4 && $(cat "$APR_QUEUE_COUNT") == 3 ]]
    jq -e '.code=="attachment_mismatch" and .data.counts.done==1 and .data.counts.failed==1' <<< "$CAPTURED_STDOUT"
}

@test "busy handoff: a concurrent handoff during provider discovery wins final admission" {
    queue_test_producer always_busy
    local bin
    bin=$(dirname "$(command -v oracle)")
    cp "$bin/oracle" "$bin/oracle-actual"
    cat > "$bin/oracle" <<'EOF'
#!/usr/bin/env bash
if [[ " $* " == *" --render "* && -n "${APR_TEST_DISCOVERY_BARRIER:-}" ]]; then
    touch "$APR_TEST_DISCOVERY_BARRIER"
    for ((i=0;i<500;i++)); do [[ ! -f "$APR_TEST_DISCOVERY_BARRIER.resume" ]] || break; sleep 0.03; done
fi
exec "${0%/*}/oracle-actual" "$@"
EOF
    chmod +x "$bin/oracle"
    local barrier="$TEST_DIR/discovery" first id
    APR_TEST_DISCOVERY_BARRIER="$barrier" bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact \
        > "$TEST_DIR/first.json" 2> "$TEST_DIR/first.err" &
    first=$!
    for ((i=0;i<400;i++)); do [[ ! -f "$barrier" ]] || break; sleep 0.03; done
    [[ -f "$barrier" ]]
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    id=$(jq -er .data.queue_entry_id <<< "$CAPTURED_STDOUT")
    touch "$barrier.resume"
    wait "$first"
    jq -e --arg id "$id" '.data.reused and .data.queue_entry_id==$id' "$TEST_DIR/first.json"
    [[ $(cat "$APR_QUEUE_COUNT") == 1 && $(wc -l < .apr/queue/default.events.jsonl) -eq 1 ]]
}

@test "busy handoff: a replacement caller sees the bound FIFO worker and an unsettled cancellation" {
    queue_test_producer always_busy
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local id run_id worker
    id=$(jq -er .data.queue_entry_id <<< "$CAPTURED_STDOUT")
    export APR_QUEUE_MODE=slow APR_QUEUE_RELEASE_FILE="$TEST_DIR/resume-worker"
    bash "$APR_SCRIPT" robot queue run --once --compact > "$TEST_DIR/drain.json" 2> "$TEST_DIR/drain.err" &
    worker=$!
    for ((i=0;i<500;i++)); do [[ $(cat "$APR_QUEUE_COUNT") == 2 ]] && break; sleep 0.03; done
    run_id=$(jq -er '.run_id' .apr/rounds/default/round_1.meta.json)
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$id" --arg run "$run_id" '.data.status=="running" and .data.queue_entry_id==$id and
        .data.run_id==$run and .data.attach_target==("run:default:"+$run)' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot queue cancel "$id" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e --arg id "$id" '.data.kind=="deferred_request_conflict" and .data.queue_entry_id==$id' <<< "$CAPTURED_STDOUT"
    touch "$APR_QUEUE_RELEASE_FILE"
    wait "$worker"
    [[ $(cat "$APR_QUEUE_COUNT") == 2 ]]
}

@test "busy handoff: the drain preserves verification ACK and size policies across different process environments" {
    queue_test_producer always_busy
    export APR_QUEUE_VERIFY_LOG="$TEST_DIR/composer-flags"
    export APR_VERIFY_COMPOSER=1 APR_REQUIRE_ACK=1 APR_SIZE_POLICY=warn-only APR_MAX_PROMPT_BYTES=7000 APR_MAX_BUNDLE_BYTES=30000
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.status=="queued"' <<< "$CAPTURED_STDOUT"
    jq -e '.deferred_policy=={verify_composer:true, require_ack:true, mode:"warn-only", max_prompt_bytes:7000, max_bundle_bytes:30000}' .apr/queue/default.events.jsonl

    export APR_QUEUE_MODE=success APR_VERIFY_COMPOSER=0 APR_REQUIRE_ACK=0 APR_SIZE_POLICY=strict APR_MAX_PROMPT_BYTES=8000 APR_MAX_BUNDLE_BYTES=40000
    capture_streams bash "$APR_SCRIPT" robot queue add 2 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot queue run --until-empty --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.counts.done==2 and (.data.entries[1]|has("deferred_policy")|not)' <<< "$CAPTURED_STDOUT"
    jq -e '.inputs.ack_requested and (.inputs.size_policy | .mode=="warn-only" and .max_prompt_bytes==7000 and .max_bundle_bytes==30000)' .apr/rounds/default/round_1.meta.json
    jq -e '(.inputs.ack_requested|not) and (.inputs.size_policy | .mode=="strict" and .max_prompt_bytes==8000 and .max_bundle_bytes==40000)' .apr/rounds/default/round_2.meta.json
    jq -e '.trust.composer_preview.status=="matched"' .apr/rounds/default/round_1.meta.json
    jq -e '.trust.composer_preview==null' .apr/rounds/default/round_2.meta.json
    [[ $(cat "$APR_QUEUE_VERIFY_LOG") == $'1\n1\n0' ]]
}

@test "manual queue policy: fail-on-warn prevents an unattended submission before Oracle discovery" {
    queue_test_producer success
    capture_streams bash "$APR_SCRIPT" queue add 1 --fail-on-warn --json
    [[ "$CAPTURED_STATUS" == 0 ]]
    jq -e '.strict_lint==true' <<< "$CAPTURED_STDOUT"
    printf 'Small.\n' > README.md
    capture_streams env APR_FAIL_ON_WARN=0 bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 4 && ! -e "$APR_QUEUE_COUNT" ]]
    jq -e '.code=="validation_failed" and .data.counts.failed==1' <<< "$CAPTURED_STDOUT"
    jq -e '.validation.strict and .execution.attempts_count==0' .apr/rounds/default/round_1.meta.json
}

@test "manual queue policy: exact checks and explicit byte limits survive a different worker environment" {
    queue_test_producer success
    capture_streams env APR_VERIFY_COMPOSER=1 APR_REQUIRE_ACK=1 APR_MAX_BUNDLE_BYTES=000030000 \
        APR_SIZE_POLICY=warn-only bash "$APR_SCRIPT" robot queue add 1 --compact
    [[ "$CAPTURED_STATUS" == 0 ]]
    jq -e '.data.request_policy=={verify_composer:true,require_ack:true,mode:"warn-only",max_bundle_bytes:30000}' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" queue add 2 --json
    [[ "$CAPTURED_STATUS" == 0 ]]
    capture_streams env APR_VERIFY_COMPOSER=0 APR_REQUIRE_ACK=0 APR_MAX_PROMPT_BYTES=8000 APR_MAX_BUNDLE_BYTES=45000 \
        APR_SIZE_POLICY=strict bash "$APR_SCRIPT" robot queue run --until-empty --compact
    [[ "$CAPTURED_STATUS" == 0 && $(cat "$APR_QUEUE_COUNT") == 2 ]]
    jq -e '.inputs.ack_requested and .trust.composer_preview.status=="matched" and
        (.inputs.size_policy | .mode=="warn-only" and .max_bundle_bytes==30000 and .max_prompt_bytes==8000)' .apr/rounds/default/round_1.meta.json
    jq -e '(.inputs.ack_requested|not) and .trust.composer_preview==null and
        (.inputs.size_policy | .mode=="strict" and .max_bundle_bytes==45000 and .max_prompt_bytes==8000)' .apr/rounds/default/round_2.meta.json
}

@test "manual queue policy: malformed settings fail offline without publishing an unusable receipt" {
    queue_test_workflow
    local setting
    for setting in APR_REDACT=no APR_FAIL_ON_WARN=yes APR_REQUIRE_ACK=2 APR_VERIFY_COMPOSER=-1 \
        APR_SIZE_POLICY=unknown APR_MAX_PROMPT_BYTES=000 APR_MAX_BUNDLE_BYTES= APR_MAX_BUNDLE_BYTES=1234567890; do
        capture_streams env "$setting" bash "$APR_SCRIPT" robot queue add 3 --compact
        [[ "$CAPTURED_STATUS" == 4 ]]
        jq -e '.ok==false and .code=="config_error"' <<< "$CAPTURED_STDOUT"
    done
    [[ ! -e .apr/queue/default.events.jsonl && ! -e "$APR_QUEUE_PROBES" ]]
}

@test "pinned queue: offline approval uses exact settings at launch and reuses the same review" {
    queue_test_producer success
    export APR_REQUIRE_ACK=1 APR_MAX_BUNDLE_BYTES=30000
    capture_streams bash "$APR_SCRIPT" robot queue add 1 --pin-inputs --compact
    [[ "$CAPTURED_STATUS" == 0 && ! -e "$APR_QUEUE_COUNT" && ! -e "$APR_QUEUE_NETWORK" ]]
    local pin; pin=$(jq -er '.data.pinned_inputs_sha256|select(test("^[0-9a-f]{64}$"))' <<< "$CAPTURED_STDOUT")
    jq -e '.data.deferred_policy.require_ack and .data.deferred_policy.max_bundle_bytes==30000' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" queue add --pin-inputs 1 --json
    [[ "$CAPTURED_STATUS" == 0 ]]
    assert_json_value "$CAPTURED_STDOUT" .pinned_inputs_sha256 "$pin"
    export APR_REQUIRE_ACK=0 APR_MAX_BUNDLE_BYTES=45000
    capture_streams bash "$APR_SCRIPT" robot queue run --until-empty --compact
    [[ "$CAPTURED_STATUS" == 0 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e '.data.counts.done==2 and .data.entries[1].reused' <<< "$CAPTURED_STDOUT"
    jq -e '.inputs.ack_requested and .inputs.size_policy.max_bundle_bytes==30000' .apr/rounds/default/round_1.meta.json
}

@test "pinned queue: document edits fail before submission while late-bound entries use the edit" {
    queue_test_producer success
    bash "$APR_SCRIPT" queue add 1 --pin-inputs --json
    bash "$APR_SCRIPT" queue add 2 --json
    printf '\nA consequential change made after approving review 1.\n' >> SPECIFICATION.md
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 4 && ! -e "$APR_QUEUE_COUNT" ]]
    jq -e '.data.entries[0].execution.attempts_count==0 and .data.entries[0].code=="attachment_mismatch"' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 0 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    local hash; hash=$(document_sha256_stdin < SPECIFICATION.md)
    jq -e --arg hash "$hash" '.inputs.manifest.files|any(.role=="spec" and .sha256==$hash)' .apr/rounds/default/round_2.meta.json
}

@test "pinned queue: route changes are refused before external routing and the journal contains only the digest" {
    queue_test_producer success
    export ORACLE_REMOTE_POOL='alpha.test:8787,beta.test:8787' ORACLE_REMOTE_TOKEN='private-route-fixture'
    printf '\nPrivate document fixture content.\n' >> README.md
    bash "$APR_SCRIPT" robot queue add 1 --pin-inputs --compact
    run grep -F -e alpha.test -e beta.test -e "$ORACLE_REMOTE_TOKEN" -e 'Private document fixture' .apr/queue/default.events.jsonl
    [[ "$status" == 1 && ! -e "$APR_QUEUE_NETWORK" ]]
    export ORACLE_REMOTE_POOL='beta.test:8787,alpha.test:8787'
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 4 && ! -e "$APR_QUEUE_COUNT" && ! -e "$APR_QUEUE_NETWORK" ]]
    jq -e '.data.entries[0].code=="attachment_mismatch"' <<< "$CAPTURED_STDOUT"
}

@test "pinned queue: busy retry retains original pin and refuses a later worker content transformation" {
    queue_test_producer always_busy
    export APR_BUSY_WAIT_SECONDS=0
    mkdir -p "$HOME/.oracle/sessions"
    printf 'Fixture token ghp_%036d\n' 31 >> SPECIFICATION.md
    capture_streams bash "$APR_SCRIPT" robot queue add 1 --pin-inputs --compact
    [[ "$CAPTURED_STATUS" == 0 ]]
    local id pin; id=$(jq -er .data.entry_id <<< "$CAPTURED_STDOUT"); pin=$(jq -er .data.pinned_inputs_sha256 <<< "$CAPTURED_STDOUT")
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 12 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    capture_streams bash "$APR_SCRIPT" robot queue retry "$id" --compact
    [[ "$CAPTURED_STATUS" == 0 ]]
    assert_json_value "$CAPTURED_STDOUT" .data.pinned_inputs_sha256 "$pin"
    export APR_QUEUE_MODE=success APR_REDACT=1
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 4 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e '.data.entries[0].code=="attachment_mismatch" and .data.entries[0].execution.attempts_count==0' <<< "$CAPTURED_STDOUT"
}

@test "pinned queue: invalid inputs return typed findings offline and leave the FIFO empty" {
    queue_test_workflow
    printf '  {{UNEXPANDED}}\n' >> .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" robot queue add 1 --pin-inputs --compact
    [[ "$CAPTURED_STATUS" == 4 && ! -e .apr/queue/default.events.jsonl && ! -e "$APR_QUEUE_PROBES" && ! -e "$APR_QUEUE_NETWORK" ]]
    jq -e '.code=="validation_failed" and (.data.errors|length)>0' <<< "$CAPTURED_STDOUT"
}

@test "pinned queue: an existing answer for a different approved workflow cannot satisfy the receipt" {
    queue_test_producer success
    bash "$APR_SCRIPT" robot queue add 1 --compact
    bash "$APR_SCRIPT" robot queue run --once --compact
    cp .apr/workflows/default.yaml "$TEST_DIR/original.yaml"
    printf '\n# The subsequently approved configuration.\n' >> .apr/workflows/default.yaml
    bash "$APR_SCRIPT" robot queue add 1 --pin-inputs --compact
    cp "$TEST_DIR/original.yaml" .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" != 0 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e '.data.counts.done==1 and (.data.entries[1].reused!=true)' <<< "$CAPTURED_STDOUT"
}

@test "queue privacy: deferred and manually queued reviews preserve explicitly enabled redaction" {
    queue_test_producer always_busy
    export APR_REDACT=1 APR_QUEUE_REDACT_LOG="$TEST_DIR/redaction-policy"
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot queue add 2 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    unset APR_REDACT
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 12 ]]
    jq -e '.code=="busy"' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot queue add 3 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    export APR_QUEUE_MODE=success
    capture_streams bash "$APR_SCRIPT" robot queue run --until-empty --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.counts.done==3 and ([.data.entries[]|.redact]==[true,true,null])' <<< "$CAPTURED_STDOUT"
    [[ $(cat "$APR_QUEUE_REDACT_LOG") == $'1\n1\n1\n0' ]]
    capture_streams bash "$APR_SCRIPT" robot queue add 4 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    export APR_REDACT=1
    capture_streams bash "$APR_SCRIPT" robot queue run --until-empty --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    [[ $(tail -n 1 "$APR_QUEUE_REDACT_LOG") == 1 ]]
}

@test "busy handoff: a detached refusal preserves strict lint when another process drains the queue" {
    queue_test_producer late_busy
    export APR_QUEUE_RELEASE_FILE="$TEST_DIR/release-busy"
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --fail-on-warn --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.status=="running" and .data.busy_policy=="enqueue" and .data.result_target==.data.attach_target' <<< "$CAPTURED_STDOUT"
    local ref terminal; ref=$(jq -er .data.attach_target <<< "$CAPTURED_STDOUT")
    terminal=$(jq -er .data.run_record_path <<< "$CAPTURED_STDOUT")
    touch "$APR_QUEUE_RELEASE_FILE"
    for ((i=0;i<600;i++)); do [[ ! -s "$terminal" ]] || break; sleep 0.05; done
    capture_streams bash "$APR_SCRIPT" robot run-status "$ref" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.outcome.code=="busy" and (.data.deferred_queue_entry_id|startswith("entry-"))' <<< "$CAPTURED_STDOUT"
    local target
    target=$(jq -er '.data|.deferred_result_target | select(startswith("queue:default:entry-"))' <<< "$CAPTURED_STDOUT")
    capture_streams bash "$APR_SCRIPT" robot result "$ref" --compact
    [[ "$CAPTURED_STATUS" == 12 ]]
    jq -e --arg ref "$ref" --arg target "$target" '.data.result_target==$ref and .data.status=="failed" and .data.deferred_result_target==$target' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot result "$target" --timeout 0 --compact
    [[ "$CAPTURED_STATUS" == 12 ]]
    jq -e '.data.status=="queued" and .data.run_id==null' <<< "$CAPTURED_STDOUT"
    printf 'Short spec.\n' > SPECIFICATION.md
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 4 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e '.data.counts.failed==1 and .data.entries[0].strict_lint' <<< "$CAPTURED_STDOUT"
}

@test "busy handoff: ambiguous new sessions and earlier producer attempts prevent deferral" {
    queue_test_producer new_session_busy
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 12 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    [[ ! -f .apr/queue/default.events.jsonl ]]
    export APR_QUEUE_MODE=prior_failure_busy APR_MAX_RETRIES=3 APR_QUEUE_COUNT="$TEST_DIR/fresh-count"
    capture_streams bash "$APR_SCRIPT" robot run 2 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 12 && $(cat "$APR_QUEUE_COUNT") == 2 ]]
    [[ ! -f .apr/queue/default.events.jsonl ]]
}

@test "busy handoff: uncertain output and incompatible options never enqueue" {
    queue_test_producer partial_busy
    capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 12 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e '.code=="busy" and (.data.queue_entry_id==null)' <<< "$CAPTURED_STDOUT"
    for option in --force --no-lint; do
        capture_streams bash "$APR_SCRIPT" robot run 1 --enqueue-if-busy "$option" --compact
        [[ "$CAPTURED_STATUS" -eq 2 ]]
    done
    capture_streams bash "$APR_SCRIPT" robot validate 1 --enqueue-if-busy --compact
    [[ "$CAPTURED_STATUS" -eq 2 && ! -f .apr/queue/default.events.jsonl ]]
}

@test "queue runner: explicit busy exhaustion retains pending work and blocks later producer launches" {
    queue_test_producer always_busy
    export APR_BUSY_WAIT_SECONDS=0
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/first-enqueue.json"
    bash "$APR_SCRIPT" queue add 2 --json > "$TEST_DIR/second-enqueue.json"
    capture_streams bash "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 12 && $(cat "$APR_QUEUE_COUNT") -eq 1 ]]
    jq -e '.ok==false and .code=="busy" and .data.counts.running==1 and .data.counts.failed==0 and .data.counts.queued==1 and .data.entries[0].waiting_code=="busy" and .data.entries[0].execution.attempts_count==1' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 12 && $(cat "$APR_QUEUE_COUNT") -eq 1 ]]
    jq -e '.outcome.code=="busy" and .oracle_failure_kind=="busy" and .execution.attempts_count==1' .apr/rounds/default/round_1.meta.json
}

@test "queue runner: active cancellation preserves useful output and records its observed completion" {
    queue_test_producer slow
    export APR_QUEUE_RELEASE_FILE="$TEST_DIR/release-cancel"
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/enqueue.json"
    local id runner_pid
    id=$(jq -r .entry_id "$TEST_DIR/enqueue.json")
    bash "$APR_SCRIPT" robot queue run --once --compact > "$TEST_DIR/run.json" 2> "$TEST_DIR/run.stderr" &
    runner_pid=$!
    for ((i=0;i<600;i++)); do [[ ! -f "$APR_QUEUE_COUNT" ]] || break; sleep 0.05; done
    [[ -f "$APR_QUEUE_COUNT" ]]
    bash "$APR_SCRIPT" robot queue cancel "$id" --compact > "$TEST_DIR/cancel.json"
    touch "$APR_QUEUE_RELEASE_FILE"
    wait "$runner_pid"
    jq -e '.ok and .data.counts.canceled==1 and .data.entries[0].status=="canceled" and .data.entries[0].execution_status=="done" and .data.entries[0].output_path!=null' "$TEST_DIR/run.json"
    [[ $(cat "$APR_QUEUE_COUNT") -eq 1 && $(wc -c < .apr/rounds/default/round_1.md) -gt 2000 ]]
    capture_streams bash "$APR_SCRIPT" queue run --once --json
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") -eq 1 ]]
}

@test "queue runner: existing useful answer is preserved and a duplicate request never pays" {
    queue_test_producer
    mkdir -p .apr/rounds/default
    for ((i=0;i<100;i++)); do printf 'Earlier useful answer that must survive.\n'; done > .apr/rounds/default/round_1.md
    cp .apr/rounds/default/round_1.md "$TEST_DIR/prior-answer"
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/enqueue.json"
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_QUEUE_COUNT" ]]
    jq -e '.code=="validation_failed" and .data.counts.failed==1 and .data.entries[0].execution.attempts_count==0' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/prior-answer" .apr/rounds/default/round_1.md
}

@test "queue runner: a repeated request reuses the verified result offline and preserves its ledger" {
    queue_test_producer
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/first.json"
    bash "$APR_SCRIPT" robot queue run --compact > "$TEST_DIR/first-run.json"
    local canonical=.apr/rounds/default/round_1.meta.json
    cp "$canonical" "$TEST_DIR/paid-ledger"
    local previous_id; previous_id=$(jq -r .run_id "$canonical")
    # Any provider discovery or execution on the second request is a failure.
    cat > "$TEST_DIR/probe-bin/oracle" <<'EOF'
#!/usr/bin/env bash
printf 'unexpected discovery or execution\n' >> "$APR_QUEUE_PROBES"
exit 99
EOF
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/duplicate.json"
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 && ! -f "$APR_QUEUE_PROBES" && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e --arg id "$previous_id" '.ok and .data.counts.done==2 and .data.processed==1 and
        (.data.entries[1]|.status=="done" and .event=="reuse" and .reused and
        .run_id==$id and .execution.attempts_count==0 and .output_path==".apr/rounds/default/round_1.md")' <<< "$CAPTURED_STDOUT"
    cmp "$canonical" "$TEST_DIR/paid-ledger"
    jq -se --arg id "$(jq -r .entry_id "$TEST_DIR/duplicate.json")" \
        'map(select(.entry_id==$id)|.event)==["enqueue","reuse"]' .apr/queue/default.events.jsonl
    bash "$APR_SCRIPT" queue run --json | jq -e '.processed==0 and .counts.done==2'
}

@test "queue runner: existing output cannot satisfy a different selected bundle or changed bytes" {
    queue_test_producer
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/first.json"
    bash "$APR_SCRIPT" robot queue run --compact > "$TEST_DIR/first-run.json"
    bash "$APR_SCRIPT" queue add 1 --include-impl --json > "$TEST_DIR/different.json"
    local next; next=$(jq -r .entry_id "$TEST_DIR/different.json")
    # A valid answer by itself cannot prove that the requested inputs were used.
    run queue_try_reuse default "$next" 1 true
    [[ "$status" -eq 1 ]]
    cp .apr/rounds/default/round_1.md "$TEST_DIR/original-output"
    printf 'Edited review.\n' >> .apr/rounds/default/round_1.md
    run queue_try_reuse default "$next" 1 false
    [[ "$status" -eq 1 ]]
    cp "$TEST_DIR/original-output" .apr/rounds/default/round_1.md
    printf 'Additional requirement.\n' >> SPECIFICATION.md
    run queue_try_reuse default "$next" 1 false
    [[ "$status" -eq 1 ]]
    capture_streams bash "$APR_SCRIPT" robot queue run --compact
    [[ "$CAPTURED_STATUS" -eq 4 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e '.code=="validation_failed" and .data.counts.failed==1 and .data.counts.done==1' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/original-output" .apr/rounds/default/round_1.md
}

@test "queue runner: recovery rejects changed output bytes without paying or overwriting them" {
    queue_test_producer
    queue_append_event default enqueue changed '{"round":1,"include_impl":false}'
    queue_append_event default start changed "$(jq -nc --arg stamp "$(iso_timestamp)" '{runner_id:"interrupted-controller",started_at:$stamp}')"
    export APR_QUEUE_ENTRY_ID=changed
    bash "$APR_SCRIPT" robot run 1 --compact > "$TEST_DIR/launch.json"
    local record; record=$(jq -r .data.run_record_path "$TEST_DIR/launch.json")
    for ((i=0;i<100;i++)); do [[ ! -f "$record" ]] || break; sleep 0.1; done
    [[ -f "$record" ]]
    printf 'Useful subsequent edits.\n' >> .apr/rounds/default/round_1.md
    cp .apr/rounds/default/round_1.md "$TEST_DIR/changed-answer"
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 4 && $(cat "$APR_QUEUE_COUNT") -eq 1 ]]
    cmp "$TEST_DIR/changed-answer" .apr/rounds/default/round_1.md
    queue_status_data default | jq -e '.counts.running==1 and .counts.done==0'
}

@test "queue runner: twenty actual public requests drain in order with one execution each" {
    queue_test_producer
    local round expected=''
    for ((round=1;round<=20;round++)); do
        bash "$APR_SCRIPT" queue add "$round" --json > "$TEST_DIR/enqueue-$round.json"
        expected+="apr-default-round-$round"$'\n'
    done
    capture_streams bash "$APR_SCRIPT" robot queue run --until-empty --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") -eq 20 ]]
    jq -e '.ok and .data.processed==20 and .data.counts.done==20 and .data.counts.queued==0 and all(.data.entries[];.execution.attempts_count==1 and .run_id!=null)' <<< "$CAPTURED_STDOUT"
    [[ $(cat "$APR_QUEUE_STARTS") == "${expected%$'\n'}" ]]
    for ((round=1;round<=20;round++)); do
        ledger_validate < ".apr/rounds/default/round_$round.meta.json"
        [[ $(wc -c < ".apr/rounds/default/round_$round.md") -gt 2000 ]]
    done
}

@test "queue CLI: incompatible preview flags cannot accidentally execute queued paid work" {
    queue_test_producer
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/enqueue.json"
    cp .apr/queue/default.events.jsonl "$TEST_DIR/queued-before"
    local flag
    for flag in --dry-run --render --show-manifest --copy; do
        capture_streams bash "$APR_SCRIPT" queue run "$flag" --json
        [[ "$CAPTURED_STATUS" -eq 2 && ! -f "$APR_QUEUE_COUNT" ]]
        [[ "$CAPTURED_STDERR" == *'APR_ERROR_CODE=usage_error'* ]]
        cmp "$TEST_DIR/queued-before" .apr/queue/default.events.jsonl
    done
}

# Reconstruct an already-stranded request independently of any new prevention
# during force: its original canonical terminal is retained in the successor
# chain, while its private terminal name was never published.
queue_history_fixture() {
    local outcome="$1" depth="${2:-1}" stamp payload generation
    queue_test_producer
    [[ "$outcome" != failed ]] || export APR_QUEUE_MODE=failed
    export APR_QUEUE_HISTORY_ENTRY="history-$outcome"
    queue_append_event default enqueue "$APR_QUEUE_HISTORY_ENTRY" '{"round":1,"include_impl":false}' >/dev/null
    stamp=$(iso_timestamp)
    queue_append_event default start "$APR_QUEUE_HISTORY_ENTRY" "$(jq -nc --arg stamp "$stamp" \
        '{runner_id:"interrupted-controller",runner_pid:2147483647,started_at:$stamp}')" >/dev/null
    export APR_QUEUE_ENTRY_ID="$APR_QUEUE_HISTORY_ENTRY"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry --no-preflight
    if [[ "$outcome" == failed ]]; then [[ "$CAPTURED_STATUS" -eq 19 ]]; else [[ "$CAPTURED_STATUS" -eq 0 ]]; fi
    unset APR_QUEUE_ENTRY_ID
    export APR_QUEUE_HISTORY_RUN
    APR_QUEUE_HISTORY_RUN=$(jq -r .run_id .apr/rounds/default/round_1.meta.json)
    export APR_QUEUE_HISTORY_PRIVATE=".apr/runs/default/$APR_QUEUE_HISTORY_RUN/terminal.meta.json"
    cp "$APR_QUEUE_HISTORY_PRIVATE" "$TEST_DIR/original-terminal.json"
    cp .apr/rounds/default/round_1.md "$TEST_DIR/original-public-answer.md"
    payload=$(jq -nc --arg id "$APR_QUEUE_HISTORY_RUN" --arg private "$APR_QUEUE_HISTORY_PRIVATE" \
        '{run_id:$id,run_record_path:$private,ledger_path:".apr/rounds/default/round_1.meta.json"}')
    queue_append_event default bind "$APR_QUEUE_HISTORY_ENTRY" "$payload" >/dev/null

    export APR_QUEUE_MODE=success
    for ((generation=1;generation<=depth;generation++)); do
        export APR_QUEUE_TEXT="Replacement generation $generation preserves independent completed recommendations for"
        capture_streams bash "$APR_SCRIPT" run 1 --force --wait --no-retry --no-preflight
        [[ "$CAPTURED_STATUS" -eq 0 ]]
        if [[ "$generation" -eq 1 ]]; then
            export APR_QUEUE_HISTORY_SOURCE=".apr/runs/default/$(jq -r .run_id .apr/rounds/default/round_1.meta.json)/prior.meta.json"
        fi
    done
    mv "$APR_QUEUE_HISTORY_PRIVATE" "$TEST_DIR/interrupted-terminal-link.json"
    export APR_QUEUE_HISTORY_NEWEST APR_QUEUE_HISTORY_OUTPUT APR_QUEUE_HISTORY_PRODUCERS
    APR_QUEUE_HISTORY_NEWEST=$(jq -r .run_id .apr/rounds/default/round_1.meta.json)
    APR_QUEUE_HISTORY_OUTPUT=$(jq -r .outcome.output_path .apr/rounds/default/round_1.meta.json)
    APR_QUEUE_HISTORY_PRODUCERS=$(cat "$APR_QUEUE_COUNT")
    [[ "$APR_QUEUE_HISTORY_PRODUCERS" -eq $((depth+1)) ]]
    cp .apr/rounds/default/round_1.meta.json "$TEST_DIR/latest-canonical.json"
    cp "$APR_QUEUE_HISTORY_OUTPUT" "$TEST_DIR/latest-answer.md"
    bash "$APR_SCRIPT" queue add 2 --json > "$TEST_DIR/later-request.json"
}

queue_history_assert_preserved() {
    cmp "$TEST_DIR/latest-canonical.json" .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/latest-answer.md" "$APR_QUEUE_HISTORY_OUTPUT"
    cmp "$TEST_DIR/original-public-answer.md" .apr/rounds/default/round_1.md
    cmp "$TEST_DIR/original-terminal.json" "$APR_QUEUE_HISTORY_PRIVATE"
    [[ $(cat "$APR_QUEUE_COUNT") -eq "$APR_QUEUE_HISTORY_PRODUCERS" ]]
}

queue_history_assert_refused() {
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -ne 0 && ! -e "$APR_QUEUE_HISTORY_PRIVATE" ]]
    cmp "$TEST_DIR/held-events.jsonl" .apr/queue/default.events.jsonl
    cmp "$TEST_DIR/latest-canonical.json" .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/latest-answer.md" "$APR_QUEUE_HISTORY_OUTPUT"
    [[ $(cat "$APR_QUEUE_COUNT") -eq "$APR_QUEUE_HISTORY_PRODUCERS" ]]
}

@test "queue history: an interrupted successful terminal reconciles through multiple forced successors without relaunch" {
    queue_history_fixture finished 2
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    printf 'Recovered queue exit: %s\n' "$CAPTURED_STATUS"
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg id "$APR_QUEUE_HISTORY_RUN" --slurpfile original "$TEST_DIR/original-terminal.json" '
        .ok and .data.counts.done==1 and .data.counts.queued==1 and
        .data.entries[0].run_id==$id and .data.entries[0].execution==$original[0].execution and
        .data.entries[0].output_path==$original[0].outcome.output_path
    ' <<< "$CAPTURED_STDOUT"
    queue_history_assert_preserved
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") -eq $((APR_QUEUE_HISTORY_PRODUCERS+1)) ]]
    jq -e '.ok and .data.counts.done==2 and .data.counts.queued==0' <<< "$CAPTURED_STDOUT"
    [[ $(tail -n 1 "$APR_QUEUE_STARTS") == apr-default-round-2 ]]
}

@test "queue history: an interrupted failed terminal retains its original failure after a successful forced successor" {
    queue_history_fixture failed
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    printf 'Recovered queue exit: %s\n' "$CAPTURED_STATUS"
    [[ "$CAPTURED_STATUS" -eq 19 ]]
    jq -e --arg id "$APR_QUEUE_HISTORY_RUN" --slurpfile original "$TEST_DIR/original-terminal.json" '
        (.ok|not) and .code=="internal_error" and .data.counts.failed==1 and .data.counts.queued==1 and
        .data.entries[0].run_id==$id and .data.entries[0].execution==$original[0].execution and
        .data.entries[0].exit_code==$original[0].outcome.exit_code and .data.entries[0].exit_code==19
    ' <<< "$CAPTURED_STDOUT"
    queue_history_assert_preserved
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") -eq $((APR_QUEUE_HISTORY_PRODUCERS+1)) ]]
    jq -e '.ok and .data.counts.failed==1 and .data.counts.done==1 and .data.counts.queued==0' <<< "$CAPTURED_STDOUT"
    [[ $(tail -n 1 "$APR_QUEUE_STARTS") == apr-default-round-2 ]]
}

@test "queue history: unsafe lineage binding and original output cannot settle an interrupted request" {
    queue_history_fixture finished 2
    local prior=".apr/runs/default/$APR_QUEUE_HISTORY_NEWEST/prior.meta.json" output
    mv "$prior" "$TEST_DIR/retained-prior.json"
    ln -s "$TEST_DIR/retained-prior.json" "$prior"
    cp .apr/queue/default.events.jsonl "$TEST_DIR/held-events.jsonl"
    queue_history_assert_refused

    mv "$prior" "$TEST_DIR/retained-prior-link"
    cp "$TEST_DIR/latest-canonical.json" "$prior"
    queue_history_assert_refused
    cp "$TEST_DIR/retained-prior.json" "$prior"

    mv "$APR_QUEUE_HISTORY_SOURCE" "$TEST_DIR/retained-original-ancestor.json"
    jq '.queue_entry_id="another-request"' "$TEST_DIR/retained-original-ancestor.json" > "$APR_QUEUE_HISTORY_SOURCE"
    queue_history_assert_refused
    mv "$APR_QUEUE_HISTORY_SOURCE" "$TEST_DIR/rejected-original-binding.json"
    mv "$TEST_DIR/retained-original-ancestor.json" "$APR_QUEUE_HISTORY_SOURCE"

    output=$(jq -r .outcome.output_path "$TEST_DIR/original-terminal.json")
    printf '\nChanged original completed answer.\n' >> "$output"
    queue_history_assert_refused
    cp "$TEST_DIR/original-public-answer.md" "$output"
    mv "$output" "$TEST_DIR/retained-original-output.md"
    ln -s "$TEST_DIR/retained-original-output.md" "$output"
    queue_history_assert_refused
    mv "$output" "$TEST_DIR/rejected-original-output-link"
    mv "$TEST_DIR/retained-original-output.md" "$output"

    # The refusals do not poison the request: restoring the original evidence
    # makes the same retained outcome recoverable without another producer.
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    queue_history_assert_preserved
}

@test "queue result: wait follows one manual request, verifies claimless reuse and rejects an unrelated binding" {
    queue_test_producer
    local target id reused old_id run_id file reader
    bash "$APR_SCRIPT" robot queue add 1 --compact > "$TEST_DIR/manual.json"
    target=$(jq -er '.data | select(.result_target==("queue:"+.workflow+":"+.entry_id)) | .result_target' "$TEST_DIR/manual.json")
    id=$(jq -r .data.entry_id "$TEST_DIR/manual.json")
    capture_streams bash "$APR_SCRIPT" robot result "$target" --timeout 0 --compact
    [[ "$CAPTURED_STATUS" == 12 ]]
    jq -e --arg target "$target" '.code=="busy" and .data.result_target==$target and .data.status=="queued" and .data.terminal==false' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_QUEUE_COUNT" || $(cat "$APR_QUEUE_COUNT") == 0 ]]
    bash "$APR_SCRIPT" robot result "$target" --timeout 45 --compact > "$TEST_DIR/collected.json" &
    reader=$!
    bash "$APR_SCRIPT" robot queue run --once --compact > "$TEST_DIR/drained.json"
    wait "$reader"
    jq -e --arg id "$id" --arg target "$target" '.ok and .data.result_target==$target and
        (.data | .terminal and .output_verified and .queue_entry_id==$id and .run_queue_entry_id==$id and (.reused|not))' "$TEST_DIR/collected.json"
    run_id=$(jq -er .data.run_id "$TEST_DIR/collected.json")
    file=$(jq -er .data.outcome.output_path "$TEST_DIR/collected.json")
    bash "$APR_SCRIPT" result "$target" > "$TEST_DIR/paid-review.md"
    cmp "$file" "$TEST_DIR/paid-review.md"
    bash "$APR_SCRIPT" robot queue add 1 --compact > "$TEST_DIR/second.json"
    reused=$(jq -er .data.result_target "$TEST_DIR/second.json")
    bash "$APR_SCRIPT" robot queue run --once --compact > "$TEST_DIR/reused.json"
    bash "$APR_SCRIPT" robot result "$reused" --compact | jq -e --arg run "$run_id" --arg target "$reused" --arg prior "$id" '
        .ok and (.data | .reused and .result_target==$target and .run_id==$run and .run_queue_entry_id==$prior and .queue_entry_id!=$prior and .answer.bytes>0)'
    [[ $(cat "$APR_QUEUE_COUNT") == 1 ]]
    # Syntactically valid queue history that points a different dispatched
    # entry to this same paid run lacks the required reciprocal ledger binding.
    old_id=$id
    bash "$APR_SCRIPT" robot queue add 1 --compact > "$TEST_DIR/foreign.json"
    id=$(jq -r .data.entry_id "$TEST_DIR/foreign.json")
    target=$(jq -r .data.result_target "$TEST_DIR/foreign.json")
    queue_append_event default start "$id" "$(jq -nc --arg ts "$(iso_timestamp)" '{runner_id:"other",started_at:$ts}')" >/dev/null
    queue_append_event default finish "$id" "$(jq -c --arg id "$old_id" 'select(.entry_id==$id and .event=="finish")' .apr/queue/default.events.jsonl)" >/dev/null
    capture_streams bash "$APR_SCRIPT" robot result "$target" --compact
    [[ "$CAPTURED_STATUS" == 4 ]]
    jq -e '.code=="config_error" and (.data|has("answer")|not)' <<< "$CAPTURED_STDOUT"
}

@test "queue result: cancellation and recorded failure settle without an Oracle launch or a queue mutation" {
    queue_test_workflow
    local target id
    bash "$APR_SCRIPT" queue add 4 --json > "$TEST_DIR/manual.json"
    target=$(jq -er .result_target "$TEST_DIR/manual.json"); id=$(jq -er .entry_id "$TEST_DIR/manual.json")
    # An in-progress append cannot supply an outcome. Reading leaves every
    # byte intact so the real writer can finish its line.
    cp .apr/queue/default.events.jsonl "$TEST_DIR/prior"
    printf '{"schema_version"' >> .apr/queue/default.events.jsonl
    cp .apr/queue/default.events.jsonl "$TEST_DIR/partial"
    capture_streams bash "$APR_SCRIPT" robot result "$target" --timeout 0 --compact
    [[ "$CAPTURED_STATUS" == 12 ]]
    jq -e '.code=="busy" and .data.status=="queue_publication_pending" and .data.terminal==false' <<< "$CAPTURED_STDOUT"
    cmp .apr/queue/default.events.jsonl "$TEST_DIR/partial"
    cp "$TEST_DIR/prior" .apr/queue/default.events.jsonl
    bash "$APR_SCRIPT" queue cancel "$id" --json >/dev/null
    capture_streams bash "$APR_SCRIPT" robot result "$target" --wait --compact
    [[ "$CAPTURED_STATUS" == 1 ]]
    jq -e '.code=="canceled" and .data.terminal and .data.status=="canceled" and (.data|has("answer")|not)' <<< "$CAPTURED_STDOUT"
    bash "$APR_SCRIPT" queue add 7 --json > "$TEST_DIR/failed.json"
    target=$(jq -er .result_target "$TEST_DIR/failed.json"); id=$(jq -er .entry_id "$TEST_DIR/failed.json")
    queue_append_event default start "$id" "$(jq -nc --arg ts "$(iso_timestamp)" '{runner_id:"legacy",started_at:$ts}')" >/dev/null
    queue_append_event default fail "$id" "$(jq -nc --arg ts "$(iso_timestamp)" '{ok:false,code:"network_error",exit_code:10,finished_at:$ts}')" >/dev/null
    cp .apr/queue/default.events.jsonl "$TEST_DIR/history"
    capture_streams bash "$APR_SCRIPT" robot result "$target" --wait --compact
    [[ "$CAPTURED_STATUS" == 10 ]]
    jq -e '.code=="network_error" and .data.terminal and .data.run_id==null and .data.status=="failed"' <<< "$CAPTURED_STDOUT"
    cmp .apr/queue/default.events.jsonl "$TEST_DIR/history"
    [[ ! -e "$APR_QUEUE_PROBES" ]]
}

# Exercise retry with real CLI workers and retained producer evidence. The
# mock is only the provider boundary; queue/ledger/locks run unchanged.
queue_retry_test_hold() {
    queue_test_producer "${1:-always_busy}"
    export APR_BUSY_WAIT_SECONDS=0
    mkdir -p "$HOME/.oracle/sessions"
    bash "$APR_SCRIPT" robot queue add 1 --compact > "$TEST_DIR/retry-enqueue.json"
    APR_TEST_RETRY_ID=$(jq -er .data.entry_id "$TEST_DIR/retry-enqueue.json")
    APR_TEST_RETRY_TARGET=$(jq -er .data.result_target "$TEST_DIR/retry-enqueue.json")
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 12 ]]
    jq -e '.code=="busy" and .data.entries[0].waiting_code=="busy"' <<< "$CAPTURED_STDOUT"
    APR_TEST_REFUSED_RUN=$(jq -er .data.entries[0].run_id <<< "$CAPTURED_STDOUT")
    APR_TEST_REFUSED_RECORD=$(jq -er .data.entries[0].run_record_path <<< "$CAPTURED_STDOUT")
    [[ $(cat "$APR_QUEUE_COUNT") == 1 ]]
}

@test "queue retry: the same receipt and FIFO position collect a later successful attempt" {
    queue_retry_test_hold
    local old_run="$APR_TEST_REFUSED_RUN" target="$APR_TEST_RETRY_TARGET" id="$APR_TEST_RETRY_ID"
    cp "$APR_TEST_REFUSED_RECORD" "$TEST_DIR/refused-before.json"
    bash "$APR_SCRIPT" robot queue add 2 --compact > "$TEST_DIR/next-enqueue.json"
    capture_streams bash "$APR_SCRIPT" queue retry "$id" --json
    [[ "$CAPTURED_STATUS" == 0 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e --arg id "$id" --arg target "$target" --arg old "$old_run" '
        .entry_id==$id and .result_target==$target and .status=="queued" and .run_id==null and
        .waiting_code==null and .started_at==null and (.retry_history|length)==1 and .retry_history[0].run_id==$old
    ' <<< "$CAPTURED_STDOUT"
    cmp "$APR_TEST_REFUSED_RECORD" "$TEST_DIR/refused-before.json"
    capture_streams bash "$APR_SCRIPT" robot result "$target" --compact
    [[ "$CAPTURED_STATUS" == 12 ]]
    jq -e '.data.status=="queued" and (.data|has("answer")|not)' <<< "$CAPTURED_STDOUT"
    export APR_QUEUE_MODE=success
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 0 && $(cat "$APR_QUEUE_COUNT") == 2 ]]
    jq -e --arg id "$id" --arg old "$old_run" '.data.counts.done==1 and .data.counts.queued==1 and
        (.data.entries[0]|.entry_id==$id and .status=="done" and .run_id!=$old and .retry_history[0].run_id==$old)' <<< "$CAPTURED_STDOUT"
    bash "$APR_SCRIPT" robot result "$target" --compact | jq -e --arg target "$target" --arg old "$old_run" '
        .ok and .data.result_target==$target and .data.run_id!=$old and .data.output_verified and .data.answer.bytes>0'
    bash "$APR_SCRIPT" robot run-status "run:default:$old_run" --compact | jq -e '.ok and .data.status=="failed" and .data.outcome.code=="busy"'
    cmp "$APR_TEST_REFUSED_RECORD" "$TEST_DIR/refused-before.json"
}

@test "queue retry: repeated refusals survive an unbound controller restart without selecting older attempts" {
    queue_retry_test_hold
    local id="$APR_TEST_RETRY_ID" first="$APR_TEST_REFUSED_RUN" second
    bash "$APR_SCRIPT" robot queue retry "$id" --compact > "$TEST_DIR/retry-one.json"
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 12 && $(cat "$APR_QUEUE_COUNT") == 2 ]]
    second=$(jq -er .data.entries[0].run_id <<< "$CAPTURED_STDOUT")
    [[ "$first" != "$second" ]]
    bash "$APR_SCRIPT" robot queue retry "$id" --compact > "$TEST_DIR/retry-two.json"
    jq -e --arg first "$first" --arg second "$second" '.ok and .data.status=="queued" and
        [.data.retry_history[].run_id]==[$first,$second]' "$TEST_DIR/retry-two.json"
    queue_append_event default start "$id" "$(jq -nc --arg ts "$(iso_timestamp)" \
        '{runner_id:"interrupted-before-allocation",started_at:$ts,bind_before_submit:true}')" >/dev/null
    export APR_QUEUE_MODE=success
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 0 && $(cat "$APR_QUEUE_COUNT") == 3 ]]
    jq -e --arg first "$first" --arg second "$second" '.data.entries[0]|
        .status=="done" and .run_id!=$first and .run_id!=$second and [.retry_history[].run_id]==[$first,$second]' <<< "$CAPTURED_STDOUT"
    jq -se 'map(select(.event=="release"))|length==1' .apr/queue/default.events.jsonl
    bash "$APR_SCRIPT" robot result "$APR_TEST_RETRY_TARGET" --compact | jq -e '.ok and .data.output_verified'
}

@test "queue retry: refused input policies persist across different retry and worker environments" {
    export APR_VERIFY_COMPOSER=1 APR_REQUIRE_ACK=1 APR_FAIL_ON_WARN=1 APR_REDACT=1
    export APR_SIZE_POLICY=warn-only APR_MAX_PROMPT_BYTES=7000 APR_MAX_BUNDLE_BYTES=30000
    queue_retry_test_hold
    export APR_VERIFY_COMPOSER=0 APR_REQUIRE_ACK=0 APR_FAIL_ON_WARN=0 APR_REDACT=0
    export APR_SIZE_POLICY=strict APR_MAX_PROMPT_BYTES=8000 APR_MAX_BUNDLE_BYTES=40000
    capture_streams bash "$APR_SCRIPT" robot queue retry "$APR_TEST_RETRY_ID" --compact
    [[ "$CAPTURED_STATUS" == 0 ]]
    jq -e '.data.strict_lint and .data.redact and .data.accepted_inputs.redacted and
        .data.deferred_policy=={verify_composer:true,require_ack:true,mode:"warn-only",max_prompt_bytes:7000,max_bundle_bytes:30000}' <<< "$CAPTURED_STDOUT"
    export APR_QUEUE_MODE=success
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 0 && $(cat "$APR_QUEUE_COUNT") == 2 ]]
    jq -e '.validation.strict and .inputs.ack_requested and .trust.composer_preview.status=="matched" and
        (.inputs.manifest.files|any(.[];.redaction!=null)) and
        (.inputs.size_policy|.mode=="warn-only" and .max_prompt_bytes==7000 and .max_bundle_bytes==30000)' .apr/rounds/default/round_1.meta.json
}

@test "queue retry: changed approved sources cannot reach another producer" {
    queue_retry_test_hold
    bash "$APR_SCRIPT" robot queue retry "$APR_TEST_RETRY_ID" --compact > "$TEST_DIR/retried.json"
    printf '\nA different architecture that was never approved.\n' >> SPECIFICATION.md
    export APR_QUEUE_MODE=success
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 4 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e '.data.counts.failed==1 and .data.entries[0].execution.attempts_count==0' <<< "$CAPTURED_STDOUT"
    [[ ! -e .apr/rounds/default/round_1.md ]]
}

@test "queue retry: a different Oracle route cannot receive the approved inputs" {
    queue_retry_test_hold
    bash "$APR_SCRIPT" robot queue retry "$APR_TEST_RETRY_ID" --compact > "$TEST_DIR/retried.json"
    export APR_QUEUE_MODE=success ORACLE_REMOTE_HOST=other-host:9020 ORACLE_REMOTE_TOKEN=fixture-token
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 4 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e '.data.counts.failed==1 and .data.entries[0].execution.attempts_count==0' <<< "$CAPTURED_STDOUT"
}

@test "queue retry: late related sessions prevent a resubmission after an earlier successful retry command" {
    queue_retry_test_hold
    bash "$APR_SCRIPT" robot queue retry "$APR_TEST_RETRY_ID" --compact > "$TEST_DIR/retried.json"
    local sink
    sink="$(cd "${APR_TEST_REFUSED_RECORD%/*}" && pwd -P)/output.md"
    mkdir "$HOME/.oracle/sessions/delayed-accepted-review"
    jq -nc --arg output "$sink" --arg at "$(iso_timestamp)" \
        '{id:"delayed-accepted-review",createdAt:$at,status:"running",mode:"browser",options:{writeOutputPath:$output}}' \
        > "$HOME/.oracle/sessions/delayed-accepted-review/meta.json"
    export APR_QUEUE_MODE=success
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 4 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e '.data.counts.failed==1 and .data.entries[0].execution.attempts_count==0' <<< "$CAPTURED_STDOUT"
}

@test "queue retry: active controller and cancellation preserve the existing request without another submission" {
    queue_retry_test_hold
    cp .apr/queue/default.events.jsonl "$TEST_DIR/retry-before.jsonl"
    exec 6>>.apr/.locks/queue-runner.default.lock
    apr_kernel_lock 6
    capture_streams bash "$APR_SCRIPT" robot queue retry "$APR_TEST_RETRY_ID" --compact
    [[ "$CAPTURED_STATUS" == 12 ]]
    exec 6>&-
    cmp .apr/queue/default.events.jsonl "$TEST_DIR/retry-before.jsonl"
    bash "$APR_SCRIPT" robot queue cancel "$APR_TEST_RETRY_ID" --compact > "$TEST_DIR/canceled.json"
    cp .apr/queue/default.events.jsonl "$TEST_DIR/canceled-before.jsonl"
    capture_streams bash "$APR_SCRIPT" robot queue retry "$APR_TEST_RETRY_ID" --compact
    [[ "$CAPTURED_STATUS" == 12 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    cmp .apr/queue/default.events.jsonl "$TEST_DIR/canceled-before.jsonl"
    bash "$APR_SCRIPT" queue status --json | jq -e '.counts.canceled==1 and .entries[0].retry_history==null'
}

@test "queue retry: output appearing after refusal leaves the queue and evidence unchanged" {
    queue_retry_test_hold
    cp .apr/queue/default.events.jsonl "$TEST_DIR/retry-before.jsonl"
    printf 'A late partial answer from the original review.\n' > "${APR_TEST_REFUSED_RECORD%/*}/output.md"
    capture_streams bash "$APR_SCRIPT" robot queue retry "$APR_TEST_RETRY_ID" --compact
    [[ "$CAPTURED_STATUS" == 4 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    cmp .apr/queue/default.events.jsonl "$TEST_DIR/retry-before.jsonl"
    [[ $(cat "${APR_TEST_REFUSED_RECORD%/*}/output.md") == 'A late partial answer from the original review.' ]]
}

@test "queue retry: refused recovery inspection cannot invalidate a verified busy refusal" {
    queue_retry_test_hold
    local id="$APR_TEST_RETRY_ID" target="$APR_TEST_RETRY_TARGET" old="$APR_TEST_REFUSED_RUN"
    cp "$APR_TEST_REFUSED_RECORD" "$TEST_DIR/refused-before-recovery.json"

    capture_streams bash "$APR_SCRIPT" robot recover "run:default:$old" --compact
    [[ "$CAPTURED_STATUS" -eq 4 && $(cat "$APR_QUEUE_COUNT") -eq 1 ]]
    jq -e '.ok==false and .code=="validation_failed" and .data.kind=="recovery_unavailable"' <<< "$CAPTURED_STDOUT"
    cmp "$APR_TEST_REFUSED_RECORD" "$TEST_DIR/refused-before-recovery.json"

    capture_streams bash "$APR_SCRIPT" robot queue retry "$id" --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") -eq 1 ]]
    jq -e --arg target "$target" '.ok and .data.status=="queued" and .data.result_target==$target' <<< "$CAPTURED_STDOUT"
    export APR_QUEUE_MODE=success
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(cat "$APR_QUEUE_COUNT") -eq 2 ]]
    jq -e --arg id "$id" --arg old "$old" '.ok and .data.counts.done==1 and
        (.data.entries[0]|.entry_id==$id and .run_id!=$old)' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot result "$target" --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e --arg target "$target" '.ok and .data.result_target==$target and .data.output_verified and .data.answer.bytes>0' <<< "$CAPTURED_STDOUT"
    cmp "$APR_TEST_REFUSED_RECORD" "$TEST_DIR/refused-before-recovery.json"
}

# Exercise the interval after a real worker has published its answer but before
# the controller has appended its terminal event. Keep the exact first binding.
queue_result_interrupted_controller() {
    queue_test_producer "${1:-success}"
    bash "$APR_SCRIPT" robot queue add 1 --compact > "$TEST_DIR/receipt.json"
    RECEIPT=$(jq -er .data.result_target "$TEST_DIR/receipt.json")
    ENTRY=$(jq -er .data.entry_id "$TEST_DIR/receipt.json")
    local result=0 bound_at
    bash "$APR_SCRIPT" robot queue run --once --compact > "$TEST_DIR/drain.json" || result=$?
    if [[ "$APR_QUEUE_MODE" == failed ]]; then
        [[ "$result" == 1 ]]
        jq -e '.outcome|.code=="internal_error" and .exit_code==1 and .oracle_exit_code==19' .apr/rounds/default/round_1.meta.json
    else [[ "$result" == 0 ]]; fi
    LEDGER=$(jq -er .data.entries[0].run_record_path "$TEST_DIR/drain.json")
    cp .apr/queue/default.events.jsonl "$TEST_DIR/complete-history"
    bound_at=$(jq -ser --arg id "$ENTRY" '[.[]|select(.entry_id==$id and .event=="bind")][0].sequence' "$TEST_DIR/complete-history")
    head -n "$bound_at" "$TEST_DIR/complete-history" > .apr/queue/default.events.jsonl
    cp .apr/queue/default.events.jsonl "$TEST_DIR/stranded-history"
}

@test "bound receipt: a stopped controller cannot strand a verified answer or its integration" {
    queue_result_interrupted_controller
    local run_id output
    run_id=$(jq -er .run_id "$LEDGER")
    output=$(jq -er .outcome.output_path "$LEDGER")
    capture_streams bash "$APR_SCRIPT" robot result "$RECEIPT" --wait --timeout 4 --compact
    [[ "$CAPTURED_STATUS" == 0 ]]
    jq -e --arg entry "$ENTRY" --arg id "$run_id" --arg ref "$RECEIPT" '.ok and
        (.data|.queue_status=="running" and .status=="completed" and .terminal and .output_verified and
          .queue_entry_id==$entry and .run_queue_entry_id==$entry and .run_id==$id and .result_target==$ref)' <<< "$CAPTURED_STDOUT"
    bash "$APR_SCRIPT" result "$RECEIPT" > "$TEST_DIR/collected.md"
    cmp "$output" "$TEST_DIR/collected.md"
    bash "$APR_SCRIPT" robot integrate "$RECEIPT" --compact | jq -e --arg ref "$RECEIPT" '.ok and .data.result_target==$ref and (.data.prompt|length)>0'
    cmp .apr/queue/default.events.jsonl "$TEST_DIR/stranded-history"
    [[ $(cat "$APR_QUEUE_COUNT") == 1 ]]

    printf 'altered retained answer' >> "$output"
    capture_streams bash "$APR_SCRIPT" robot result "$RECEIPT" --compact
    [[ "$CAPTURED_STATUS" == 4 ]]
    jq -e '.code=="config_error" and (.data|has("answer")|not)' <<< "$CAPTURED_STDOUT"
    cmp .apr/queue/default.events.jsonl "$TEST_DIR/stranded-history"
}

@test "bound receipt: a different running claim cannot collect this worker and cancellation takes precedence" {
    queue_result_interrupted_controller
    local foreign foreign_id stamp bind
    bash "$APR_SCRIPT" robot queue add 1 --compact > "$TEST_DIR/foreign.json"
    foreign=$(jq -er .data.result_target "$TEST_DIR/foreign.json"); foreign_id=$(jq -er .data.entry_id "$TEST_DIR/foreign.json")
    stamp=$(iso_timestamp)
    queue_append_event default start "$foreign_id" "$(jq -nc --arg ts "$stamp" '{runner_id:"fixture",started_at:$ts,bind_before_submit:true}')" >/dev/null
    bind=$(jq -cs '.[-1]|{run_id,ledger_path,run_record_path}' "$TEST_DIR/stranded-history")
    queue_append_event default bind "$foreign_id" "$bind" >/dev/null
    capture_streams bash "$APR_SCRIPT" robot result "$foreign" --compact
    [[ "$CAPTURED_STATUS" == 4 ]]
    jq -e '.code=="config_error" and (.data|has("answer")|not)' <<< "$CAPTURED_STDOUT"
    bash "$APR_SCRIPT" robot queue cancel "$ENTRY" --compact >/dev/null
    capture_streams bash "$APR_SCRIPT" robot result "$RECEIPT" --wait --compact
    [[ "$CAPTURED_STATUS" == 1 ]]
    jq -e '.data.status=="canceled" and (.data|has("answer")|not)' <<< "$CAPTURED_STDOUT"
    [[ $(cat "$APR_QUEUE_COUNT") == 1 ]]
}

@test "bound receipt: a verified producer failure survives missing controller publication" {
    queue_result_interrupted_controller failed
    capture_streams bash "$APR_SCRIPT" robot result "$RECEIPT" --wait --timeout 4 --compact
    [[ "$CAPTURED_STATUS" == 1 ]]
    jq -e '.code=="internal_error" and .data.queue_status=="running" and .data.status=="failed" and .data.terminal and
        .data.outcome.exit_code==1 and .data.outcome.oracle_exit_code==19 and (.data|has("answer")|not)' <<< "$CAPTURED_STDOUT"
    cmp .apr/queue/default.events.jsonl "$TEST_DIR/stranded-history"
    [[ $(cat "$APR_QUEUE_COUNT") == 1 ]]
}

@test "bound receipt: waiting stops at a held refusal and follows the same receipt after retry" {
    queue_retry_test_hold
    cp .apr/queue/default.events.jsonl "$TEST_DIR/refusal-history"
    capture_streams bash "$APR_SCRIPT" robot result "$APR_TEST_RETRY_TARGET" --wait --timeout 4 --compact
    [[ "$CAPTURED_STATUS" == 12 ]]
    jq -e --arg id "$APR_TEST_RETRY_ID" '.code=="busy" and (.hint|contains("apr queue retry "+$id)) and
        (.data|.status=="waiting_for_retry" and .queue_status=="running" and (.terminal|not) and (has("answer")|not))' <<< "$CAPTURED_STDOUT"
    cmp .apr/queue/default.events.jsonl "$TEST_DIR/refusal-history"
    bash "$APR_SCRIPT" robot queue retry "$APR_TEST_RETRY_ID" --compact >/dev/null
    capture_streams bash "$APR_SCRIPT" robot result "$APR_TEST_RETRY_TARGET" --timeout 0 --compact
    [[ "$CAPTURED_STATUS" == 12 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    jq -e '.data.status=="queued" and .data.run_id==null and (.data|has("answer")|not)' <<< "$CAPTURED_STDOUT"
}

@test "bound receipt: a possible submission stops wait with its exact run evidence" {
    queue_test_producer new_session_busy
    mkdir -p "$HOME/.oracle/sessions"
    export APR_BUSY_WAIT_SECONDS=0
    bash "$APR_SCRIPT" robot queue add 1 --compact > "$TEST_DIR/receipt.json"
    local receipt run_id
    receipt=$(jq -er .data.result_target "$TEST_DIR/receipt.json")
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" == 12 && $(cat "$APR_QUEUE_COUNT") == 1 ]]
    run_id=$(jq -er '.data.entries[0].run_id' <<< "$CAPTURED_STDOUT")
    cp .apr/queue/default.events.jsonl "$TEST_DIR/uncertain-history"
    capture_streams bash "$APR_SCRIPT" robot result "$receipt" --wait --timeout 4 --compact
    [[ "$CAPTURED_STATUS" == 12 ]]
    jq -e --arg ref "run:default:$run_id" '.code=="busy" and (.hint|contains($ref)) and
        (.data|.queue_status=="running" and .status=="unresolved" and .attach_target==$ref and .submission_hold.status=="uncertain" and (has("answer")|not))' <<< "$CAPTURED_STDOUT"
    cmp .apr/queue/default.events.jsonl "$TEST_DIR/uncertain-history"
    [[ $(cat "$APR_QUEUE_COUNT") == 1 ]]
}

@test "queue range: one atomic event admits 70 FIFO requests with their individual receipts and policies" {
    queue_test_workflow
    bash "$APR_SCRIPT" queue add 90 --json > "$TEST_DIR/prior"
    APR_REQUIRE_ACK=1 APR_SIZE_POLICY=auto-trim bash "$APR_SCRIPT" robot queue add 00001..0070 --include-impl --fail-on-warn --compact > "$TEST_DIR/batch"
    jq -e '.ok and (.data|.first_round==1 and .last_round==70 and .count==70 and .workflow=="default" and
        [.entries[].round]==[range(1;71)] and ([.entries[].entry_id]|unique|length)==70 and
        all(.entries[];.result_target=="queue:default:"+.entry_id))' "$TEST_DIR/batch"
    bash "$APR_SCRIPT" queue add 0 --json > "$TEST_DIR/after"
    jq -se 'map(.event)==["enqueue","enqueue_range","enqueue"] and map(.sequence)==[1,2,3]' .apr/queue/default.events.jsonl
    bash "$APR_SCRIPT" robot queue status --compact | jq -e --slurpfile batch "$TEST_DIR/batch" '
        .data.counts.queued==72 and (.data.entries|map(.round))==([90]+[range(1;71)]+[0]) and
        (.data.entries[1:71]|map(.entry_id))==($batch[0].data.entries|map(.entry_id)) and
        all(.data.entries[1:71][];.include_impl and .strict_lint and .request_policy.require_ack and .request_policy.mode=="auto-trim")'
    metrics_execution_queue default | jq -se 'any(.[];.kind=="queue" and (.data|length)==72 and
        all(.data[];.queued_at|type=="string"))'
    [[ ! -e "$APR_QUEUE_PROBES" && ! -e "$APR_QUEUE_NETWORK" ]]
}

@test "queue range: cancellation and paid answers stay bound to individual rounds" {
    queue_test_producer require_binding
    bash "$APR_SCRIPT" robot queue add 1..3 --compact > "$TEST_DIR/receipts"
    local middle middle_ref first third
    first=$(jq -er .data.entries[0].result_target "$TEST_DIR/receipts")
    middle=$(jq -er .data.entries[1].entry_id "$TEST_DIR/receipts")
    middle_ref=$(jq -er .data.entries[1].result_target "$TEST_DIR/receipts")
    third=$(jq -er .data.entries[2].result_target "$TEST_DIR/receipts")
    bash "$APR_SCRIPT" queue cancel "$middle" --json >/dev/null
    bash "$APR_SCRIPT" robot queue run --until-empty --compact | jq -e '.ok and .data.counts.done==2 and .data.counts.canceled==1'
    [[ $(cat "$APR_QUEUE_COUNT") == 2 && $(cat "$APR_QUEUE_STARTS") == $'apr-default-round-1\napr-default-round-3' ]]
    bash "$APR_SCRIPT" result "$first" > "$TEST_DIR/first-answer.md"
    bash "$APR_SCRIPT" result "$third" > "$TEST_DIR/third-answer.md"
    cmp .apr/rounds/default/round_1.md "$TEST_DIR/first-answer.md"
    cmp .apr/rounds/default/round_3.md "$TEST_DIR/third-answer.md"
    capture_streams bash "$APR_SCRIPT" robot result "$middle_ref" --compact
    [[ "$CAPTURED_STATUS" == 1 ]]
    jq -e '.code=="canceled" and (.data|has("answer")|not)' <<< "$CAPTURED_STDOUT"
}

@test "queue range: malformed ranges and policy errors cannot publish a partial batch" {
    queue_test_workflow
    local span
    for span in 3..1 0..100 0..1000000000 ..2 -1..0 1...2 1..2..3; do
        capture_streams bash "$APR_SCRIPT" robot queue add "$span" --compact
        [[ "$CAPTURED_STATUS" == 2 ]]
        jq -e '.code=="usage_error"' <<< "$CAPTURED_STDOUT"
    done
    capture_streams bash "$APR_SCRIPT" robot queue add 1..4 --pin-inputs --compact
    [[ "$CAPTURED_STATUS" == 2 ]]
    jq -e '.code=="usage_error"' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" queue add --pin-inputs 1..4 --json
    [[ "$CAPTURED_STATUS" == 2 && ! -e .apr/queue/default.events.jsonl ]]
    capture_streams env APR_SIZE_POLICY=unknown bash "$APR_SCRIPT" robot queue add 1..4 --compact
    [[ "$CAPTURED_STATUS" == 4 ]]
    jq -e '.code=="config_error"' <<< "$CAPTURED_STDOUT"
    [[ ! -e .apr/queue/default.events.jsonl ]]
    bash "$APR_SCRIPT" queue add 00..099 --json | jq -e '.count==100 and .first_round==0 and .last_round==99'
    bash "$APR_SCRIPT" queue add 999999999..999999999 --json | jq -e '.count==1 and .entries[0].round==999999999'
    bash "$APR_SCRIPT" queue status --json | jq -e '.counts.queued==101'
}

@test "queue range: an interrupted write exposes no children and the next writer recovers all receipts once" {
    queue_test_workflow
    bash "$APR_SCRIPT" queue add 8..12 --json > "$TEST_DIR/range-ack"
    local journal=.apr/queue/default.events.jsonl
    cp "$journal" "$TEST_DIR/complete-range"
    head -c 90 "$TEST_DIR/complete-range" > "$journal"
    cp "$journal" "$TEST_DIR/torn-range"
    bash "$APR_SCRIPT" queue status --json | jq -e '.counts.queued==0 and (.entries|length)==0 and (.warnings|length)==1'
    cmp "$TEST_DIR/torn-range" "$journal"
    bash "$APR_SCRIPT" robot queue add 20 --compact >/dev/null
    head -n 1 "$journal" > "$TEST_DIR/recovered-line"
    cmp "$TEST_DIR/recovered-line" "$TEST_DIR/complete-range"
    bash "$APR_SCRIPT" queue status --json | jq -e --slurpfile batch "$TEST_DIR/range-ack" '
        .counts.queued==6 and [.entries[].round]==[8,9,10,11,12,20] and
        (.entries[:5]|map(.entry_id))==($batch[0].entries|map(.entry_id)) and (.warnings|length)==0'
}

@test "queue range: concurrent admissions publish two contiguous FIFO groups" {
    queue_test_workflow
    bash "$APR_SCRIPT" robot queue add 1..10 --compact > "$TEST_DIR/group-one" &
    local first=$!
    bash "$APR_SCRIPT" robot queue add 11..20 --compact > "$TEST_DIR/group-two" &
    local second=$!
    wait "$first"; wait "$second"
    jq -se 'length==2 and all(.[];.event=="enqueue_range") and map(.sequence)==[1,2]' .apr/queue/default.events.jsonl
    bash "$APR_SCRIPT" queue status --json | jq -e '.counts.queued==20 and
        ([.entries[].round] as $rounds | $rounds==[range(1;21)] or $rounds==([range(11;21)]+[range(1;11)]))'
}

@test "keyed range: concurrent callers receive one original set of 70 receipts" {
    queue_test_workflow
    bash "$APR_SCRIPT" queue add 01..070 --request-id nightly.42 --json > "$TEST_DIR/one" &
    local one=$!
    bash "$APR_SCRIPT" robot queue add --request-id nightly.42 1..70 --compact > "$TEST_DIR/two" &
    local two=$!
    wait "$one"; wait "$two"
    jq -se '.[0] as $a|.[1].data as $b|$a.batch_id==$b.batch_id and $a.entries==$b.entries and
        $a.request_id=="nightly.42" and $b.request_id==$a.request_id and ([$a.reused,$b.reused]|sort)==[false,true] and ($a.entries|length)==70' "$TEST_DIR/one" "$TEST_DIR/two"
    jq -se 'length==1 and .[0].event=="enqueue_range" and .[0].request_id=="nightly.42"' .apr/queue/default.events.jsonl
    bash "$APR_SCRIPT" queue status --json | jq -e '.counts.queued==70'
    [[ ! -e "$APR_QUEUE_PROBES" ]]
}

@test "keyed range: a lost acknowledgement preserves canceled and paid rounds across re-admission" {
    queue_test_producer require_binding
    bash "$APR_SCRIPT" robot queue add 3..4 --request-id deployment-1 --compact > "$TEST_DIR/ack"
    local id canceled done_ref
    id=$(jq -er .data.entries[0].entry_id "$TEST_DIR/ack")
    canceled=$(jq -er .data.entries[0].result_target "$TEST_DIR/ack")
    done_ref=$(jq -er .data.entries[1].result_target "$TEST_DIR/ack")
    bash "$APR_SCRIPT" queue cancel "$id" --json >/dev/null
    bash "$APR_SCRIPT" robot queue run --once --compact | jq -e '.ok and .data.counts.done==1 and .data.counts.canceled==1'
    cp .apr/queue/default.events.jsonl "$TEST_DIR/settled"
    bash "$APR_SCRIPT" robot queue add 3..4 --request-id deployment-1 --compact | jq -e --slurpfile old "$TEST_DIR/ack" '
        .ok and .data.reused and .data.entries==$old[0].data.entries and .data.batch_id==$old[0].data.batch_id'
    cmp .apr/queue/default.events.jsonl "$TEST_DIR/settled"
    capture_streams bash "$APR_SCRIPT" robot result "$canceled" --compact
    [[ "$CAPTURED_STATUS" == 1 ]]
    jq -e '.code=="canceled"' <<< "$CAPTURED_STDOUT"
    bash "$APR_SCRIPT" result "$done_ref" > "$TEST_DIR/obtained"
    cmp .apr/rounds/default/round_4.md "$TEST_DIR/obtained"
    [[ $(cat "$APR_QUEUE_COUNT") == 1 ]]
}

@test "keyed range: mismatched range and execution policies reject reuse while independent workflows admit the key" {
    queue_test_workflow
    export APR_REQUIRE_ACK=1 APR_MAX_BUNDLE_BYTES=50000
    bash "$APR_SCRIPT" queue add 1..4 --request-id approved --include-impl --json > "$TEST_DIR/first"
    cp .apr/queue/default.events.jsonl "$TEST_DIR/approved"
    local change
    for change in range impl budget strict; do
        case "$change" in
            range) capture_streams bash "$APR_SCRIPT" robot queue add 1..5 --request-id approved --include-impl --compact ;;
            impl) capture_streams bash "$APR_SCRIPT" robot queue add 1..4 --request-id approved --compact ;;
            budget) capture_streams env APR_MAX_BUNDLE_BYTES=50001 bash "$APR_SCRIPT" robot queue add 1..4 --request-id approved --include-impl --compact ;;
            strict) capture_streams bash "$APR_SCRIPT" robot queue add 1..4 --request-id approved --include-impl --fail-on-warn --compact ;;
        esac
        [[ "$CAPTURED_STATUS" == 4 ]]
        jq -e --slurpfile first "$TEST_DIR/first" '.code=="validation_failed" and .data.kind=="request_id_conflict" and .data.batch_id==$first[0].batch_id' <<< "$CAPTURED_STDOUT"
        cmp .apr/queue/default.events.jsonl "$TEST_DIR/approved"
    done
    bash "$APR_SCRIPT" queue add 1..5 --request-id approved -w different --json | jq -e '.workflow=="different" and .reused==false'
    bash "$APR_SCRIPT" queue add 1..4 --include-impl --json | jq -e --slurpfile first "$TEST_DIR/first" '.batch_id!=$first[0].batch_id and (has("reused")|not)'
    [[ ! -e "$APR_QUEUE_PROBES" ]]
}

@test "keyed range: recovery of a torn first append returns the original receipts without a duplicate record" {
    queue_test_workflow
    bash "$APR_SCRIPT" queue add 1..70 --request-id nightly --json > "$TEST_DIR/lost"
    cp .apr/queue/default.events.jsonl "$TEST_DIR/full"
    head -c 90 "$TEST_DIR/full" > .apr/queue/default.events.jsonl
    bash "$APR_SCRIPT" robot queue add 1..70 --request-id nightly --compact | jq -e --slurpfile original "$TEST_DIR/lost" '
        .ok and .data.reused and .data.entries==$original[0].entries'
    cmp "$TEST_DIR/full" .apr/queue/default.events.jsonl
}

@test "keyed range: ambiguous batch identity and invalid keys fail closed" {
    queue_test_workflow
    local key
    for key in '/path' 'two words' '.leading' "$(printf '%0130d' 1)"; do
        capture_streams bash "$APR_SCRIPT" robot queue add 1..2 --request-id "$key" --compact
        [[ "$CAPTURED_STATUS" == 2 ]]; jq -e '.code=="usage_error"' <<< "$CAPTURED_STDOUT"
    done
    capture_streams bash "$APR_SCRIPT" robot queue add 1 --request-id one --compact
    [[ "$CAPTURED_STATUS" == 2 && ! -e .apr/queue/default.events.jsonl ]]
    bash "$APR_SCRIPT" queue add 1..2 --request-id one --json >/dev/null
    bash "$APR_SCRIPT" queue add 3..4 --request-id two --json >/dev/null
    cp .apr/queue/default.events.jsonl "$TEST_DIR/original"
    local member
    for member in entry_id request_id; do
        jq -cs --arg k "$member" '.[1][$k]=.[0][$k] | .[]' "$TEST_DIR/original" > .apr/queue/default.events.jsonl
        cp .apr/queue/default.events.jsonl "$TEST_DIR/ambiguous"
        capture_streams bash "$APR_SCRIPT" robot queue add 1..2 --request-id one --compact
        [[ "$CAPTURED_STATUS" == 4 ]]; jq -e '.code=="config_error"' <<< "$CAPTURED_STDOUT"
        cmp "$TEST_DIR/ambiguous" .apr/queue/default.events.jsonl
    done
}
