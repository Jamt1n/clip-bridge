#!/bin/sh
# Test, build and sign build/ClipBridge.app. macOS ties permissions to the signature, so an Apple Development certificate is used
# when there is one. Without it the app is signed ad hoc, and macOS may ask for permissions again after a rebuild.
set -eu
cd "$(dirname "$0")"
APP=build/ClipBridge.app
mkdir -p $APP/Contents/MacOS
SWIFT="xcrun swiftc -O -swift-version 5 -parse-as-library -target $(uname -m)-apple-macos14.0"
$SWIFT Bridge.swift Tests.swift -o build/tests & tests=$!
$SWIFT Bridge.swift App.swift -o $APP/Contents/MacOS/ClipBridge & app=$!
wait $tests; wait $app
build/tests
cat > $APP/Contents/Info.plist <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.clipbridge.app</string>
<key>CFBundleName</key><string>ClipBridge</string>
<key>CFBundleExecutable</key><string>ClipBridge</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>ClipBridge syncs the clipboard between your Macs.</string>
<key>NSBonjourServices</key><array><string>_clipbridge._tcp</string></array>
</dict></plist>
PL
SIGN_ID=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --sign "${SIGN_ID:--}" --identifier local.clipbridge.app $APP
codesign --verify --strict $APP && echo "built $APP"
