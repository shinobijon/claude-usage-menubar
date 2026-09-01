#!/bin/bash
# Builds claude-usage-tap and ClaudeUsage.app into ./build.
set -euo pipefail

cd "$(dirname "$0")"
BUILD=build
APP="$BUILD/ClaudeUsage.app"

rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$BUILD/bin"

echo "==> claude-usage-tap"
swiftc -O -warnings-as-errors \
  -o "$BUILD/bin/claude-usage-tap" \
  Sources/tap/main.swift

echo "==> ClaudeUsage.app"
swiftc -O -warnings-as-errors \
  -framework AppKit \
  -o "$APP/Contents/MacOS/ClaudeUsage" \
  Sources/menubar/main.swift

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>            <string>ClaudeUsage</string>
  <key>CFBundleDisplayName</key>     <string>Claude Usage</string>
  <key>CFBundleExecutable</key>      <string>ClaudeUsage</string>
  <key>CFBundleIdentifier</key>      <string>io.github.shinobijon.claude-usage</string>
  <key>CFBundleVersion</key>         <string>1.0</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundlePackageType</key>     <string>APPL</string>
  <key>LSMinimumSystemVersion</key>  <string>13.0</string>
  <key>LSUIElement</key>             <true/>
  <key>NSHighResolutionCapable</key> <true/>
</dict>
</plist>
PLIST

# Ad-hoc signature: unsigned bundles get re-quarantined by Gatekeeper on some
# systems and lose their UserDefaults identity across rebuilds.
codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1 \
  && echo "    signed (ad-hoc)" \
  || echo "    warning: ad-hoc signing failed; the app still runs"

echo
echo "Built:"
echo "  $PWD/$BUILD/bin/claude-usage-tap"
echo "  $PWD/$APP"
