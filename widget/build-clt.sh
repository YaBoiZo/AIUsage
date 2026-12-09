#!/bin/bash
# Builds the widget + host app with only the Command Line Tools (no Xcode),
# reusing the installed bundle's Info.plists, then re-signs and reinstalls.
set -euo pipefail
cd "$(dirname "$0")"

APP="/Applications/AI Usage.app"
OUT="build-clt"
SDK="$(xcrun --show-sdk-path)"
TARGET="arm64-apple-macos14.0"
rm -rf "$OUT"; mkdir -p "$OUT"

[ -d "$APP/Contents/PlugIns/AIUsageWidget.appex" ] || { echo "installed app missing; needs one Xcode build first" >&2; exit 1; }
cp -R "$APP" "$OUT/AI Usage.app"
BUNDLE="$OUT/AI Usage.app"
APPEX="$BUNDLE/Contents/PlugIns/AIUsageWidget.appex"

echo "==> compiling widget"
swiftc -O -sdk "$SDK" -target "$TARGET" -parse-as-library -application-extension \
  -module-name AIUsageWidget \
  Widget/AIUsageWidget.swift Shared/Snapshot.swift Shared/WidgetViews.swift \
  -Xlinker -e -Xlinker _NSExtensionMain \
  -o "$APPEX/Contents/MacOS/AIUsageWidget"

# The host app is left as built by Xcode: it is only the launcher window, and
# its @State needs the SwiftUI macro plugin that ships with Xcode, not the CLT.

echo "==> icon"
mkdir -p "$BUNDLE/Contents/Resources"
cp ../icon/AppIcon.icns "$BUNDLE/Contents/Resources/AppIcon.icns"
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$BUNDLE/Contents/Info.plist" 2>/dev/null || true

echo "==> signing"
codesign --force -s - --entitlements Widget/Widget.entitlements "$APPEX"
codesign --force -s - --entitlements Host/Host.entitlements "$BUNDLE"
codesign --verify --deep --strict "$BUNDLE"

echo "==> installing"
pkill -x "AI Usage" 2>/dev/null || true
pkill -x AIUsageWidget 2>/dev/null || true
rm -rf "$APP"
cp -R "$BUNDLE" "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
open -g -a "$APP"
echo "installed $APP"
