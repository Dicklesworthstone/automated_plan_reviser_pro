#!/usr/bin/env bats

load '../helpers/test_helper.bash'

setup() {
    bats_require_minimum_version 1.5.0
    setup_test_environment
    cd "$TEST_PROJECT"
    mkdir "$TEST_DIR/bin"
    export PATH="$TEST_DIR/bin:$PATH" APR_NO_NPX=1
    unset ORACLE_REMOTE_HOST ORACLE_REMOTE_TOKEN
    cat > "$TEST_DIR/bin/oracle" <<'SH'
#!/usr/bin/env bash
case "$1" in
    --version) echo '0.20.1' ;;
    --help) echo "${FLAGS:---engine --browser-attachments --write-output --files-report}" ;;
    *) echo 'Unexpected Oracle launch' > "$TEST_DIR/launch"; exit 99 ;;
esac
SH
    cat > "$TEST_DIR/bin/curl" <<'SH'
#!/usr/bin/env bash
[[ "$*" != *"$ORACLE_REMOTE_TOKEN"* && "$*" == *'http://[::1]:9333/health'* ]] || exit 90
IFS= read -r header
[[ "$header" == "Authorization: Bearer $ORACLE_REMOTE_TOKEN" ]] || exit 91
[[ ! -e "$TEST_DIR/probed" ]] || exit 92
touch "$TEST_DIR/probed"
printf '%s\n%s' "${BODY:-}" "${HTTP:-200}"
exit "${CURL_EXIT:-0}"
SH
    chmod +x "$TEST_DIR/bin/"*
}

remote() {
    export ORACLE_REMOTE_HOST='[::1]:9333' ORACLE_REMOTE_TOKEN='fixture-token-only'
}

@test "doctor works outside a project and never starts an Oracle review" {
    run --separate-stderr "$APR_SCRIPT" doctor
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [[ "$stderr" == *'Local Oracle 0.20.1'* ]]
    [ ! -e .apr ] && [ ! -e "$TEST_DIR/launch" ]
    run "$APR_SCRIPT" robot doctor --compact
    jq -e '.ok and (.data.checks | any(.id=="remote" and .status=="skipped"))' <<< "$output"
}

@test "doctor identifies missing and incompatible Oracle installations" {
    FLAGS='--engine' run --separate-stderr "$APR_SCRIPT" robot doctor
    [ "$status" -eq 3 ]
    jq -e '.code=="dependency_missing" and (.data.checks | any(.id=="oracle_flags" and (.detail|contains("--write-output"))))' <<< "$output"
    mv "$TEST_DIR/bin/oracle" "$TEST_DIR/bin/unavailable"
    run --separate-stderr "$APR_SCRIPT" doctor --json
    [ "$status" -eq 3 ]
    jq -e '.code=="dependency_missing" and (.checks|any(.id=="oracle" and .status=="error"))' <<< "$output"
}

@test "doctor reports busy capacity from authenticated remote health" {
    remote
    export BODY='{"ok":true,"version":"0.20.0","uptimeSeconds":12,"activeRuns":2,"maxConcurrentRuns":2}'
    run --separate-stderr "$APR_SCRIPT" robot doctor
    [ "$status" -eq 12 ]
    jq -e '.code=="busy" and (.data.checks|any(.id=="remote_version" and .status=="warning"))' <<< "$output"
    [[ "$output$stderr" != *"$ORACLE_REMOTE_TOKEN"* ]]
    [ -e "$TEST_DIR/probed" ] && [ ! -e "$TEST_DIR/launch" ]
}

@test "doctor preserves unknown capacity on older Oracle servers" {
    remote
    export BODY='{"ok":true,"version":"0.19.1","uptimeSeconds":42}'
    run "$APR_SCRIPT" doctor --json
    [ "$status" -eq 0 ]
    jq -e '.checks|any(.id=="remote_capacity" and .status=="warning")' <<< "$output"
}

@test "doctor distinguishes rejected credentials, invalid responses and transport errors" {
    remote
    export HTTP=401 BODY="$ORACLE_REMOTE_TOKEN"
    run --separate-stderr "$APR_SCRIPT" doctor --json
    [ "$status" -eq 4 ]
    jq -e '.checks|any(.id=="remote" and (.detail|contains("401")))' <<< "$output"
    [[ "$output$stderr" != *"$ORACLE_REMOTE_TOKEN"* ]]
    rm "$TEST_DIR/probed"
    export HTTP=200 BODY='{"ok":true}'
    run --separate-stderr "$APR_SCRIPT" doctor --json
    [ "$status" -eq 4 ]
    jq -e '.checks|any(.id=="remote" and (.detail|contains("unrecognized")))' <<< "$output"
    rm "$TEST_DIR/probed"
    export CURL_EXIT=28
    run --separate-stderr "$APR_SCRIPT" robot doctor
    [ "$status" -eq 10 ]
    jq -e '.code=="network_error"' <<< "$output"
}

@test "doctor rejects invalid remote settings before sending a token" {
    remote
    export ORACLE_REMOTE_HOST='good.example:9333/path'
    run --separate-stderr "$APR_SCRIPT" doctor --json
    [ "$status" -eq 4 ]
    export ORACLE_REMOTE_HOST='[::1]:9333' ORACLE_REMOTE_TOKEN=''
    run --separate-stderr "$APR_SCRIPT" doctor --json
    [ "$status" -eq 4 ]
    jq -e '.checks|any(.id=="remote" and (.detail|contains("token")))' <<< "$output"
    [ ! -e "$TEST_DIR/probed" ]
}
