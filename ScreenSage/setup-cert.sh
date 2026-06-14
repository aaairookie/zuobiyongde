#!/bin/bash
# One-time setup: create a stable self-signed code-signing certificate for ScreenSage.
#
# Why: ad-hoc signing pins TCC's screen-recording grant to the binary's cdhash, which
# changes every rebuild — so the permission silently resets and macOS re-prompts (and
# captures come back black). Signing with a fixed self-signed cert makes the designated
# requirement (identifier + cert hash) stable, so you authorize once and it sticks.
#
# Run this once. Afterwards build-app.sh auto-detects and uses the identity.
set -euo pipefail

CERT_NAME="ScreenSage Self-Signed"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning 2>/dev/null | grep -q "$CERT_NAME"; then
    echo "Certificate already exists: $CERT_NAME"
    exit 0
fi

echo "==> Creating self-signed code-signing certificate..."
TMP="$(mktemp -d)"
openssl req -x509 -newkey rsa:2048 -keyout "${TMP}/key.pem" -out "${TMP}/cert.pem" \
    -days 3650 -nodes -subj "/CN=${CERT_NAME}" \
    -addext "basicConstraints=critical,CA:false" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning"
openssl pkcs12 -export -inkey "${TMP}/key.pem" -in "${TMP}/cert.pem" \
    -out "${TMP}/identity.p12" -passout pass:screensage -name "$CERT_NAME"
security import "${TMP}/identity.p12" -k "$KEYCHAIN" -P screensage -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "" "$KEYCHAIN" >/dev/null 2>&1 || true
rm -rf "$TMP"

echo "==> Done. Identity:"
security find-identity -p codesigning | grep "$CERT_NAME"
echo "Now run ./build-app.sh to sign with it."
