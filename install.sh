#!/bin/bash
# Installs the menu bar app, the statusline tap, and the login item.
#
# What this changes, and nothing else:
#   ~/Applications/ClaudeUsage.app                        (copied)
#   ~/.local/bin/claude-usage-tap                         (copied)
#   ~/.claude/settings.json                               (adds "statusLine")
#   ~/Library/LaunchAgents/io.github.shinobijon.claude-usage.plist  (start at login)
#
# settings.json is backed up first, and an existing statusLine command is
# preserved by chaining it rather than replaced.
set -euo pipefail

cd "$(dirname "$0")"

LABEL=io.github.shinobijon.claude-usage
APP_DEST="$HOME/Applications/ClaudeUsage.app"
TAP_DEST="$HOME/.local/bin/claude-usage-tap"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
SETTINGS="$HOME/.claude/settings.json"

PY=$(command -v /usr/bin/python3 || command -v python3) || {
  echo "error: python3 not found; needed to edit settings.json safely" >&2
  exit 1
}

[ -d build/ClaudeUsage.app ] || bash build.sh

echo "==> Installing binaries"
mkdir -p "$HOME/Applications" "$HOME/.local/bin"
# Stop a running copy so the bundle can be replaced cleanly.
launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
pkill -f "$APP_DEST/Contents/MacOS/ClaudeUsage" 2>/dev/null || true
sleep 1
rm -rf "$APP_DEST"
cp -R build/ClaudeUsage.app "$APP_DEST"
cp build/bin/claude-usage-tap "$TAP_DEST"
echo "    $APP_DEST"
echo "    $TAP_DEST"

echo "==> Wiring the statusLine hook"
# Resolve a symlinked settings.json to its target, per Claude Code's own guidance.
if [ -L "$SETTINGS" ]; then
  SETTINGS=$(readlink -f "$SETTINGS")
  echo "    settings.json is a symlink; editing $SETTINGS"
fi
mkdir -p "$(dirname "$SETTINGS")"
[ -f "$SETTINGS" ] || echo '{}' > "$SETTINGS"
BACKUP="$SETTINGS.bak.$(date +%Y%m%d%H%M%S)"
cp "$SETTINGS" "$BACKUP"
echo "    backup: $BACKUP"

"$PY" - "$SETTINGS" "$TAP_DEST" <<'PY'
import json, sys, shlex

path, tap = sys.argv[1], sys.argv[2]
with open(path) as f:
    settings = json.load(f)

existing = settings.get("statusLine")
prev = existing.get("command") if isinstance(existing, dict) else None

if prev and tap in prev:
    print("    already wired; leaving it alone")
    sys.exit(0)

if prev:
    # Keep the user's statusline: the tap records usage, then hands the same
    # JSON to the old command and prints its output.
    command = f"{shlex.quote(tap)} --exec {shlex.quote(prev)}"
    print(f"    chaining your existing statusline: {prev}")
else:
    command = shlex.quote(tap)

settings["statusLine"] = {"type": "command", "command": command}
with open(path, "w") as f:
    json.dump(settings, f, indent=2)
    f.write("\n")
print(f"    statusLine -> {command}")
PY

echo "==> Installing the login item"
mkdir -p "$(dirname "$PLIST")"
cat > "$PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>            <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$APP_DEST/Contents/MacOS/ClaudeUsage</string>
  </array>
  <key>RunAtLoad</key>        <true/>
  <key>KeepAlive</key>        <false/>
  <key>ProcessType</key>      <string>Interactive</string>
</dict>
</plist>
PLISTEOF
launchctl bootstrap "gui/$UID" "$PLIST" 2>/dev/null || launchctl load "$PLIST" 2>/dev/null || true
echo "    $PLIST"

echo
echo "Done. The icon should be in your menu bar now."
echo "It reads '--%' until your next Claude Code session makes its first API call."
echo
echo "To undo everything: bash uninstall.sh"
