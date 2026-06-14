#!/bin/bash
# Build ScreenSage and assemble a proper .app bundle.
#
# Why a bundle: a bare SwiftPM executable can't hold screen-recording permission
# (TCC tracks apps by bundle id + signature) and can't reliably take keyboard focus.
# Packaging into ScreenSage.app + ad-hoc signing fixes both.
set -euo pipefail

cd "$(dirname "$0")"

SWIFT="./.toolchain/swift-6.0.3-RELEASE/usr/bin/swift"
[ -x "$SWIFT" ] || SWIFT="swift"   # fall back to system Swift if toolchain absent

CONFIG="${1:-debug}"               # './build-app.sh release' for an optimized build
APP="ScreenSage.app"
BIN_DIR="${APP}/Contents/MacOS"
RES_DIR="${APP}/Contents/Resources"

echo "==> Building (${CONFIG})"
"$SWIFT" build --product ScreenSage -c "$CONFIG"

BIN_PATH="$("$SWIFT" build --product ScreenSage -c "$CONFIG" --show-bin-path)/ScreenSage"
[ -f "$BIN_PATH" ] || { echo "error: binary not found at ${BIN_PATH}" >&2; exit 1; }

echo "==> Assembling ${APP}"
rm -rf "$APP"
mkdir -p "$BIN_DIR" "$RES_DIR"
cp "$BIN_PATH" "${BIN_DIR}/ScreenSage"
cp Resources/Info.plist "${APP}/Contents/Info.plist"

echo "==> Ad-hoc signing"
# Stable identifier so TCC keeps the screen-recording grant across rebuilds.
# Prefer the self-signed "ScreenSage Self-Signed" identity: its designated
# requirement is (identifier + cert hash), which is STABLE across rebuilds — unlike
# ad-hoc, whose requirement is the cdhash and changes every build, silently
# invalidating the screen-recording grant. Falls back to ad-hoc if the cert is absent
# (run setup-cert.sh once to create it).
CERT_HASH="$(security find-identity -p codesigning 2>/dev/null | awk '/ScreenSage Self-Signed/{print $2; exit}')"
if [ -n "$CERT_HASH" ]; then
    echo "    using self-signed identity ${CERT_HASH}"
    codesign --force --deep --sign "$CERT_HASH" \
        --identifier com.screensage.app \
        "$APP"
else
    echo "    WARNING: self-signed cert not found, falling back to ad-hoc"
    echo "    (screen-recording permission will reset on every rebuild — run ./setup-cert.sh)"
    codesign --force --deep --sign - \
        --identifier com.screensage.app \
        "$APP"
fi

echo "==> Done: ${APP}"
echo "    Run:  open ${APP}   (or double-click in Finder)"
echo "    First run will prompt for Screen Recording permission."
