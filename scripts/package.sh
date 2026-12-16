#!/usr/bin/env bash
# Build a distributable archive using the same five credentials locally and in CI.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${MACOS_CERT_P12:?Missing base64 Developer ID identity}"
: "${MACOS_CERT_PASSWORD:?Missing PKCS12 password}"
: "${NOTARY_KEY:?Missing App Store Connect private key contents}"
: "${NOTARY_KEY_ID:?Missing API key ID}"
: "${NOTARY_ISSUER_ID:?Missing issuer ID}"
identity='Developer ID Application: Zhi Sun (JMRTB5ZX53)'
fingerprint=f1c6ae77ff4443942b159365622cc170aa3bd08c8c6bbce9c9e7037201462048
if [[ "${SIGN_IDENTITY:-$identity}" != "$identity" ]]; then
    echo "Unexpected release signing identity" >&2
    exit 1
fi

work=$(mktemp -d /private/tmp/swiftcast-release.XXXXXXXX)
keychain="$work/signing.keychain-db"
search_list=()
cleanup() {
    if (( ${#search_list[@]} )); then
        security list-keychains -d user -s "${search_list[@]}" || true
    fi
    security delete-keychain "$keychain" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# codesign looks up intermediates in the login keychain even with --keychain.
# Only provision the public Apple CA automatically on ephemeral hosted runners.
if [[ "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]; then
    login="$HOME/Library/Keychains/login.keychain-db"
    if ! security find-certificate -a -Z "$login" | grep -F 'F16CD3C54C7F83CEA4BF1A3E6A0819C8AAA8E4A1528FD144715F350643D2DF3A' >/dev/null; then
        openssl x509 -in packaging/DeveloperIDG2CA.pem -outform der > "$work/g2.cer"
        security add-certificates -k "$login" "$work/g2.cer"
    fi
fi

# Keep passwords off the process command line. security -i parses its own commands.
[[ "$MACOS_CERT_PASSWORD" =~ ^[a-zA-Z0-9_+=./-]+$ ]] || {
    echo "Use a PKCS12 password containing letters, digits or _+=./-" >&2
    exit 1
}
printf '%s' "$MACOS_CERT_P12" | base64 -D > "$work/cert.p12"
printf '%s\n' "$NOTARY_KEY" > "$work/notary.p8"
unset MACOS_CERT_P12 NOTARY_KEY
password=$(uuidgen)
{
    printf 'create-keychain -p %s %s\n' "$password" "$keychain"
    printf 'set-keychain-settings -lut 21600 %s\n' "$keychain"
    printf 'unlock-keychain -p %s %s\n' "$password" "$keychain"
    printf 'import packaging/DeveloperIDG2CA.pem -k %s\n' "$keychain"
    printf 'import %s/cert.p12 -k %s -P %s -T /usr/bin/codesign\n' "$work" "$keychain" "$MACOS_CERT_PASSWORD"
    printf 'set-key-partition-list -S apple-tool:,apple: -k %s %s\n' "$password" "$keychain"
} | security -i >/dev/null 2>&1
unset MACOS_CERT_PASSWORD password
rm -f "$work/cert.p12"

# codesign --keychain only finds identities in keychains on the user search list.
while IFS= read -r entry; do
    entry="${entry#"${entry%%[![:space:]]*}"}"
    entry="${entry#\"}"
    search_list+=("${entry%\"}")
done < <(security list-keychains -d user)
security list-keychains -d user -s "$keychain" ${search_list[@]+"${search_list[@]}"}

verify_leaf() {
    if [[ "$(shasum -a 256 "$1" | cut -d' ' -f1)" != "$fingerprint" ]]; then
        echo "Unexpected Developer ID certificate fingerprint" >&2
        exit 1
    fi
}
security find-certificate -c "$identity" -p "$keychain" | openssl x509 -outform der > "$work/leaf"
verify_leaf "$work/leaf"
security find-identity -v -p codesigning "$keychain" | grep -F "\"$identity\"" || {
    echo "No valid SwiftCast Developer ID signing identity" >&2
    exit 1
}

FLAVOR=release SIGN_IDENTITY="$identity" SIGN_KEYCHAIN="$keychain" scripts/bundle.sh
app=build/SwiftCast.app
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
zip="build/SwiftCast-$version.zip"
verify_app() {
    codesign --verify --deep --strict --verbose=2 "$1"
    codesign -d --extract-certificates="$work/signer" "$1"
    verify_leaf "$work/signer0"
}
verify_app "$app"
ditto -c -k --keepParent "$app" "$work/submission.zip"
auth=(--key "$work/notary.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
result="$work/submission.json"
rc=0
xcrun notarytool submit "$work/submission.zip" --wait --output-format json "${auth[@]}" > "$result" || rc=$?
cat "$result"
status=$(plutil -extract status raw "$result" 2>/dev/null || true)
if [[ "$rc" != 0 || "$status" != Accepted ]]; then
    if id=$(plutil -extract id raw "$result" 2>/dev/null); then
        xcrun notarytool log "$id" "${auth[@]}" >&2 || true
    fi
    echo "Apple did not accept the submission" >&2
    exit 1
fi

xcrun stapler staple "$app"
ditto -c -k --keepParent "$app" "$work/final.zip"
ditto -x -k "$work/final.zip" "$work/check"
check="$work/check/SwiftCast.app"
verify_app "$check"
xcrun stapler validate "$check"
spctl --assess --type execute --verbose=4 "$check"
mv -f "$work/final.zip" "$zip"
echo "Packaged $zip"
shasum -a 256 "$zip"
