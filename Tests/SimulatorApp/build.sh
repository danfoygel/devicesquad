#!/bin/bash
# Builds Long Shot's test page (LongShotPage.swift) into an app for the iOS Simulator, without an Xcode project:
#   Tests/SimulatorApp/build.sh [output folder]     (default .build/simulator-app)
# and prints the .app's path. The simulator tests (Tests/SimulatorTests) run this themselves.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="${1:-$here/../../.build/simulator-app}"
app="$out/LongShotPage.app"
rm -rf "$app"
mkdir -p "$app"
xcrun --sdk iphonesimulator swiftc -swift-version 5 -parse-as-library -module-name LongShotPage -O \
    -target "$(uname -m)-apple-ios18.0-simulator" "$here/LongShotPage.swift" -o "$app/LongShotPage"
cp "$here/Info.plist" "$app/Info.plist"
codesign --force --sign - "$app" >/dev/null 2>&1
echo "$app"
