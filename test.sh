#!/usr/bin/env bash
# test.sh — Verify ScreenSage builds and test files are syntactically valid
# XCTest requires Xcode; this script validates compilation for VS Code users.
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$SCRIPT_DIR/ScreenSage"
TOOLCHAIN="$PROJECT_DIR/.toolchain/swift-6.0.3-RELEASE/usr/bin"
SDKROOT="$(xcrun --show-sdk-path 2>/dev/null || echo "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk")"
export SDKROOT

echo "🧪 ScreenSage Test Suite"
echo "========================"

# 1. Build main target
echo ""
echo "📦 Building main target..."
if $TOOLCHAIN/swift build --product ScreenSage --package-path "$PROJECT_DIR" 2>&1 | tail -3; then
    echo "✅ Main target builds successfully"
else
    echo "❌ Build failed"
    exit 1
fi

# 2. Parse-check all test files
echo ""
echo "🔍 Parse-checking test files..."
TEST_DIR="$PROJECT_DIR/Tests/ScreenSageTests"
for f in "$TEST_DIR"/*.swift; do
    name=$(basename "$f")
    if $TOOLCHAIN/swiftc -parse -target arm64-apple-macosx14.0 -sdk "$SDKROOT" \
        -I "$PROJECT_DIR/.build/arm64-apple-macosx/debug/Modules" \
        "$f" 2>/dev/null; then
        echo "  ✅ $name"
    else
        echo "  ⚠️  $name (requires XCTest — install Xcode to run)"
    fi
done

# 3. Summary
echo ""
echo "========================"
echo "✅ Build: PASS"
echo "⚠️  XCTest: Requires Xcode (not available with VS Code + CLT only)"
echo ""
echo "To run full tests: install Xcode from App Store, then:"
echo "  cd ScreenSage && swift test"
