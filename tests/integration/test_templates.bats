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

# Legacy workflow migration remains offline, including validation and apply.
migration_workflow() {
    local readme="${1:-README.md}" implementation="${2-IMPLEMENTATION.md}"
    {
        printf 'name: default\ndocuments:\n'
        printf "  readme: '%s'\n  spec: SPECIFICATION.md\n  implementation: '%s'\n" "$readme" "$implementation"
        cat <<'EOF'
oracle:
  model: "5.2 Thinking"
  thinking_time: heavy
rounds:
  output_dir: .apr/rounds/default
template_directives: false  # Enable only after reviewing the migration.
private:
  template: |
    Leave {{PRIVATE_NOT_A_PROMPT}} unchanged.
template: |
  Read {{ readme }}.

  Compare it with {{SPEC}} and propose improvements.
template_with_impl: |-
  Read {{README}}, then {{ spec }}.
  Compare the implementation: {{ IMPL }}.
EOF
    } > .apr/workflows/default.yaml
}

@test "migration: preview validates both templates without changing workflows or probing providers" {
    migration_workflow
    cp .apr/workflows/default.yaml "$TEST_DIR/original.yaml"
    export APR_CHECK_UPDATES=1
    capture_streams bash "$APR_SCRIPT" workflow migrate --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.mode=="preview" and (.applied|not) and .applied_count==0 and (.workflows|length)==1 and
        .workflows[0].changed and .workflows[0].scan.replacements==5 and
        (.workflows[0].validations | length==2 and all(.[];.valid)) and
        (.workflows[0].diff | contains("+template_directives: true"))' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/original.yaml" .apr/workflows/default.yaml
    local candidate backup
    candidate=$(jq -r .workflows[0].candidate_path <<< "$CAPTURED_STDOUT")
    backup=$(jq -r .workflows[0].backup_path <<< "$CAPTURED_STDOUT")
    cmp "$TEST_DIR/original.yaml" "$backup"
    [[ $(cat "$candidate") == *'Leave {{PRIVATE_NOT_A_PROMPT}} unchanged.'* ]]
    [[ $(cat "$candidate") == *'template_directives: true  # Enable only after reviewing the migration.'* ]]
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" && ! -e "$APR_TEMPLATE_CAPTURE/network" ]]
}

@test "migration: explicit robot apply retains original bytes and mode and repeated apply is a no-op" {
    migration_workflow
    chmod 640 .apr/workflows/default.yaml
    local original_mode migrated_mode backup first
    original_mode=$(LC_ALL=C ls -ld .apr/workflows/default.yaml)
    original_mode=${original_mode%% *}
    cp .apr/workflows/default.yaml "$TEST_DIR/original.yaml"
    capture_streams bash "$APR_SCRIPT" robot workflow migrate --yes --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.mode=="apply" and .data.applied and .data.applied_count==1 and .data.workflows[0].applied' <<< "$CAPTURED_STDOUT"
    backup=$(jq -r .data.workflows[0].backup_path <<< "$CAPTURED_STDOUT")
    cmp "$TEST_DIR/original.yaml" "$backup"
    migrated_mode=$(LC_ALL=C ls -ld .apr/workflows/default.yaml)
    [[ "${migrated_mode%% *}" == "$original_mode" ]]
    first=$(cat .apr/workflows/default.yaml)
    capture_streams bash "$APR_SCRIPT" robot render 1 --include-impl --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.template_directives and
        (.data.prompt | contains("# Test Project") and contains("# Specification") and contains("# Implementation"))' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" workflow migrate --yes --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '(.applied|not) and .applied_count==0 and (.workflows[0].changed|not) and .workflows[0].scan.replacements==0' <<< "$CAPTURED_STDOUT"
    [[ $(cat .apr/workflows/default.yaml) == "$first" ]]
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" && ! -e "$APR_TEMPLATE_CAPTURE/network" ]]
}

@test "migration: configured paths with spaces and shell syntax remain literal" {
    migration_workflow 'docs/$(touch injected).md'
    capture_streams bash "$APR_SCRIPT" workflow migrate --yes --json
    [[ "$CAPTURED_STATUS" -eq 0 && ! -e injected ]]
    [[ $(cat .apr/workflows/default.yaml) == *'[[APR:FILE "docs/$(touch injected).md"]]'* ]]
    capture_streams bash "$APR_SCRIPT" robot render 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 && ! -e injected ]]
    jq -e '.ok and (.data.prompt|contains("Literal shell-looking path."))' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" ]]
}

@test "migration: ambiguous placeholders and unmapped implementation preserve the source" {
    local text
    for text in '{{CUSTOM_DOCUMENT}}' '{{IMPL}}' '{{README}}}' $'{{\nREADME\n}}'; do
        printf 'Review %s.\n' "$text" | template_workflow false
        cp .apr/workflows/default.yaml "$TEST_DIR/original.yaml"
        capture_streams bash "$APR_SCRIPT" robot workflow migrate --yes --compact
        [[ "$CAPTURED_STATUS" -eq 4 ]]
        jq -e '(.ok|not) and .code=="validation_failed" and (.data.applied|not) and
            (.data.workflows[0].scan.valid|not) and (.data.workflows[0].scan.errors|length)>0' <<< "$CAPTURED_STDOUT"
        cmp "$TEST_DIR/original.yaml" .apr/workflows/default.yaml
    done
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" ]]
}

@test "migration: project escape and post-expansion lint failure block application" {
    printf 'External source context.\n' > "$TEST_DIR/outside.md"
    migration_workflow '../outside.md'
    cp .apr/workflows/default.yaml "$TEST_DIR/original.yaml"
    capture_streams bash "$APR_SCRIPT" workflow migrate --yes --json
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    cmp "$TEST_DIR/original.yaml" .apr/workflows/default.yaml
    migration_workflow
    printf 'Unresolved document content: {{PRIVATE_PLACEHOLDER}}\n' >> README.md
    cp .apr/workflows/default.yaml "$TEST_DIR/original.yaml"
    capture_streams bash "$APR_SCRIPT" robot workflow migrate --yes --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '(.ok|not) and .code=="validation_failed" and (.data.applied|not) and
        any(.data.workflows[0].validations[];(.valid|not))' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/original.yaml" .apr/workflows/default.yaml
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" && ! -e "$APR_TEMPLATE_CAPTURE/network" ]]
}

@test "migration: all workflows are validated before any explicit batch apply" {
    migration_workflow
    cp .apr/workflows/default.yaml "$TEST_DIR/original.yaml"
    cat > .apr/workflows/broken.yaml <<'EOF'
readme: README.md
spec: SPECIFICATION.md
model: "5.2 Thinking"
thinking_time: heavy
output_dir: .apr/rounds/broken
template: |
  Review {{UNMAPPED_DOCUMENT}}.
EOF
    cp .apr/workflows/broken.yaml "$TEST_DIR/broken.yaml"
    capture_streams bash "$APR_SCRIPT" robot workflow migrate --all --yes --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '(.ok|not) and (.data.workflows|length)==2 and
        .data.applied_count==0 and all(.data.workflows[];(.applied|not))' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/original.yaml" .apr/workflows/default.yaml
    cmp "$TEST_DIR/broken.yaml" .apr/workflows/broken.yaml
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" ]]
}

@test "migration: explicit all applies every valid workflow and preserves private sections" {
    migration_workflow
    cp .apr/workflows/default.yaml .apr/workflows/second.yaml
    capture_streams bash "$APR_SCRIPT" workflow migrate --all --yes --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.applied and .applied_count==2 and (.workflows|length)==2 and all(.workflows[];.applied)' <<< "$CAPTURED_STDOUT"
    cmp .apr/workflows/default.yaml .apr/workflows/second.yaml
    [[ $(cat .apr/workflows/second.yaml) == *'{{PRIVATE_NOT_A_PROMPT}}'* ]]
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" ]]
}

@test "migration: noninteractive apply requires yes and symlinked workflows are refused" {
    migration_workflow
    cp .apr/workflows/default.yaml "$TEST_DIR/original.yaml"
    capture_streams bash "$APR_SCRIPT" workflow migrate --apply --json
    [[ "$CAPTURED_STATUS" -eq 2 ]]
    cmp "$TEST_DIR/original.yaml" .apr/workflows/default.yaml
    ln -s default.yaml .apr/workflows/linked.yaml
    capture_streams bash "$APR_SCRIPT" robot workflow migrate --yes -w linked --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '(.ok|not) and .code=="config_error"' <<< "$CAPTURED_STDOUT"
    cmp "$TEST_DIR/original.yaml" .apr/workflows/default.yaml
}

@test "migration: publication refuses an edit made after the replacement was prepared" {
    load_apr_functions
    migration_workflow
    local migration_race_source=.apr/workflows/default.yaml
    cp "$migration_race_source" "$TEST_DIR/original.yaml"
    printf 'A candidate that must never replace the concurrent edit.\n' > "$TEST_DIR/candidate.yaml"
    cp() {
        command cp "$@" || return $?
        if [[ "${1:-}" == -p && "${2:-}" == "$migration_race_source" ]]; then
            printf '# Concurrent user edit.\n' >> "$migration_race_source"
        fi
    }
    local original_hash candidate_hash
    original_hash=$(document_sha256_stdin < "$TEST_DIR/original.yaml")
    candidate_hash=$(document_sha256_stdin < "$TEST_DIR/candidate.yaml")
    capture_streams workflow_migration_publish "$migration_race_source" "$TEST_DIR/original.yaml" "$TEST_DIR/candidate.yaml" "$original_hash" "$candidate_hash"
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    [[ $(cat "$migration_race_source") == *'# Concurrent user edit.' ]]
    [[ $(cat "$migration_race_source") != *'A candidate that must never'* ]]
    [[ $(cat "$TEST_DIR/original.yaml") != *'# Concurrent user edit.'* ]]
}


@test "migration: a missing toggle is inserted inside one explicit YAML document" {
    migration_workflow
    {
        printf '%s\n' '---'
        sed '/^template_directives:/d' .apr/workflows/default.yaml
        printf '%s\n' '...'
    } > "$TEST_DIR/document.yaml"
    cp "$TEST_DIR/document.yaml" .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" robot workflow migrate --yes --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.applied' <<< "$CAPTURED_STDOUT"
    [[ $(head -n 1 .apr/workflows/default.yaml) == '---' ]]
    [[ $(sed -n '2p' .apr/workflows/default.yaml) == 'template_directives: true' ]]
    [[ $(tail -n 1 .apr/workflows/default.yaml) == '...' ]]
    capture_streams bash "$APR_SCRIPT" robot lint 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.ok and .data.resolved.template_directives' <<< "$CAPTURED_STDOUT"
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" ]]
}

@test "migration: multiple YAML documents and unsupported directives are refused without writes" {
    migration_workflow
    cp .apr/workflows/default.yaml "$TEST_DIR/base.yaml"
    local prefix suffix
    for prefix in '%YAML 1.2' '---'; do
        suffix=''
        [[ "$prefix" != '---' ]] || suffix=$'---\nprivate_notes: keep this separate document'
        {
            printf '%s\n' "$prefix"
            cat "$TEST_DIR/base.yaml"
            printf '%s\n' "$suffix"
        } > .apr/workflows/default.yaml
        cp .apr/workflows/default.yaml "$TEST_DIR/original.yaml"
        capture_streams bash "$APR_SCRIPT" robot workflow migrate --yes --compact
        [[ "$CAPTURED_STATUS" -eq 4 ]]
        jq -e '(.ok|not) and .code=="validation_failed" and (.data.applied|not) and
            (.data.workflows[0].scan.valid|not)' <<< "$CAPTURED_STDOUT"
        cmp "$TEST_DIR/original.yaml" .apr/workflows/default.yaml
    done
}

@test "migration: staging failures retain structured robot errors and source bytes" {
    migration_workflow
    cp .apr/workflows/default.yaml "$TEST_DIR/original.yaml"
    printf 'This is a file, not a staging directory.\n' > .apr/migrations
    capture_streams bash "$APR_SCRIPT" robot workflow migrate --yes --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e '(.ok|not) and .code=="config_error" and (.data.applied|not)' <<< "$CAPTURED_STDOUT"
    [[ "$CAPTURED_STDERR" == *'APR_ERROR_CODE=config_error'* ]]
    cmp "$TEST_DIR/original.yaml" .apr/workflows/default.yaml
    [[ ! -e "$APR_TEMPLATE_CAPTURE/invocations" ]]
}


@test "migration: a candidate changed after validation cannot replace the reviewed source" {
    load_apr_functions
    migration_workflow
    cp .apr/workflows/default.yaml "$TEST_DIR/original.yaml"
    workflow_migration_candidate "$TEST_DIR/original.yaml" "$TEST_DIR/candidate.yaml" "$TEST_DIR/scan.json"
    local original_hash candidate_hash
    original_hash=$(document_sha256_stdin < "$TEST_DIR/original.yaml")
    candidate_hash=$(document_sha256_stdin < "$TEST_DIR/candidate.yaml")
    printf '# A later, unreviewed candidate edit.\n' >> "$TEST_DIR/candidate.yaml"
    capture_streams workflow_migration_publish .apr/workflows/default.yaml "$TEST_DIR/original.yaml" "$TEST_DIR/candidate.yaml" "$original_hash" "$candidate_hash"
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    cmp "$TEST_DIR/original.yaml" .apr/workflows/default.yaml
    [[ $(cat "$TEST_DIR/candidate.yaml") == *'# A later, unreviewed candidate edit.' ]]
}
