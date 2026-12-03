#!/bin/bash
# Imports the Developer ID Application certificate for a release (#46) into a
# new temporary keychain and prints the keychain's path. Reads the base64
# .p12 from DEVELOPER_ID_CERT_P12_BASE64 and its password from
# DEVELOPER_ID_CERT_PASSWORD; neither is echoed. The keychain gets a random
# password and is added to the search list so codesign finds it; delete it
# with `security delete-keychain PATH` when done.
#
# Usage: scripts/release/import-certificate.sh DIRECTORY
set -euo pipefail

dir="${1:?usage: import-certificate.sh DIRECTORY}"
: "${DEVELOPER_ID_CERT_P12_BASE64:?missing DEVELOPER_ID_CERT_P12_BASE64}"
: "${DEVELOPER_ID_CERT_PASSWORD:?missing DEVELOPER_ID_CERT_PASSWORD}"

keychain="$dir/release.keychain-db"
p12="$(mktemp "$dir/cert.XXXXXX")"
trap 'rm -f "$p12"' EXIT
password="$(uuidgen)"

printf '%s' "$DEVELOPER_ID_CERT_P12_BASE64" | base64 --decode > "$p12"
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 7200 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$p12" -k "$keychain" -f pkcs12 -P "$DEVELOPER_ID_CERT_PASSWORD" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
# shellcheck disable=SC2046 # the existing list is one path per line
security list-keychains -d user -s "$keychain" $(security list-keychains -d user | tr -d '"')
identities="$(security find-identity -v -p codesigning "$keychain")"
grep -q '"Developer ID Application: ' <<<"$identities" || {
    echo "::error::no valid Developer ID Application identity (is the .p12 complete, and is Apple's" \
        "Developer ID G2 intermediate certificate on the runner?)" >&2
    exit 1
}
echo "$keychain"
