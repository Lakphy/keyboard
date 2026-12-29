#!/bin/bash
# Only the signing step receives Apple secrets. The macOS runner is disposable.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "ci-release: $*" >&2; exit 1; }
identity=${KEYBOARD_SIGNING_IDENTITY:-${APPLE_SIGNING_IDENTITY:-}}
notary=${APPLE_ID:-}${APPLE_APP_SPECIFIC_PASSWORD:-}${APPLE_TEAM_ID:-}
if [[ -z "$identity${APPLE_CERTIFICATE:-}${APPLE_CERTIFICATE_PASSWORD:-}$notary" ]]; then
    echo "No Apple signing credentials. Preparing an ad hoc test build."
    exec Scripts/release.sh --skip-build --adhoc
fi
[[ -n $identity && -n ${APPLE_CERTIFICATE:-} ]] ||
    fail 'Set APPLE_CERTIFICATE and KEYBOARD_SIGNING_IDENTITY (or APPLE_SIGNING_IDENTITY) together'
if [[ -n $notary ]]; then
    [[ -n ${APPLE_ID:-} && -n ${APPLE_APP_SPECIFIC_PASSWORD:-} && -n ${APPLE_TEAM_ID:-} ]] ||
        fail 'Incomplete notarization credentials'
fi
[[ ${GITHUB_ACTIONS:-} == true && ${KEYBOARD_RUNNER_ENVIRONMENT:-} == github-hosted ]] ||
    fail 'Use Scripts/release.sh with an existing identity for local builds'

umask 077
tmp=$(mktemp -d "$RUNNER_TEMP/signing.XXXXXXXX")
export KEYBOARD_SIGNING_KEYCHAIN="$tmp/keyboard.keychain-db"
cleanup() {
    security delete-keychain "$KEYBOARD_SIGNING_KEYCHAIN" >/dev/null 2>&1 || true
    rm -rf "$tmp"
}
trap cleanup EXIT
password=$(openssl rand -hex 24)
security create-keychain -p "$password" "$KEYBOARD_SIGNING_KEYCHAIN"
security set-keychain-settings -lut 3600 "$KEYBOARD_SIGNING_KEYCHAIN"
security unlock-keychain -p "$password" "$KEYBOARD_SIGNING_KEYCHAIN"

printf '%s' "$APPLE_CERTIFICATE" | tr -d '[:space:]' | base64 -D > "$tmp/key.p12"
unset APPLE_CERTIFICATE
export APPLE_CERTIFICATE_PASSWORD=${APPLE_CERTIFICATE_PASSWORD:-}
import_certificate() {
    security import "$1" -k "$KEYBOARD_SIGNING_KEYCHAIN" -P "$APPLE_CERTIFICATE_PASSWORD" \
        -T /usr/bin/codesign -T /usr/bin/security
}
if ! import_certificate "$tmp/key.p12"; then
    # Some macOS versions need a legacy PKCS#12 container for OpenSSL 3 exports.
    ssl="$(brew --prefix openssl@3)/bin/openssl"
    "$ssl" pkcs12 -in "$tmp/key.p12" -passin env:APPLE_CERTIFICATE_PASSWORD \
        -passout env:APPLE_CERTIFICATE_PASSWORD -out "$tmp/key.pem"
    "$ssl" pkcs12 -export -legacy -in "$tmp/key.pem" -passin env:APPLE_CERTIFICATE_PASSWORD \
        -passout env:APPLE_CERTIFICATE_PASSWORD -out "$tmp/compat.p12"
    import_certificate "$tmp/compat.p12"
fi
rm -f "$tmp/key.p12" "$tmp/key.pem" "$tmp/compat.p12"
unset APPLE_CERTIFICATE_PASSWORD
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" \
    "$KEYBOARD_SIGNING_KEYCHAIN" >/dev/null
unset password KEYBOARD_NOTARY_PROFILE
if [[ -n $notary ]]; then
    export KEYBOARD_NOTARY_PROFILE=keyboard-ci
    xcrun notarytool store-credentials "$KEYBOARD_NOTARY_PROFILE" --keychain "$KEYBOARD_SIGNING_KEYCHAIN" \
        --apple-id "$APPLE_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD" --team-id "$APPLE_TEAM_ID"
fi
unset APPLE_ID APPLE_APP_SPECIFIC_PASSWORD APPLE_TEAM_ID notary
umask 022
Scripts/release.sh --skip-build
