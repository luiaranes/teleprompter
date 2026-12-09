#!/bin/bash
# Build the release binary and assemble an ad-hoc signed build/Teleprompter.app
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP="build/Teleprompter.app"

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Teleprompter" "$APP/Contents/MacOS/Teleprompter"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Single executable, so no --deep (deprecated).
codesign --force --sign - "$APP"
codesign --verify --verbose=2 "$APP"
echo "Built $ROOT/$APP"
