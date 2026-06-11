#!/bin/bash
# Build script for ScreenSage
# Uses bundled Swift 6.0.3 toolchain to work around CLT incompatibility
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TOOLCHAIN="$SCRIPT_DIR/.toolchain/usr"
SWIFT="$TOOLCHAIN/bin/swift"
SDK="/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk"

cd "$SCRIPT_DIR/ScreenSage"

SDKROOT="$SDK" "$SWIFT" build \
  --product ScreenSage \
  -Xswiftc -Xfrontend -Xswiftc -disable-round-trip-debug-types \
  "$@"

echo "Build succeeded."
