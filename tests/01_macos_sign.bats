#!/usr/bin/env bats

# Run these tests from the repo root directory, for example
# `bats tests` or `make test`

CERTFILE="${CERTFILE:?CERTFILE must point to the CI-downloaded signing certificate}"
CERTNAME="${CERTNAME:?CERTNAME must name the CI signing identity}"
TARGET_BINARY=/tmp/macos_sign_bats_dummy

# SIGNING_TOOLS_SIGNING_PASSWORD must be set by test runner

setup() {
    load setup.sh
    rm -f ${TARGET_BINARY}
    go build -o ${TARGET_BINARY} tests/testdata/helloworld.go
}

@test "Sign a dummy binary" {
    default_before=$(security default-keychain -d user)
    list_before=$(security list-keychains -d user)

    run ./macos_sign.sh --signing-password="${SIGNING_TOOLS_SIGNING_PASSWORD}" --cert-file=${CERTFILE} --cert-name="${CERTNAME}" --target-binary="${TARGET_BINARY}"
    assert_success

    run codesign -vv ${TARGET_BINARY}
    assert_success

    run codesign -vv -d "${TARGET_BINARY}"
    assert_success
    assert_output --partial "${CERTNAME}"

    # Signing must leave the user's keychain setup as it found it.
    assert_equal "$(security default-keychain -d user)" "${default_before}"
    assert_equal "$(security list-keychains -d user)" "${list_before}"
}
