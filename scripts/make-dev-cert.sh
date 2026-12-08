#!/usr/bin/env bash
# Creates this Mac's development signing certificate, once, in the login keychain.
#
# macOS remembers a permission grant (Full Disk Access, Accessibility) by the app's designated
# requirement. An ad-hoc signature changes with every build, so the grant would be lost on
# each rebuild; a fixed certificate keeps it. `scripts/bundle.sh` signs the dev build
# (`SwiftCast Dev`, io.zunish.swiftcast.dev) with this certificate whenever it's present.
#
# The certificate is per machine and never leaves it: it is not the release certificate
# (`make-signing-cert.sh`), and nothing it signs can pass for a release build.
set -euo pipefail

OPENSSL=/usr/bin/openssl # LibreSSL: writes a .p12 that `security import` reads
NAME="SwiftCast Development"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "\"$NAME\" is already in the login keychain."
    security find-identity -p codesigning "$KEYCHAIN" | grep "\"$NAME\"" || true
    exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
prompt = no
x509_extensions = ext
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
CNF

# 20 years: a new certificate means granting the dev build its permissions again.
"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -sha256 -days 7300 \
    -config "$TMP/cert.cnf" -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
PASSWORD="$("$OPENSSL" rand -base64 24)"
"$OPENSSL" pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
    -passout "pass:$PASSWORD" -out "$TMP/cert.p12"
# -T lets codesign use the key without asking each time.
security import "$TMP/cert.p12" -k "$KEYCHAIN" -P "$PASSWORD" -T /usr/bin/codesign >/dev/null

echo "Added \"$NAME\" to the login keychain:"
security find-identity -p codesigning "$KEYCHAIN" | grep "\"$NAME\"" || true
cat <<MSG

Next: scripts/bundle.sh builds "build/SwiftCast Dev.app" signed with it. Grant SwiftCast Dev
its permissions once (Settings → General lists them); they now survive every rebuild.
If macOS asks whether codesign may use the key, choose Always Allow.
MSG
