#!/usr/bin/env bats
# Public local validation/policy journeys; fixture processes are not providers.
load '../helpers/test_helper.bash'

setup() {
    setup_test_environment
    load_apr_functions
    cd "$TEST_PROJECT" || return
    export APR_NO_NPX=1
}
teardown() { teardown_test_environment; }

lint_fixture() {
    mkdir -p .apr/workflows "$TEST_DIR/bin"
    printf 'Useful complete source context.\n%.0s' {1..8} > README.md
    cp README.md SPEC.md
    cp README.md IMPL.md
    cat > .apr/workflows/default.yaml <<'EOF'
documents:
  readme: README.md
  spec: SPEC.md
  implementation: IMPL.md
oracle:
  model: "5.2 Thinking"
  thinking_time: heavy
rounds:
  output_dir: .apr/rounds/default
template: |
  Review the attached complete source documents carefully.
EOF
    printf 'default_workflow: default\n' > .apr/config.yaml
    cat > "$TEST_DIR/bin/oracle" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
 --version) printf 'oracle 1.0.0\n';exit 0;;
 --help) printf '%s\n' '--notify --browser-attachments --write-output';exit 0;;
 status) exit 0;;
esac
for argument in "$@";do [[ "$argument" != --render ]] || exit 0;done
printf 'producer\n' >> "$APR_LINT_PRODUCERS"
while [[ "$#" -gt 0 ]];do
 if [[ "$1" == --write-output ]];then output="$2";shift;fi
 shift
done
printf 'A useful complete local review answer.\n%.0s' {1..180} > "$output"
EOF
    chmod +x "$TEST_DIR/bin/oracle"
    export PATH="$TEST_DIR/bin:$PATH" APR_LINT_PRODUCERS="$TEST_DIR/producers"
}

@test "lint credentials: selected files warn by location and strict runs refuse before Oracle" {
    lint_fixture
    local token; printf -v token 'ghp_%036d' 17
    printf '\nexample ghp_short then %s\n' "$token" >> IMPL.md
    printf 'A risk-management-process-for-continuous-delivery example.\n' >> README.md
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e 'all(.warnings[]; .details.kind!="possible_credential")' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" lint 1 --include-impl --json
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT$CAPTURED_STDERR" != *"$token"* ]]
    jq -e 'any(.warnings[]; .source.file=="IMPL.md" and .source.line==10 and .details.hits==[{line:10,family:"github_token"}])' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot run 1 --include-impl --fail-on-warn --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_LINT_PRODUCERS" && "$CAPTURED_STDOUT$CAPTURED_STDERR" != *"$token"* ]]
    export APR_SECRET_SCAN_ALLOW_SHA256
    APR_SECRET_SCAN_ALLOW_SHA256=$(document_sha256_stdin < IMPL.md)
    capture_streams bash "$APR_SCRIPT" lint 1 --include-impl --fail-on-warn --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    printf 'Changed after fixture approval.\n' >> IMPL.md
    capture_streams bash "$APR_SCRIPT" lint 1 --include-impl --fail-on-warn --json
    [[ "$CAPTURED_STATUS" -eq 4 ]]
}

@test "lint credentials: assembled instructions are scanned and overlapping QC errors omit credential text" {
    lint_fixture
    local token; printf -v token 'sk-%040d' 18
    printf '  Example Authorization: Bearer %s\n' "$token" >> .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT$CAPTURED_STDERR" != *"$token"* ]]
    jq -e 'any(.warnings[]; .source.label=="prompt" and .details.kind=="possible_credential")' <<< "$CAPTURED_STDOUT"
    printf '  TODO: replace sk-example and %s\n' "$token" >> .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 4 && "$CAPTURED_STDOUT$CAPTURED_STDERR" != *"$token"* ]]
    jq -e 'any(.errors[]; any(.details.hits[]?; .text=="[credential-bearing line omitted]"))' <<< "$CAPTURED_STDOUT"
}

@test "lint credentials: strict capture checks the snapshot when the lint read saw other bytes" {
    lint_fixture
    local token; printf -v token 'xoxb-%036d' 19
    printf 'Illustrative private token %s\n' "$token" >> SPEC.md
    export APR_TEST_SPEC_SIZE
    APR_TEST_SPEC_SIZE=$(wc -c < SPEC.md); APR_TEST_SPEC_SIZE=${APR_TEST_SPEC_SIZE//[[:space:]]/}
    cat > "$TEST_DIR/bin/head" <<'EOF'
#!/usr/bin/env bash
if [[ "$#" == 2 && "$1" == -c && "$2" == "$APR_TEST_SPEC_SIZE" ]]; then
    tr '[:alnum:]' 'X'
else
    exec /usr/bin/head "$@"
fi
EOF
    chmod +x "$TEST_DIR/bin/head"
    capture_streams bash "$APR_SCRIPT" robot run 1 --fail-on-warn --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_LINT_PRODUCERS" && "$CAPTURED_STDOUT$CAPTURED_STDERR" != *"$token"* ]]
    assert_json_value "$CAPTURED_STDOUT" .code attachment_mismatch
}

@test "lint credentials: fine-grained GitHub tokens are blocked before an actual provider launch" {
    lint_fixture
    local token; printf -v token 'github_pat_%082d' 19
    printf 'Training fixture github_pat_short, then %s.\n' "$token" >> SPEC.md
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT$CAPTURED_STDERR" != *"$token"* ]]
    jq -e 'any(.warnings[];.source.file=="SPEC.md" and .details.hits==[{line:9,family:"github_token"}])' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot run 1 --fail-on-warn --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_LINT_PRODUCERS" && "$CAPTURED_STDOUT$CAPTURED_STDERR" != *"$token"* ]]
    assert_json_value "$CAPTURED_STDOUT" .code validation_failed
}

@test "lint credentials: diagnostics hide private key body lines and identify ordinary later errors" {
    lint_fixture
    cat >> .apr/workflows/default.yaml <<'EOF'
  -----BEGIN OPENSSH PRIVATE KEY-----
  SensitiveBody {{CHANGE}}
  -----END OPENSSH PRIVATE KEY-----
  Public {{SPEC}}
EOF
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 4 && "$CAPTURED_STDOUT$CAPTURED_STDERR" != *SensitiveBody* ]]
    jq -e 'any(.errors[].details.hits[]?; .text=="[credential-bearing line omitted]") and
        any(.errors[].details.hits[]?; .text|contains("Public {{SPEC}}"))' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-preflight
    [[ "$CAPTURED_STATUS" -ne 0 && ! -f "$APR_LINT_PRODUCERS" &&
        "$CAPTURED_STDOUT$CAPTURED_STDERR" != *SensitiveBody* && "$CAPTURED_STDERR" == *'Public {{SPEC}}'* ]]
}

@test "lint credentials: redaction rejects private workflow paths before metadata or bypass diagnostics can echo them" {
    lint_fixture
    export APR_REDACT=1
    local token; printf -v token 'github_pat_%082d' 21
    sed -i "s|SPEC.md|missing-$token.md|" .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" robot lint 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 && "$CAPTURED_STDOUT$CAPTURED_STDERR" != *"$token"* ]]
    jq -e '.code=="config_error" and .data.resolved=={}' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot run 1 --no-lint --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_LINT_PRODUCERS" && "$CAPTURED_STDOUT$CAPTURED_STDERR" != *"$token"* ]]
    jq -e '.code=="config_error" and .data.kind=="workflow_config"' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" run 1 --show-manifest
    [[ "$CAPTURED_STATUS" -eq 4 && "$CAPTURED_STDOUT$CAPTURED_STDERR" != *"$token"* ]]
    if [[ -d .apr/rounds ]]; then
        run grep -RF -- "$token" .apr/rounds
        [[ "$status" -eq 1 ]]
    fi
}

@test "lint policies: fenced examples pass and outside placeholders retain precise failures" {
    local prompt=$'A useful review.\n```bash\n${EXAMPLE} {{README}} TODO: example\n```\nDone.'
    capture_streams prompt_quality_check "$prompt" '' example
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams prompt_quality_check "$prompt"$'\n{{SPEC}}' '' example
    [[ "$CAPTURED_STATUS" -eq 1 && "$PROMPT_QC_DETAILS" == *'example:6:'* ]]
    export APR_FAIL_ON_WARN=1
    capture_streams prompt_quality_check "$prompt" '' example
    [[ "$CAPTURED_STATUS" -eq 1 ]]
}

@test "lint policies: additional unfilled markers fail while shell examples can be configured" {
    local token
    for token in '${UNFILLED}' '$UNFILLED' '<REPLACE_ME>' '<INSERT>' 'TODO: fill this' 'TODO:fill' 'TBD'; do
        capture_streams prompt_quality_check "Review carefully. $token" '' prompt
        [[ "$CAPTURED_STATUS" -eq 1 && "$PROMPT_QC_DETAILS" == *'prompt:1:'* ]]
    done
    export APR_QC_SHELL_PLACEHOLDERS=0
    capture_streams prompt_quality_check 'Discuss $VALUE and ${VALUE} as literal shell syntax.' '' prompt
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams prompt_quality_check '<REPLACE_ME>' '' prompt
    [[ "$CAPTURED_STATUS" -eq 1 ]]
}

@test "lint policies: exact allowlisted tokens cannot hide a different placeholder on the same line" {
    export APR_QC_ALLOW_TOKENS='{{README}}'
    capture_streams prompt_quality_check 'Discuss {{README}} literally.' '' prompt
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams prompt_quality_check '{{README}} {{SPEC}}' '' prompt
    [[ "$CAPTURED_STATUS" -eq 1 ]]
    export APR_QC_ALLOW_TOKENS='$FOO'
    capture_streams prompt_quality_check '$FOO' '' prompt
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams prompt_quality_check '$FOOBAR' '' prompt
    [[ "$CAPTURED_STATUS" -eq 1 ]]
    capture_streams prompt_quality_check $'~~~~bash\n{{SPEC}}\n```\n{{SPEC}}\n~~~~\nUseful review.' '' prompt
    [[ "$CAPTURED_STATUS" -eq 0 ]]
}

@test "lint policies: authored metadata-shaped lines never hide placeholders" {
    capture_streams prompt_quality_check 'readme: path="{{README}}"; basename="README.md"' '' template
    [[ "$CAPTURED_STATUS" -eq 1 ]]
    lint_fixture
    local name='TBD ${NAME} <INSERT> {{README}}.md'
    cp README.md "$name"
    cat > .apr/workflows/default.yaml <<'EOF'
readme: 'TBD ${NAME} <INSERT> {{README}}.md'
spec: SPEC.md
model: "5.2 Thinking"
thinking_time: heavy
output_dir: .apr/rounds/default
template: |
  Carefully review the attached useful source files.
EOF
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.valid and any(.resolved.manifest.files[];.path=="TBD ${NAME} <INSERT> {{README}}.md" and .included and .bytes>64)' <<< "$CAPTURED_STDOUT"
}

@test "lint policies: explicit bypass is noisy recorded and still guards round arithmetic" {
    lint_fixture
    cp .apr/workflows/default.yaml "$TEST_DIR/valid-config"
    cat > .apr/workflows/default.yaml <<'EOF'
readme: README.md
spec: SPEC.md
model: "5.2 Thinking"
thinking_time: heavy
output_dir: .apr/rounds/default
template: |
  <INSERT>
EOF
    capture_streams bash "$APR_SCRIPT" run 1 --no-lint --wait --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_LINT_PRODUCERS") -eq 1 && "$CAPTURED_STDERR" == *'lint explicitly bypassed'* ]]
    jq -e '.validation.bypassed and .state=="finished" and .execution.attempts_count==1' .apr/rounds/default/round_1.meta.json
    capture_streams bash "$APR_SCRIPT" robot run 999999999999999999999 --no-lint --compact
    [[ "$CAPTURED_STATUS" -eq 2 && $(wc -l < "$APR_LINT_PRODUCERS") -eq 1 ]]
}

@test "lint policies: configured small-doc exception stays quiet in real human preflight" {
    lint_fixture
    printf 'Useful.\n' > README.md
    printf '\nreadme_warn_bytes: 0\n' >> .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" run 1 --wait --no-retry
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDERR" != *'suspiciously small'* && $(wc -l < "$APR_LINT_PRODUCERS") -eq 1 ]]
}

@test "lint policies: strict refused runs retain policy audit and queue ignores direct bypass" {
    lint_fixture
    cp .apr/workflows/default.yaml "$TEST_DIR/valid-config"
    cat > .apr/workflows/default.yaml <<'EOF'
readme: README.md
spec: SPEC.md
model: gpt-5.2-instant
thinking_time: light
output_dir: .apr/rounds/default
template: |
  Carefully review the attached useful source files.
EOF
    export APR_FAIL_ON_WARN=1
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_LINT_PRODUCERS" ]]
    jq -e '.validation.strict and (.validation.policy_warnings|length)==2 and (.validation.policy_overrides|length)==0 and .execution.attempts_count==0 and .state=="failed"' .apr/rounds/default/round_1.meta.json
    export APR_NO_LINT=1
    bash "$APR_SCRIPT" queue add 2 --json > "$TEST_DIR/queued.json"
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_LINT_PRODUCERS" ]]
    jq -e '.validation.bypassed==false and .validation.strict and .execution.attempts_count==0' .apr/rounds/default/round_2.meta.json
}

@test "lint policies: strict-only minima and unselected policy values are validated" {
    lint_fixture
    printf '\nreadme_warn_bytes: 0\nreadme_strict_bytes: 999\n' >> .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    capture_streams bash "$APR_SCRIPT" lint 1 --json --fail-on-warn
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e 'any(.errors[];.details.role=="readme" and .details.threshold==999 and .details.bytes>64)' <<< "$CAPTURED_STDOUT"
    printf '\nimplementation_warn_bytes: nope\n' >> .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    jq -e 'any(.errors[];.source.label=="implementation_warn_bytes" and .code=="config_error")' <<< "$CAPTURED_STDOUT"
    [[ ! -f "$APR_LINT_PRODUCERS" ]]
}

@test "lint policies: post-validation configuration drift never silently changes the paid model" {
    lint_fixture
    cp .apr/workflows/default.yaml "$TEST_DIR/accepted-config"
    check_oracle() {
        cat > .apr/workflows/default.yaml <<'EOF'
readme: README.md
spec: SPEC.md
model: gpt-5.2-instant
thinking_time: light
output_dir: .apr/rounds/default
template: |
  Review the attached complete source documents carefully.
EOF
        ORACLE_CMD=(oracle)
        [[ "${ORACLE_CMD[0]}" == oracle ]]
    }
    WAIT_MODE=true;SKIP_PREFLIGHT=true;ENABLE_RETRY=false
    [[ "$WAIT_MODE" == true && "$SKIP_PREFLIGHT" == true && "$ENABLE_RETRY" == false ]]
    capture_streams run_round 1
    [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_LINT_PRODUCERS" ]]
    [[ $(get_config_value model .apr/workflows/default.yaml) == gpt-5.2-instant ]]
    jq -e '.state=="failed" and .outcome.code=="attachment_mismatch" and .execution.attempts_count==0' .apr/rounds/default/round_1.meta.json
}

@test "lint policies: per-role thresholds warn by default and strict mode stops real execution" {
    lint_fixture
    printf 'Useful.\n' > README.md
    printf '\nreadme_warn_bytes: 16\nspec_warn_bytes: 0\n' >> .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" lint --round 1 --json
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.valid and any(.warnings[];.details.role=="readme" and .details.bytes==8 and .details.threshold==16)' <<< "$CAPTURED_STDOUT"
    export APR_FAIL_ON_WARN=1
    for command in 'run' 'robot run'; do
        # Intentional command splitting is confined to this fixed two-item list.
        read -r -a args <<< "$command"
        capture_streams bash "$APR_SCRIPT" "${args[@]}" 1
        [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_LINT_PRODUCERS" ]]
        [[ "$CAPTURED_STDERR" == *APR_ERROR_CODE=validation_failed* ]]
    done
    bash "$APR_SCRIPT" queue add 1 --json > "$TEST_DIR/enqueue.json"
    capture_streams bash "$APR_SCRIPT" robot queue run --once --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_LINT_PRODUCERS" ]]
}

@test "lint policies: default strong settings are quiet weak settings and overrides are actionable" {
    lint_fixture
    capture_streams bash "$APR_SCRIPT" robot lint 1 --compact
    jq -e '.ok and (.data.warnings|length)==0' <<< "$CAPTURED_STDOUT"
    cp .apr/workflows/default.yaml "$TEST_DIR/strong.yaml"
    cat > .apr/workflows/default.yaml <<'EOF'
readme: README.md
spec: SPEC.md
model: gpt-5.2-instant
thinking_time: light
output_dir: .apr/rounds/default
template: |
  Carefully review the useful attached source documents.
EOF
    capture_streams bash "$APR_SCRIPT" robot lint 1 --compact
    jq -e '.ok and any(.data.warnings[];.details.policy=="model" and .source.line==3 and (.hint|contains("5.2 Thinking"))) and any(.data.warnings[];.details.policy=="thinking_time" and .source.line==4)' <<< "$CAPTURED_STDOUT"
    export APR_ALLOW_NONPRO_MODELS=1 APR_ALLOW_LIGHT_THINKING=1 APR_FAIL_ON_WARN=1
    capture_streams bash "$APR_SCRIPT" robot run 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_LINT_PRODUCERS") -eq 1 ]]
    jq -e '.validation.policy_overrides==["nonpro_models","light_thinking"] and (.validation.policy_warnings|length)==2 and .state=="finished"' .apr/rounds/default/round_1.meta.json
}

@test "lint policies: malformed sizes and oversized round are typed before arithmetic or a producer" {
    lint_fixture
    printf '\nreadme_warn_bytes: 999999999999999999999999\n' >> .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" lint 1 --json
    [[ "$CAPTURED_STATUS" -eq 4 && ! -f "$APR_LINT_PRODUCERS" ]]
    jq -e '.code=="config_error" and any(.errors[];.source.label=="readme_warn_bytes")' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" run 99999999999999999999 --dry-run
    [[ "$CAPTURED_STATUS" -eq 2 && ! -f "$APR_LINT_PRODUCERS" ]]
}

@test "lint policies: lint and legacy validate agree offline on typed findings" {
    lint_fixture
    export APR_NO_NPX=1
    cat >> .apr/workflows/default.yaml <<'EOF'
template_with_impl: |
  <REPLACE_ME>
EOF
    capture_streams bash "$APR_SCRIPT" robot lint 1 --compact
    local lint="$CAPTURED_STDOUT"
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    capture_streams bash "$APR_SCRIPT" robot validate 1 --compact
    [[ "$CAPTURED_STATUS" -eq 4 ]]
    [[ $(jq -c .data.findings.errors <<< "$CAPTURED_STDOUT") == "$(jq -c .data.errors <<< "$lint")" ]]
    [[ $(jq -r .code <<< "$CAPTURED_STDOUT") == "$(jq -r .code <<< "$lint")" && ! -f "$APR_LINT_PRODUCERS" ]]
}

@test "lint policies: dry render and queue gates reject the same broken template without paid work" {
    lint_fixture
    printf '\ntemplate_with_impl: |\n  <INSERT>\n' >> .apr/workflows/default.yaml
    for flag in --dry-run --render; do
        capture_streams bash "$APR_SCRIPT" run 1 "$flag"
        [[ "$CAPTURED_STATUS" -eq 4 && "$CAPTURED_STDERR" == *'<INSERT>'* && ! -f "$APR_LINT_PRODUCERS" ]]
        [[ "$CAPTURED_STDERR" == *'.apr/workflows/default.yaml:'* ]]
    done
}

# Oracle never fills prompt text: it pastes each --file after the prompt, in
# argument order (README, implementation, spec), under "### File: <path>".
default_template_fixture() {
    lint_fixture
    mkdir -p docs
    cp README.md docs/BRIEF.md
    cp README.md plan-v1.md
    cat > .apr/workflows/default.yaml <<'YAML'
documents:
  readme: docs/BRIEF.md
  spec: plan-v1.md
  implementation: IMPL.md
oracle:
  model: "5.2 Thinking"
  thinking_time: heavy
rounds:
  output_dir: .apr/rounds/default
YAML
}

@test "default prompt: names the attached files in Oracle's order and has no unfilled slots" {
    default_template_fixture
    local include manifest prompt readme_at impl_at spec_at
    for include in false true; do
        manifest=$(build_document_manifest docs/BRIEF.md plan-v1.md IMPL.md "$include" optional)
        prompt=$(build_revision_prompt "$include" .apr/workflows/default.yaml "$manifest")
        [[ "$prompt" != *'will be included by oracle'* && "$prompt" != *'shown below'* ]]
        [[ "$prompt" == *'attached after this prompt'* && "$prompt" == *'"### File"'* ]]
        [[ "$prompt" == *'1. The README ("BRIEF.md"). Read it first.'* ]]
        [[ "$prompt" == *'versus the original plan ("plan-v1.md").'* ]]
        prompt_quality_check "$prompt" .apr/workflows/default.yaml prompt
        readme_at=${prompt%%The README (*}; spec_at=${prompt%%The plan (specification) to review (*}
        [[ ${#readme_at} -lt ${#spec_at} ]]
        if [[ "$include" == true ]]; then
            [[ "$prompt" == *'2. A document detailing the implementation ("IMPL.md").'* ]]
            [[ "$prompt" == *'3. The plan (specification) to review ("plan-v1.md").'* ]]
            impl_at=${prompt%%A document detailing the implementation (*}
            [[ ${#readme_at} -lt ${#impl_at} && ${#impl_at} -lt ${#spec_at} ]]
        else
            [[ "$prompt" != *'detailing the implementation'* ]]
            [[ "$prompt" == *'2. The plan (specification) to review ("plan-v1.md").'* ]]
        fi
    done
    # Without a manifest (per-variant lint), roles are named generically.
    prompt=$(build_revision_template true .apr/workflows/default.yaml)
    [[ "$prompt" == *'1. The README. Read it first.'* && "$prompt" == *'versus the original plan.'* ]]
    capture_streams bash "$APR_SCRIPT" robot lint 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.valid and (.data.warnings|length)==0' <<< "$CAPTURED_STDOUT"
}

@test "default prompt: file names cannot inject placeholders into the named list" {
    default_template_fixture
    cp README.md 'plan-{{SPEC}}-$HOME-TODO:.md'
    local manifest prompt
    manifest=$(build_document_manifest docs/BRIEF.md 'plan-{{SPEC}}-$HOME-TODO:.md' IMPL.md false optional)
    prompt=$(build_revision_prompt false .apr/workflows/default.yaml "$manifest")
    [[ "$prompt" != *'{{SPEC}}'* && "$prompt" != *'$HOME'* && "$prompt" != *'TODO:'* ]]
    prompt_quality_check "$prompt" .apr/workflows/default.yaml prompt
}

@test "lint policies: templates with the old empty oracle slots warn once and fail strict mode" {
    lint_fixture
    cat > .apr/workflows/default.yaml <<'YAML'
documents:
  readme: README.md
  spec: SPEC.md
oracle:
  model: "5.2 Thinking"
  thinking_time: heavy
rounds:
  output_dir: .apr/rounds/default
template: |
  First, read this README:

  ```
  <contents of README will be included by oracle>
  ```

  Now review the plan shown below:

  ```
  <contents of spec will be included by oracle>
  ```
YAML
    capture_streams bash "$APR_SCRIPT" robot lint 1 --compact
    [[ "$CAPTURED_STATUS" -eq 0 ]]
    jq -e '.data.valid and (.data.warnings|length)==1 and (.data.warnings[0].message|contains("will be included by oracle"))
        and (.data.warnings[0].hint|contains("### File")) and .data.warnings[0].source.label=="template"' <<< "$CAPTURED_STDOUT"
    export APR_FAIL_ON_WARN=1
    capture_streams bash "$APR_SCRIPT" robot lint 1 --compact
    [[ "$CAPTURED_STATUS" -ne 0 ]]
    jq -e '(.data.valid|not) and any(.data.errors[]; .message|contains("will be included by oracle"))' <<< "$CAPTURED_STDOUT"
}

@test "lint policies: the bundled example workflow has no empty oracle slots" {
    [[ "$(cat "$PROJECT_ROOT/workflows/fcp-example.yaml")" != *'will be included by oracle'* ]]
    local variant template
    for variant in false true; do
        template=$(build_revision_template "$variant" "$PROJECT_ROOT/workflows/fcp-example.yaml")
        [[ -n "$template" ]]
        prompt_quality_check "$template" "$PROJECT_ROOT/workflows/fcp-example.yaml" template
    done
    [[ "$(build_revision_template true "$PROJECT_ROOT/workflows/fcp-example.yaml")" == *'fcp_model_connectors_rust.md'* ]]
}

@test "workflow schema: unknown and misplaced keys point to the declaration and fail strict mode" {
    lint_fixture
    cat >> .apr/workflows/default.yaml <<'YAML'
  The following example is prose:
    example_key: test
    template_with_impl: |
      This is an example, not the selected template.
lint:
  implementation_warn_bytes: 64
  impl_every_n: 4
  misspelled_threshold: private-value
YAML
    capture_streams bash "$APR_SCRIPT" robot lint --compact
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" != *"private-value"* ]]
    jq -e '.data.warnings | length==2 and any(.[]; .source.label=="impl_every_n" and .source.line==18)
        and any(.[]; .source.label=="misspelled_threshold" and .source.line==19)' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot run 1 --fail-on-warn --compact
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_LINT_PRODUCERS" ]]
    jq -e '.code=="config_error"' <<< "$CAPTURED_STDOUT"
    [[ "$(load_prompt_template true .apr/workflows/default.yaml)" == "$(load_prompt_template false .apr/workflows/default.yaml)" ]]
}

@test "workflow schema: duplicate effective settings and ignored inline templates block execution" {
    lint_fixture
    cat >> .apr/workflows/default.yaml <<'YAML'
model: second-model
template_with_impl: This is an accidentally ignored instruction.
YAML
    capture_streams bash "$APR_SCRIPT" run 1 --wait
    [[ "$CAPTURED_STATUS" -eq 4 && ! -e "$APR_LINT_PRODUCERS" ]]
    capture_streams bash "$APR_SCRIPT" lint --json
    jq -e '.code=="config_error"
        and any(.errors[]; .source.label=="model" and .source.line==12 and (.message|contains("line 6")))
        and any(.errors[]; .source.label=="template_with_impl" and .source.line==13)' <<< "$CAPTURED_STDOUT"
}

@test "workflow schema: private mappings cannot override active fields or enter replay capture" {
    lint_fixture
    cat > "$TEST_DIR/extra.yaml" <<'YAML'
credentials:
  model: PRIVATE_MARKER
  template: |
    PRIVATE_MARKER {{SECRET}}
  nested:
    rounds:
      output_dir: PRIVATE_MARKER
YAML
    cat .apr/workflows/default.yaml >> "$TEST_DIR/extra.yaml"
    cp "$TEST_DIR/extra.yaml" .apr/workflows/default.yaml
    capture_streams bash "$APR_SCRIPT" robot workflow explain --compact
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" != *PRIVATE_MARKER* && "$CAPTURED_STDERR" != *PRIVATE_MARKER* ]]
    jq -e '.ok and (.data.warnings | length==1 and .[0].source.label=="credentials")
        and (.data.resolved | .model=="5.2 Thinking" and .template_source=="template" and .output_dir==".apr/rounds/default")' <<< "$CAPTURED_STDOUT"
    apr_capture_config .apr/workflows/default.yaml "$TEST_DIR/captured.yaml"
    [[ $(cat "$TEST_DIR/captured.yaml") != *PRIVATE_MARKER* ]]
    [[ "$(get_yaml_block template "$TEST_DIR/captured.yaml")" == 'Review the attached complete source documents carefully.' ]]
}

@test "workflow explain: cadence and nondefault output agree with the completed run" {
    lint_fixture
    mkdir -p 'my reviews'
    printf 'Previous review\n' > 'my reviews/round_3.md'
    cat > .apr/workflows/default.yaml <<'YAML'
readme: README.md
spec: SPEC.md
implementation: IMPL.md
model: "5.2 Thinking"
thinking_time: heavy
rounds:
  output_dir: my reviews
  impl_every_n: 4
template_with_impl: |
  Review the plan alongside its implementation.
YAML
    capture_streams bash "$APR_SCRIPT" workflow explain --workflow default --round 0004 --fail-on-warn --json
    [[ "$CAPTURED_STATUS" -eq 0 && ! -f "$APR_LINT_PRODUCERS" && ! -d .apr/rounds ]]
    local preview="$CAPTURED_STDOUT"
    jq -e '.resolved | .round==4 and .engine=="browser" and .template_source=="template_with_impl"
        and .include_impl_effective and .impl_reason=="impl_every_n" and .slug=="apr-default-round-4-with-impl"
        and .model=="5.2 Thinking" and .thinking_time=="heavy" and .output_path=="my reviews/round_4.md"' <<< "$preview"
    capture_streams bash "$APR_SCRIPT" workflow explain --round 4
    [[ "$CAPTURED_STATUS" -eq 0 && -z "$CAPTURED_STDOUT" && "$CAPTURED_STDERR" == *'my reviews/round_4.md'* ]]
    [[ "$CAPTURED_STDERR" == *'template_with_impl'* && "$CAPTURED_STDERR" == *'implementation: "IMPL.md" (included)'* ]]
    capture_streams bash "$APR_SCRIPT" robot run 4 --compact
    [[ "$CAPTURED_STATUS" -eq 0 && $(wc -l < "$APR_LINT_PRODUCERS") -eq 1 ]]
    jq -e --argjson preview "$preview" '.slug==$preview.resolved.slug and .outcome.output_path==$preview.resolved.output_path
        and .invocation.model==$preview.resolved.model and .invocation.engine==$preview.resolved.engine' .apr/rounds/default/round_4.meta.json
}

@test "workflow explain: fallback template and skipped documents match the effective selection" {
    lint_fixture
    mv IMPL.md not-in-workflow.md
    capture_streams bash "$APR_SCRIPT" robot workflow explain --include-impl --compact
    [[ "$CAPTURED_STATUS" -eq 0 && ! -f "$APR_LINT_PRODUCERS" ]]
    jq -e '.ok and (.data.resolved | .include_impl_requested and (.include_impl_effective|not)
        and .slug=="apr-default-round-1" and .template_source=="template"
        and any(.manifest.files[]; .role=="implementation" and .skip_reason=="missing_optional"))' <<< "$CAPTURED_STDOUT"
    default_template_fixture
    capture_streams bash "$APR_SCRIPT" workflow explain --json
    jq -e '.valid and .resolved.template_source=="builtin"' <<< "$CAPTURED_STDOUT"
    capture_streams bash "$APR_SCRIPT" robot workflow garbage --compact
    [[ "$CAPTURED_STATUS" -eq 2 ]]
    jq -e '(.ok|not) and .code=="usage_error"' <<< "$CAPTURED_STDOUT"
}
