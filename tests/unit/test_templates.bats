#!/usr/bin/env bats
# Directive grammar, byte fidelity, and project-boundary safety.
load '../helpers/test_helper.bash'

setup() {
    setup_test_environment
    load_apr_functions
    cd "$TEST_PROJECT" || return
    mkdir -p .apr/workflows docs
    printf 'template_directives: true\ntemplate: |\n  Review the selected context.\n' > .apr/workflows/default.yaml
    export TEMPLATE_CONFIG=.apr/workflows/default.yaml
    unset APR_TEMPLATE_TRACE_FILE
}

teardown() { teardown_test_environment; }

@test "templates: ordinary text passes unchanged without opt-in" {
    printf 'template: |\n  Ordinary instructions.\n' > "$TEMPLATE_CONFIG"
    local prompt=$'Ordinary instructions.\n\n'
    expand_prompt_template "$prompt" "$TEMPLATE_CONFIG" > "$TEST_DIR/actual"
    printf '%s' "$prompt" > "$TEST_DIR/expected"
    cmp "$TEST_DIR/expected" "$TEST_DIR/actual"
}

@test "templates: disabled directives fail even inside fences and QC allowlists" {
    printf 'template_directives: false\n' > "$TEMPLATE_CONFIG"
    export APR_ALLOW_CURLY_PLACEHOLDERS=1 APR_QC_ALLOW_TOKENS='[[APR:FILE docs/source.txt]]'
    capture_streams expand_prompt_template $'Review.\n```text\n[[APR:FILE docs/source.txt]]\n```' "$TEMPLATE_CONFIG"
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]
    [[ "$CAPTURED_STDERR" == *'template:3'* && "$CAPTURED_STDERR" == *'template_directives: true'* ]]
    printf 'template: |\n  Ordinary instructions.\n' > "$TEMPLATE_CONFIG"
    capture_streams expand_prompt_template '[[APR:FILE docs/source.txt]]' "$TEMPLATE_CONFIG"
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]
}

@test "templates: an invalid opt-in value is a configuration failure even without directives" {
    printf 'template_directives: yes\n' > "$TEMPLATE_CONFIG"
    capture_streams expand_prompt_template 'Ordinary instructions.' "$TEMPLATE_CONFIG"
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" && "$CAPTURED_STDERR" == *'true or false'* ]]
}

@test "templates: FILE preserves Unicode and every trailing newline while SHA and SIZE observe original bytes" {
    printf 'Caf\303\251\tcontext.\n\n\n' > 'docs/source file.txt'
    local digest bytes prompt
    digest=$(sha256sum < 'docs/source file.txt'); digest=${digest%% *}
    bytes=$(wc -c < 'docs/source file.txt'); bytes=${bytes//[[:space:]]/}
    prompt=$'BEGIN\n[[APR:FILE "docs/source file.txt"]]END\n'
    prompt+="SHA=[[APR:SHA 'docs/source file.txt']] SIZE=[[APR:SIZE \"docs/source file.txt\"]]"
    expand_prompt_template "$prompt" "$TEMPLATE_CONFIG" > "$TEST_DIR/actual"
    { printf 'BEGIN\n'; cat 'docs/source file.txt'; printf 'END\nSHA=%s SIZE=%s' "$digest" "$bytes"; } > "$TEST_DIR/expected"
    cmp "$TEST_DIR/expected" "$TEST_DIR/actual"
}

@test "templates: quoted shell syntax and backslashes are literal file names without execution" {
    local path='docs/$(touch injected)-`touch injected2`-back\slash.txt'
    printf 'Literal filename content.\n' > "$path"
    expand_prompt_template "[[APR:FILE \"$path\"]]" "$TEMPLATE_CONFIG" > "$TEST_DIR/actual"
    cmp "$path" "$TEST_DIR/actual"
    [[ ! -e injected && ! -e injected2 ]]
}

@test "templates: EXCERPT counts bytes preserves newlines and allows an oversized request" {
    printf 'one\n\nlast\n' > docs/source.txt
    expand_prompt_template 'A[[APR:EXCERPT docs/source.txt 00005]]B' "$TEMPLATE_CONFIG" > "$TEST_DIR/actual"
    printf 'Aone\n\nB' > "$TEST_DIR/expected"
    cmp "$TEST_DIR/expected" "$TEST_DIR/actual"
    expand_prompt_template '[[APR:EXCERPT docs/source.txt 999]]' "$TEMPLATE_CONFIG" > "$TEST_DIR/actual"
    cmp docs/source.txt "$TEST_DIR/actual"
}

@test "templates: EXCERPT refuses a byte limit inside a UTF-8 character" {
    printf 'A\303\251Z\n' > docs/source.txt
    capture_streams expand_prompt_template '[[APR:EXCERPT docs/source.txt 2]]' "$TEMPLATE_CONFIG"
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" && "$CAPTURED_STDERR" == *'cuts a UTF-8 character'* ]]
    expand_prompt_template '[[APR:EXCERPT docs/source.txt 3]]' "$TEMPLATE_CONFIG" > "$TEST_DIR/actual"
    printf 'A\303\251' > "$TEST_DIR/expected"
    cmp "$TEST_DIR/expected" "$TEST_DIR/actual"
}

@test "templates: grammar errors fail atomically with actionable source lines" {
    printf 'Useful context.\n' > docs/source.txt
    export APR_TEMPLATE_TRACE_FILE="$TEST_DIR/trace.jsonl"
    touch "$APR_TEMPLATE_TRACE_FILE"
    local invalid
    for invalid in \
        '[[APR:RUN docs/source.txt]]' \
        '[[APR:FILE]]' \
        '[[APR:FILE "docs/source.txt]]' \
        '[[APR:FILE "docs/source.txt"suffix]]' \
        '[[APR:FILE docs/"source.txt"]]' \
        '[[APR:FILE docs/source.txt extra]]' \
        '[[APR:EXCERPT docs/source.txt]]' \
        '[[APR:EXCERPT docs/source.txt 0]]' \
        '[[APR:EXCERPT docs/source.txt -1]]' \
        '[[APR:EXCERPT docs/source.txt 1+1]]' \
        '[[APR:EXCERPT docs/source.txt 1000000000]]' \
        '[[APR:EXCERPT docs/source.txt 1 extra]]' \
        '[[APR:FILE docs/source.txt' \
        $'[[APR:FILE\ndocs/source.txt]]'; do
        capture_streams expand_prompt_template $'[[APR:FILE docs/source.txt]]\n'"$invalid" "$TEMPLATE_CONFIG"
        [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" && ! -s "$APR_TEMPLATE_TRACE_FILE" ]]
        [[ "$CAPTURED_STDERR" == *'template:2'* ]]
    done
}

@test "templates: unsafe authored paths and symlink escapes cannot read outside the project" {
    printf 'Private external data.\n' > "$TEST_DIR/outside.txt"
    ln -s "$TEST_DIR/outside.txt" docs/escape.txt
    ln -s "$TEST_DIR" docs/external
    mkdir "$TEST_PROJECT-escape"
    cp "$TEST_DIR/outside.txt" "$TEST_PROJECT-escape/outside.txt"
    ln -s "$TEST_PROJECT-escape" docs/project-prefix-trap
    local path
    for path in "$TEST_DIR/outside.txt" '../outside.txt' 'docs/../../outside.txt' \
        'docs/escape.txt' 'docs/external/outside.txt' 'docs/project-prefix-trap/outside.txt'; do
        capture_streams expand_prompt_template "[[APR:FILE \"$path\"]]" "$TEMPLATE_CONFIG"
        [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" && "$CAPTURED_STDERR" != *'Private external data'* ]]
    done
}

@test "templates: internal directory and file symlinks resolve without changing project cwd" {
    printf 'Internal project data.\n' > docs/source.txt
    ln -s source.txt docs/file-link.txt
    ln -s docs docs-link
    ln -s docs/file-link.txt chained.txt
    local path start="$PWD"
    for path in docs-link/source.txt docs/file-link.txt chained.txt; do
        expand_prompt_template "[[APR:FILE $path]]" "$TEMPLATE_CONFIG" > "$TEST_DIR/actual"
        cmp docs/source.txt "$TEST_DIR/actual"
        [[ "$PWD" == "$start" ]]
    done
}

@test "templates: cyclic symlinks missing files and directories fail without partial stdout" {
    ln -s cycle-b docs/cycle-a
    ln -s cycle-a docs/cycle-b
    local path
    for path in docs/cycle-a docs/not-present docs; do
        capture_streams expand_prompt_template "prefix [[APR:FILE $path]] suffix" "$TEMPLATE_CONFIG"
        [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" && "$CAPTURED_STDERR" == *'template:1'* ]]
    done
}

@test "templates: every handler rejects NUL binary controls and invalid UTF-8 sources" {
    printf 'bad\000text\n' > docs/nul.txt
    printf 'bad\377text\n' > docs/utf8.txt
    printf 'bad\001text\n' > docs/control.txt
    local path directive suffix
    for path in docs/nul.txt docs/utf8.txt docs/control.txt; do
        for directive in FILE SHA SIZE EXCERPT; do
            suffix=''; [[ "$directive" != EXCERPT ]] || suffix=' 2'
            capture_streams expand_prompt_template "[[APR:$directive $path$suffix]]" "$TEMPLATE_CONFIG"
            [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" && "$CAPTURED_STDERR" == *'not valid UTF-8 text'* ]]
        done
    done
}

@test "templates: empty text files have well-defined FILE SIZE SHA and EXCERPT results" {
    touch docs/empty.txt
    local digest
    digest=$(sha256sum < docs/empty.txt); digest=${digest%% *}
    capture_streams expand_prompt_template 'A[[APR:FILE docs/empty.txt]]B[[APR:SIZE docs/empty.txt]]C[[APR:SHA docs/empty.txt]]D[[APR:EXCERPT docs/empty.txt 4]]E' "$TEMPLATE_CONFIG"
    [[ "$CAPTURED_STATUS" -eq 0 && "$CAPTURED_STDOUT" == "AB0C${digest}DE" ]]
}

@test "templates: nested directives and constructed leftover markers never recurse or leak" {
    printf '```text\n[[APR:FILE not-readable]]\n```\n' > docs/nested.txt
    export APR_ALLOW_CURLY_PLACEHOLDERS=1 APR_QC_ALLOW_TOKENS='[[APR:FILE not-readable]]'
    capture_streams expand_prompt_template '[[APR:FILE docs/nested.txt]]' "$TEMPLATE_CONFIG"
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" && "$CAPTURED_STDERR" == *'Nested directives are not expanded'* ]]
    printf 'R:' > docs/fragment.txt
    capture_streams expand_prompt_template '[[AP[[APR:FILE docs/fragment.txt]]FILE missing]]' "$TEMPLATE_CONFIG"
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" && "$CAPTURED_STDERR" == *'Expanded prompt contains'* ]]
}

@test "templates: successful provenance binds source bytes hash emitted bytes and template lines" {
    printf 'one\n\nlast\n' > docs/source.txt
    export APR_TEMPLATE_TRACE_FILE="$TEST_DIR/trace.jsonl"
    touch "$APR_TEMPLATE_TRACE_FILE"
    expand_prompt_template $'Review.\n[[APR:FILE docs/source.txt]]\n[[APR:SHA docs/source.txt]] [[APR:SIZE docs/source.txt]]\n[[APR:EXCERPT docs/source.txt 5]]' "$TEMPLATE_CONFIG" > "$TEST_DIR/actual"
    local digest
    digest=$(sha256sum < docs/source.txt); digest=${digest%% *}
    jq -se --arg digest "$digest" '
        length==4 and all(.[];.source_bytes==10 and .source_sha256==$digest and .path=="docs/source.txt") and
        (map(.line)==[2,3,3,4]) and (map(.directive)==["FILE","SHA","SIZE","EXCERPT"]) and
        (map(.emitted_bytes)==[10,64,2,5])' "$APR_TEMPLATE_TRACE_FILE"
}

@test "templates: trace symlinks are refused without altering their targets" {
    printf 'Useful text.\n' > docs/source.txt
    printf 'Preserve this file.\n' > "$TEST_DIR/prior"
    ln -s "$TEST_DIR/prior" "$TEST_DIR/trace-link"
    export APR_TEMPLATE_TRACE_FILE="$TEST_DIR/trace-link"
    capture_streams expand_prompt_template '[[APR:FILE docs/source.txt]]' "$TEMPLATE_CONFIG"
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" ]]
    [[ "$(cat "$TEST_DIR/prior")" == 'Preserve this file.' ]]
}

@test "templates: large FILE content is streamed through utilities without an argument-size limit" {
    awk 'BEGIN {for (i=0;i<12000;i++) print "A useful source line with no placeholder markers."}' > docs/large.txt
    expand_prompt_template '[[APR:FILE docs/large.txt]]' "$TEMPLATE_CONFIG" > "$TEST_DIR/actual"
    cmp docs/large.txt "$TEST_DIR/actual"
}

@test "templates: symlink target control bytes are rejected without changing their spelling" {
    printf 'Different file with a safe name.\n' > docs/source.txt
    ln -s $'source.txt\n' docs/newline-target.txt
    capture_streams expand_prompt_template '[[APR:FILE docs/newline-target.txt]]' "$TEMPLATE_CONFIG"
    [[ "$CAPTURED_STATUS" -eq 4 && -z "$CAPTURED_STDOUT" && "$CAPTURED_STDERR" == *'Invalid directive symlink target'* ]]
}

@test "templates: physical project paths retain trailing newline characters during resolution" {
    mkdir "$TEST_PROJECT/odd" "$TEST_PROJECT/"$'odd\n'
    printf 'Wrong sibling data.\n' > "$TEST_PROJECT/odd/source.txt"
    printf 'Correct project data.\n' > "$TEST_PROJECT/"$'odd\n/source.txt'
    local config="$PWD/$TEMPLATE_CONFIG"
    (cd "$TEST_PROJECT/"$'odd\n' && expand_prompt_template '[[APR:FILE source.txt]]' "$config") > "$TEST_DIR/actual"
    cmp "$TEST_PROJECT/"$'odd\n/source.txt' "$TEST_DIR/actual"
}
