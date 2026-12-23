#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

APP="build/MemoryMoni.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/MemoryMoni" "$APP/Contents/MacOS/MemoryMoni"
cp "Resources/Info.plist" "$APP/Contents/Info.plist"

codesign --force --sign - "$APP" >/dev/null 2>&1 || true

echo "已生成: $APP"
echo "运行: open $APP"
