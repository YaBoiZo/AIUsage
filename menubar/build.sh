#!/bin/bash
# Builds AIUsage.app - a background-only (LSUIElement) SwiftUI menu bar app.
# No Xcode project and no code signing required: it runs locally, ad-hoc signed.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HERE/build/AIUsage.app"
MACOS="$APP/Contents/MacOS"

rm -rf "$APP"
mkdir -p "$MACOS" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>                <string>AI Usage Menu</string>
  <key>CFBundleDisplayName</key>         <string>AI Usage Menu</string>
  <key>CFBundleIdentifier</key>          <string>local.aiusage.menubar</string>
  <key>CFBundleExecutable</key>          <string>AIUsage</string>
  <key>CFBundlePackageType</key>         <string>APPL</string>
  <key>CFBundleShortVersionString</key>  <string>1.0</string>
  <key>CFBundleVersion</key>             <string>1</string>
  <key>LSMinimumSystemVersion</key>      <string>14.0</string>
  <!-- Menu bar only: no Dock icon, no app switcher entry. -->
  <key>LSUIElement</key>                 <true/>
  <key>NSHighResolutionCapable</key>     <true/>
  <key>CFBundleIconFile</key>            <string>AppIcon</string>
  <!-- The Notification Center widget is sandboxed and cannot launch Terminal,
       so its sign-in taps deep-link here, to the unsandboxed menu bar app. -->
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key>    <string>local.aiusage.menubar</string>
      <key>CFBundleURLSchemes</key> <array><string>aiusage</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

cp "$HERE/../icon/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

echo "compiling..."
swiftc \
  -O \
  -parse-as-library \
  -swift-version 5 \
  -target arm64-apple-macos14.0 \
  -framework SwiftUI -framework AppKit \
  -o "$MACOS/AIUsage" \
  "$HERE"/Sources/*.swift

codesign --force --sign - "$APP" >/dev/null 2>&1 || true

echo "built: $APP"
