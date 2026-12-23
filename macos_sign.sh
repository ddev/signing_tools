#!/usr/bin/env bash

set -o errexit

OS=$(uname -s)
if [ ${OS} = "Darwin" ]; then PATH="$(brew --prefix)/opt/gnu-getopt/bin:$PATH"; fi
if [ ${OS} = "Darwin" ] && [ ! -f "$(brew --prefix)/opt/gnu-getopt/bin/getopt" ]; then
    echo "This script requires 'brew install gnu-getopt'" && exit 1
fi

! getopt --test > /dev/null
if [[ ${PIPESTATUS[0]} -ne 4 ]]; then
    echo '`getopt --test` failed in this environment.'
    exit 1
fi

OPTS=h,v
LONGOPTS=signing-password:,cert-file:,cert-name:,target-binary:,help,verbose

! PARSED=$(getopt --options=$OPTS --longoptions=$LONGOPTS --name "$0" -- "$@"  )
if [[ ${PIPESTATUS[0]} -ne 0 ]]; then
    # e.g. return value is 1
    #  then getopt has complained about wrong arguments to stdout
    printf "\n\nFailed parsing options:\n"
    getopt --longoptions=$LONGOPTS --name "$0" -- "$@"
    exit 2
fi

eval set -- "$PARSED"

while true; do
    case "$1" in
    --signing-password)
        SIGNING_PASSWORD=$2
        shift 2
        ;;
    --cert-name)
        CERT_NAME=$2
        shift 2
        ;;
    --cert-file)
        CERT_FILE=$2
        shift 2
        ;;
    --target-binary)
        TARGET_BINARY=$2
        shift 2
        ;;
    -v|--verbose)
        VERBOSE=1
        shift 1
        ;;
    -h|--help)
        echo "Usage: $0 --signing-password=<cert_password> --cert-name='<name_of_cert>' --cert-file=<path-to-certfile> --target-binary=<TARGET_BINARY>"
        echo "Example: $0 --signing-password=\$DDEV_MACOS_SIGNING_PASSWORD --cert-file=../../../certfiles/ddev_developer_id_cert.p12 --cert-name='Developer ID Application: DRUD Technology, LLC (3BAN66AG5M)' --target-binary=ddev --verbose"
        exit 0
        ;;
    --)
        break;
    esac
done

set -o nounset -o pipefail

# The signing keychain gets a unique path and is added to the user's keychain
# search list without replacing anything there. The default keychain and the
# other entries in the search list stay as they were, so this can run on a
# machine where other work (Docker credential helpers, for example) uses the
# login keychain at the same time, and concurrent signings don't collide.
work_dir=$(mktemp -d "${TMPDIR:-/tmp}/ddev-signing.XXXXXXXX")
chmod 700 "${work_dir}"
signing_keychain="${work_dir}/signing.keychain-db"

# Print the user's keychain search list one path per line, without the quotes
# and indentation that `security list-keychains` adds.
function user_keychains {
    security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//'
}

signed=""

function cleanup {
    local rc=$?
    # Remove only our keychain from the search list, as it is now, so that
    # changes made meanwhile by anything else are kept.
    local remaining=() k
    while IFS= read -r k; do
        if [ -n "${k}" ] && [ "${k}" != "${signing_keychain}" ] && [ "${k}" != "/private${signing_keychain}" ]; then
            remaining+=("${k}")
        fi
    done < <(user_keychains)
    security list-keychains -d user -s "${remaining[@]+"${remaining[@]}"}" || true
    security delete-keychain "${signing_keychain}" 2>/dev/null || true
    rm -rf "${work_dir}"
    # After an unset variable error, macOS's bash 3.2 exits with this trap's
    # status, so without this, stopping before signing would report success.
    if [ -z "${signed}" ]; then
        if [ "${rc}" -eq 0 ]; then rc=1; fi
        exit "${rc}"
    fi
}
trap cleanup EXIT

echo "Signing ${TARGET_BINARY}"
security create-keychain -p "${SIGNING_PASSWORD}" "${signing_keychain}"
security set-keychain-settings -lut 3600 "${signing_keychain}"
security unlock-keychain -p "${SIGNING_PASSWORD}" "${signing_keychain}"
# codesign builds the certificate chain from the search list, so the keychain
# has to be in it, but it is appended rather than replacing the list.
existing_keychains=()
while IFS= read -r k; do
    if [ -n "${k}" ]; then existing_keychains+=("${k}"); fi
done < <(user_keychains)
security list-keychains -d user -s "${existing_keychains[@]+"${existing_keychains[@]}"}" "${signing_keychain}"
# Extract certificate and key from P12 to temporary PEM files (workaround for macOS Sequoia P12 import issue)
# Enable legacy algorithms first when OpenSSL supports them. Keychain exports
# commonly use RC2 encryption, while older OpenSSL versions lack this flag.
PKCS12_OPTIONS=()
# With pipefail, a pipe to grep -q can fail even when it finds a match.
if [[ "$(openssl pkcs12 -help 2>&1 || true)" == *-legacy* ]]; then
    PKCS12_OPTIONS=(-legacy)
fi
# The array is empty with macOS's LibreSSL. macOS's bash 3.2 treats a plain
# expansion of an empty array as unbound under nounset.
openssl pkcs12 "${PKCS12_OPTIONS[@]+"${PKCS12_OPTIONS[@]}"}" -in "${CERT_FILE}" -clcerts -nokeys -out "${work_dir}/cert.pem" -passin "pass:${SIGNING_PASSWORD}"
openssl pkcs12 "${PKCS12_OPTIONS[@]+"${PKCS12_OPTIONS[@]}"}" -in "${CERT_FILE}" -nocerts -nodes -out "${work_dir}/key.pem" -passin "pass:${SIGNING_PASSWORD}"
# Import certificate and key separately
security import "${work_dir}/cert.pem" -k "${signing_keychain}" -T /usr/bin/codesign >/dev/null
security import "${work_dir}/key.pem" -k "${signing_keychain}" -T /usr/bin/codesign >/dev/null
# Import the current Developer ID intermediate for proper G2 chain validation.
intermediate_cert="${work_dir}/DeveloperIDG2CA.cer"
curl --fail --silent --show-error --location --retry 3 --output "$intermediate_cert" \
    https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer
security import "$intermediate_cert" -k "${signing_keychain}" >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "${SIGNING_PASSWORD}" "${signing_keychain}" >/dev/null
# In case target is already signed, remove existing sig as it causes failure
codesign --remove-signature ${TARGET_BINARY} || true
codesign --keychain "${signing_keychain}" -s "${CERT_NAME}" --timestamp --options runtime ${TARGET_BINARY}
codesign -v ${TARGET_BINARY}
signed=1
if [ ! -z ${VERBOSE:-} ]; then
    codesign -vv -d ${TARGET_BINARY}
fi
echo "Signed ${TARGET_BINARY} with ${CERT_NAME}"
