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

# Print a PATH that finds macOS's own bash 3.2 and LibreSSL before Homebrew's.
apple_tools_path() {
    mkdir -p "${BATS_TEST_TMPDIR}/apple-tools"
    ln -sf /bin/bash /usr/bin/openssl "${BATS_TEST_TMPDIR}/apple-tools/"
    echo "${BATS_TEST_TMPDIR}/apple-tools:${PATH}"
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

@test "Sign a dummy binary with the bash and openssl that macOS ships" {
    run env PATH="$(apple_tools_path)" ./macos_sign.sh --signing-password="${SIGNING_TOOLS_SIGNING_PASSWORD}" --cert-file="${CERTFILE}" --cert-name="${CERTNAME}" --target-binary="${TARGET_BINARY}"
    assert_success

    run codesign -vv -d "${TARGET_BINARY}"
    assert_success
    assert_output --partial "${CERTNAME}"
}

@test "Report failure when an unset variable stops the script before signing" {
    list_before=$(security list-keychains -d user)

    # Without --cert-file, CERT_FILE is unset when the script first uses it.
    run env PATH="$(apple_tools_path)" ./macos_sign.sh --signing-password=unused --cert-name="${CERTNAME}" --target-binary="${TARGET_BINARY}"
    assert_failure
    assert_output --partial "CERT_FILE: unbound variable"

    assert_equal "$(security list-keychains -d user)" "${list_before}"
}
