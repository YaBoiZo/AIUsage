#!/bin/bash
# Installs AI Usage: builds the menu bar app and registers two LaunchAgents -
# one that keeps the snapshot fresh, one that starts the app at login.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
AGENTS="$HOME/Library/LaunchAgents"
# APP is set once the menu bar app has been copied into /Applications below.

mkdir -p "$AGENTS" "$HOME/.aiusage/manual" "$HOME/.aiusage/raw"

# /usr/bin/python3 is an xcrun shim: it fails outright whenever the active
# Xcode selection is missing or its licence is unaccepted. Prefer a real
# interpreter so the LaunchAgent cannot be broken by an unrelated Xcode change.
PYTHON=""
for candidate in \
  /Library/Frameworks/Python.framework/Versions/*/bin/python3 \
  /opt/homebrew/bin/python3 \
  /usr/local/bin/python3 \
  /usr/bin/python3
do
  if [ -x "$candidate" ] && "$candidate" -c 'import json,pathlib' >/dev/null 2>&1; then
    PYTHON="$candidate"
    break
  fi
done
[ -n "$PYTHON" ] || { echo "no usable python3 found" >&2; exit 1; }
echo "==> using python: $PYTHON"
# Pinned for the menu bar app too: resolving python3 off PATH at run time lands
# on the /usr/bin shim, which follows whatever Xcode is selected.
printf '%s\n' "$PYTHON" > "$HOME/.aiusage/python-path"

echo "==> building menu bar app"
"$HERE/menubar/build.sh"
# Installed into /Applications so macOS can discover it by name like any other
# app, rather than leaving it running from a build directory.
rm -rf "/Applications/AI Usage Menu.app"
cp -R "$HERE/menubar/build/AIUsage.app" "/Applications/AI Usage Menu.app"
APP="/Applications/AI Usage Menu.app"

# --- Notification Center widget -------------------------------------------
# Needs a full Xcode (not just Command Line Tools); skipped rather than fatal
# so the menu bar app still installs on a machine without it.
if xcodebuild -version >/dev/null 2>&1; then
  echo "==> building Notification Center widget"
  ( cd "$HERE/widget" \
    && "$PYTHON" genproject.py >/dev/null \
    && xcodebuild -project AIUsage.xcodeproj -scheme AIUsageHost \
         -configuration Release -derivedDataPath build build >/dev/null 2>&1 ) \
    && rm -rf "/Applications/AI Usage.app" \
    && cp -R "$HERE/widget/build/Build/Products/Release/AI Usage.app" /Applications/ \
    && rm -rf "$HERE/widget/build/Build/Products/Release/AI Usage.app" \
    && /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
         -f "/Applications/AI Usage.app" \
    && open -a "/Applications/AI Usage.app" \
    && echo "    installed /Applications/AI Usage.app (launch registers the widget)" \
    || echo "    widget build failed - menu bar app is unaffected"
else
  echo "==> skipping widget (full Xcode not selected)"
fi

# --- collector agent: refresh the snapshot every 5 minutes -----------------
cat > "$AGENTS/local.aiusage.collector.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>            <string>local.aiusage.collector</string>
  <key>ProgramArguments</key>
  <array>
    <string>$PYTHON</string>
    <string>$HERE/collector/aiusage_collect.py</string>
  </array>
  <key>StartInterval</key>    <integer>300</integer>
  <key>RunAtLoad</key>        <true/>
  <key>StandardErrorPath</key><string>$HOME/.aiusage/collector.log</string>
</dict>
</plist>
PLIST

# --- app agent: launch the menu bar app at login ---------------------------
cat > "$AGENTS/local.aiusage.menubar.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>            <string>local.aiusage.menubar</string>
  <key>ProgramArguments</key>
  <array>
    <string>$APP/Contents/MacOS/AIUsage</string>
  </array>
  <key>RunAtLoad</key>        <true/>
  <key>KeepAlive</key>        <false/>
</dict>
</plist>
PLIST

echo "==> loading agents"
for label in local.aiusage.collector local.aiusage.menubar; do
  launchctl bootout "gui/$UID/$label" 2>/dev/null || true
done
# bootout is asynchronous; bootstrapping before teardown finishes fails with
# "Bootstrap failed: 5: Input/output error".
sleep 2
for label in local.aiusage.collector local.aiusage.menubar; do
  launchctl bootstrap "gui/$UID" "$AGENTS/$label.plist"
done

echo
echo "installed."
echo "  menu bar app : $APP"
echo "  snapshot     : $HOME/.aiusage/state.json"
echo "  providers    : $HOME/.aiusage/providers.json"
