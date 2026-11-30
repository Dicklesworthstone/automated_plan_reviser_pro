#!/usr/bin/env bats
# Safe directives through public CLI paths. Oracle is a local recording process;
# these tests do not claim live-provider or model-response qualification.
load '../helpers/test_helper'

setup() {
    setup_test_environment
    cd "$TEST_PROJECT" || return
    setup_test_workflow default
    mkdir -p docs "$TEST_DIR/bin" "$TEST_DIR/capture"
    printf 'Original supporting context.\n\n' > 'docs/design notes.md'
    printf 'Literal shell-looking path.\n' > 'docs/$(touch injected).md'
    export APR_TEMPLATE_CAPTURE="$TEST_DIR/capture" APR_NO_NPX=1
    export APR_MAX_RETRIES=1 APR_RECOVERY_WAIT_SECS=0 APR_BUSY_WAIT_SECONDS=0
    cat > "$TEST_DIR/bin/oracle" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "${1:-}" >> "$APR_TEMPLATE_CAPTURE/invocations"
case "${1:-}" in
    --version) printf 'oracle 1.0.0\n'; exit 0 ;;
    --help) printf '%s\n' '--notify --browser-attachments --write-output'; exit 0 ;;
    status) exit 0 ;;
    session) exit 19 ;;
esac
for argument in "$@"; do
    if [[ "$argument" == --render ]]; then
        printf 'render\n' >> "$APR_TEMPLATE_CAPTURE/render-probes"
        exit 0
    fi
done
printf 'producer\n' >> "$APR_TEMPLATE_CAPTURE/producers"
output=''
while [[ $# -gt 0 ]]; do
    case "$1" in
        -p) printf '%s' "$2" > "$APR_TEMPLATE_CAPTURE/prompt"; shift ;;
        --write-output) output="$2"; shift ;;
    esac
    shift
done
[[ -n "$output" ]] || exit 19
for ((line=0;line<100;line++)); do
    printf 'A complete useful review of the saved specification and supporting context.\n'
done > "$output"
EOF
    cat > "$TEST_DIR/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf 'unexpected network access\n' >> "$APR_TEMPLATE_CAPTURE/network"
exit 99
EOF
    chmod +x "$TEST_DIR/bin/oracle" "$TEST_DIR/bin/curl"
    export PATH="$TEST_DIR/bin:$PATH"
}

teardown() { teardown_test_environment; }

# Read the authored template on stdin so test data is never shell-evaluated.
template_workflow() {
    local enabled="${1:-true}"
    cat > .apr/workflows/default.yaml <<EOF
name: default
documents:
  readme: README.md
  spec: SPECIFICATION.md
oracle:
  model: "5.2 Thinking"
  thinking_time: heavy
rounds:
  output_dir: .apr/rounds/default
template_directives: $enabled
template: |
EOF
    while IFS= read -r line || [[ -n "$line" ]]; do
        printf '  %s\n' "$line" >> .apr/workflows/default.yaml
    done
}

template_wait_for_terminal() {
    local attempt
    for ((attempt=0;attempt<100;attempt++)); do
        if [[ -f .apr/rounds/default/round_1.meta.json ]] &&
           jq -e '.state=="finished" or .state=="failed"' .apr/rounds/default/round_1.meta.json >/dev/null; then
            return 0
        fi
        sleep 0.1
    done
    return 1
}

@test "templates: lint, offline robot render and human dry-run resolve identical safe directives" {
    template_workflow <<'EOF'
Review the supporting material:
[[APR:FILE "docs/design notes.md"]]END-CONTEXT
Digest: [[APR:SHA 'docs/design notes.md']]
Bytes: [[APR:SIZE "docs/design notes.md"]]
Excerpt: [[APR:EXCERPT "docs/design notes.md" 8]]
Literal path: [[APR:FILE 'docs/$(touch injected).md']]
EOF
    export APR_CHECK_UPDATES=1
    capture_streams bash "$APR_SCRIPT" robot render 1 --compact
    if [[ "$CAPTURED_STATUS" -ne 0 ]]; then
        printf '%s\n' "$CAPTURED_STDOUT" "$CAPTURED_STDERR" >&2
    fi
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    local preview="$CAPTURED_STDOUT" prompt digest bytes
    jq -e '.ok and .data.template_directives' <<< "$preview"
    prompt=$(jq -r .data.prompt <<< "$preview")
    digest=$(sha256sum 'docs/design notes.md' | cut -d ' ' -f 1)
    bytes=$(wc -c < 'docs/design notes.md' | tr -d '[:space:]')
    [[ "$prompt" == *$'Original supporting context.\n\nEND-CONTEXT'* ]]
    [[ "$prompt" == *"Digest: $digest"* && "$prompt" == *"Bytes: $bytes"* ]]
    [[ "$prompt" == *'Excerpt: Original'* && "$prompt" == *'Literal shell-looking path.'* ]]
    [[ "$prompt" != *'[[APR:'* && ! -e injected ]]
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.valid and .resolved.template_directives' <<< "$CAPTURED_STDOUT"
    [[ $(jq -r .resolved.prompt_hash <<< "$CAPTURED_STDOUT") == "$(jq -r .data.prompt_hash <<< "$preview")" ]]
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" && ! -e "$APR_TEMPLATE_CAPTURE/network" ]]
    unset APR_CHECK_UPDATES
    capture_streams bash "$APR_SCRIPT" run 1 --dry-run
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" == *"$prompt"* ]]
    # Human dry-run uses offline --render probes to negotiate supported flags.
    # The mock counts every invocation without that flag as a producer.
    [[ ! -e "$APR_TEMPLATE_CAPTURE/producers" && ! -e "$APR_TEMPLATE_CAPTURE/network" ]]
}

@test "templates: disabled directives fail even inside fences before provider discovery" {
    template_workflow false <<'EOF'
Review this example:
```text
[[APR:FILE "docs/design notes.md"]]
```
EOF
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    jq -e '.valid==false and (.errors|length)>0' <<< "$CAPTURED_STDOUT"
    [[ "$CAPTURED_STDOUT" == *template_directives* ]]
    capture_streams bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    jq -e '.ok==false' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" run 1 --dry-run
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" && ! -e "$APR_TEMPLATE_CAPTURE/network" ]]
}

@test "templates: traversal, absolute paths and escaping symlinks cannot reach a producer" {
    printf 'Outside project content.\n' > "$TEST_DIR/outside.md"
    ln -s "$TEST_DIR/outside.md" docs/outside.md
    local path
    for path in '../outside.md' "$TEST_DIR/outside.md" 'docs/outside.md'; do
        printf 'Review [[APR:FILE "%s"]].\n' "$path" | template_workflow
        capture_streams bash "$APR_SCRIPT" robot lint 1 --compact
        [[ "$CAPTURED_STATUS" -ne 0 ]]
        jq -e '.ok==false and (.data.errors|length)>0' <<< "$CAPTURED_STDOUT"
        capture_streams bash "$APR_SCRIPT" run 1 --dry-run
        [[ "$CAPTURED_STATUS" -ne 0 ]]
    done
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" ]]
}

@test "templates: inserted placeholders and nested directives fail final quality checks" {
    template_workflow <<'EOF'
Review the included notes:
[[APR:FILE "docs/design notes.md"]]
EOF
    local text
    for text in '{{UNRESOLVED_REVIEW}}' '[[APR:FILE README.md]]'; do
        printf '%s\n' "$text" > 'docs/design notes.md'
        capture_streams bash "$APR_SCRIPT" robot render 1 --compact
        [[ "$CAPTURED_STATUS" -ne 0 ]]
        jq -e '.ok==false' <<< "$CAPTURED_STDOUT"
        capture_streams bash "$APR_SCRIPT" robot run 1 --compact
        [[ "$CAPTURED_STATUS" -ne 0 ]]
    done
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" ]]
}

@test "templates: inline backticks cannot conceal placeholders from human or robot runs" {
    template_workflow false <<'EOF'
```inline example```
{{README}}
EOF
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.valid==false and any(.errors[].details.hits[]?; .line==2 and .text=="{{README}}")' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry
    [[ "$CAPTURED_STATUS" -eq 4 && "$CAPTURED_STDERR" == *APR_ERROR_CODE=validation_failed* ]]
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="validation_failed"' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" && ! -e "$APR_TEMPLATE_CAPTURE/network" ]]
}

@test "templates: strict expanded fence checks reject placeholder-bearing delimiter lines before Oracle" {
    template_workflow <<'EOF'
Review these literal examples:
[[APR:FILE "docs/design notes.md"]]
EOF
    printf '~~~text\n~~~ {{README}}\n~~~\n' > 'docs/design notes.md'
    capture_streams bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and (.data.prompt | contains("~~~ {{README}}"))' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --fail-on-warn --no-retry
    [[ "$CAPTURED_STATUS" -eq 4 && "$CAPTURED_STDERR" == *APR_ERROR_CODE=validation_failed* ]]
    capture_streams bash "$APR_SCRIPT" robot run 1 --fail-on-warn --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '.ok==false and .code=="validation_failed"' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" && ! -e "$APR_TEMPLATE_CAPTURE/network" ]]
}

@test "templates: a detached robot producer receives the previewed expansion" {
    template_workflow <<'EOF'
Review this precise context:
[[APR:FILE "docs/design notes.md"]]END-CONTEXT
EOF
    bash "$APR_SCRIPT" robot render 1 --compact > "$TEST_DIR/preview.json"
    jq -j .data.prompt "$TEST_DIR/preview.json" > "$TEST_DIR/expected-prompt"
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok' <<< "$CAPTURED_STDOUT"
    template_wait_for_terminal
    jq -e '.state=="finished" and .outcome.ok and .execution.attempts_count==1' .apr/rounds/default/round_1.meta.json
    cmp "$TEST_DIR/expected-prompt" "$APR_TEMPLATE_CAPTURE/prompt"
    [[ $(wc -l < "$APR_TEMPLATE_CAPTURE/producers") -eq 1 ]]
}

@test "templates: a queue producer records the exact expanded prompt" {
    template_workflow <<'EOF'
Review this precise context:
[[APR:FILE "docs/design notes.md"]]END-CONTEXT
EOF
    bash "$APR_SCRIPT" robot render 1 --compact > "$TEST_DIR/preview.json"
    jq -j .data.prompt "$TEST_DIR/preview.json" > "$TEST_DIR/expected-prompt"
    capture_streams bash "$APR_SCRIPT" robot queue add 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" queue status --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.counts.done==1 and .counts.failed==0' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/expected-prompt" "$APR_TEMPLATE_CAPTURE/prompt"
    [[ $(jq -r .inputs.prompt_hash .apr/rounds/default/round_1.meta.json) == "$(jq -r .data.prompt_hash "$TEST_DIR/preview.json")" ]]
    local digest
    digest=$(sha256sum 'docs/design notes.md' | cut -d ' ' -f 1)
    jq -e --arg digest "$digest" '.inputs.template_expansion |
        .enabled and .count==1 and .directives[0].directive=="FILE" and
        .directives[0].path=="docs/design notes.md" and .directives[0].source_sha256==$digest' \
        .apr/rounds/default/round_1.meta.json
}

@test "templates: replay preserves expanded bytes after the original supporting file changes" {
    template_workflow <<'EOF'
Review this precise context:
[[APR:FILE "docs/design notes.md"]]END-CONTEXT
EOF
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    printf 'Changed supporting file after the completed run.\n' > 'docs/design notes.md'
    capture_streams bash "$APR_SCRIPT" replay 1 --json --include-bytes
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.template_expansion.enabled and .template_expansion.count==1' <<< "$CAPTURED_STDOUT"
    jq -r .prompt.base64 <<< "$CAPTURED_STDOUT" | base64 --decode > "$TEST_DIR/replayed-prompt"
    cmp "$APR_TEMPLATE_CAPTURE/prompt" "$TEST_DIR/replayed-prompt"
    [[ $(cat "$TEST_DIR/replayed-prompt") == *'Original supporting context.'* ]]
    [[ $(cat "$TEST_DIR/replayed-prompt") != *'Changed supporting file'* ]]
    [[ $(wc -l < "$APR_TEMPLATE_CAPTURE/producers") -eq 1 ]]
}

@test "templates: a final FILE directive preserves trailing newlines through execution and replay" {
    template_workflow <<'EOF'
Review this precise context:
[[APR:FILE "docs/design notes.md"]]
EOF
    bash "$APR_SCRIPT" robot render 1 --compact > "$TEST_DIR/preview.json"
    jq -e '.ok and (.data.prompt | endswith("Original supporting context.\n\n")) and
        (.data.prompt | endswith("\n\n\n") | not)' "$TEST_DIR/preview.json"
    jq -j .data.prompt "$TEST_DIR/preview.json" > "$TEST_DIR/expected-prompt"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    cmp "$TEST_DIR/expected-prompt" "$APR_TEMPLATE_CAPTURE/prompt"
    local digest
    digest=$(sha256sum "$APR_TEMPLATE_CAPTURE/prompt" | cut -d ' ' -f 1)
    [[ "$digest" == "$(jq -r .data.prompt_hash "$TEST_DIR/preview.json")" ]]
    [[ "$digest" == "$(jq -r .inputs.prompt_hash .apr/rounds/default/round_1.meta.json)" ]]
    capture_streams bash "$APR_SCRIPT" replay 1 --json --include-bytes
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -r .prompt.base64 <<< "$CAPTURED_STDOUT" | base64 --decode > "$TEST_DIR/replayed-prompt"
    cmp "$TEST_DIR/expected-prompt" "$TEST_DIR/replayed-prompt"
}
