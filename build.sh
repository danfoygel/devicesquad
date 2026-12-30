#!/bin/bash
# Builds DeviceSquad as build/DeviceSquad.app; --install also copies it to ~/Applications and opens it.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
version=0.1.0

swift build -c release --package-path "$here"
bin=$(swift build -c release --package-path "$here" --show-bin-path)

app="$here/build/DeviceSquad.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$bin/DeviceSquad" "$app/Contents/MacOS/DeviceSquad"
cat >"$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>local.devicesquad</string>
    <key>CFBundleName</key><string>DeviceSquad</string>
    <key>CFBundleExecutable</key><string>DeviceSquad</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSLocalNetworkUsageDescription</key><string>DeviceSquad connects to your Android phones on the Wi-Fi.</string>
</dict>
</plist>
EOF
# Signed with the Mac's Apple Development certificate when it has one, so macOS keeps the app's Screen Recording
# permission (for recording a device's mirror) across rebuilds; ad hoc otherwise, and then macOS may ask again.
identity=$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)
if [ -n "$identity" ] && codesign --force --sign "$identity" "$app" >/dev/null 2>&1; then
    echo "Signed as $identity"
else
    codesign --force --sign - "$app" >/dev/null
fi
echo "Built $app"

if [ "${1:-}" = "--install" ]; then
    pkill -x DeviceSquad 2>/dev/null || true
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/DeviceSquad.app"
    cp -R "$app" "$HOME/Applications/"
    open "$HOME/Applications/DeviceSquad.app"
    echo "Installed ~/Applications/DeviceSquad.app"
fi
