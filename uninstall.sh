#!/bin/bash
# Removes everything install.sh added and unsets the statusLine hook.
set -euo pipefail

LABEL=io.github.shinobijon.claude-usage
APP_DEST="$HOME/Applications/ClaudeUsage.app"
TAP_DEST="$HOME/.local/bin/claude-usage-tap"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
SETTINGS="$HOME/.claude/settings.json"
[ -L "$SETTINGS" ] && SETTINGS=$(readlink -f "$SETTINGS")

PY=$(command -v /usr/bin/python3 || command -v python3) || PY=""

echo "==> Stopping and removing the app"
launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || launchctl unload "$PLIST" 2>/dev/null || true
pkill -f "$APP_DEST/Contents/MacOS/ClaudeUsage" 2>/dev/null || true
rm -f "$PLIST"
rm -rf "$APP_DEST"
rm -f "$TAP_DEST"

if [ -n "$PY" ] && [ -f "$SETTINGS" ]; then
  echo "==> Unwiring the statusLine hook"
  cp "$SETTINGS" "$SETTINGS.bak.$(date +%Y%m%d%H%M%S)"
  "$PY" - "$SETTINGS" <<'PY'
import json, re, shlex, sys

path = sys.argv[1]
with open(path) as f:
    settings = json.load(f)

line = settings.get("statusLine")
command = line.get("command", "") if isinstance(line, dict) else ""

if "claude-usage-tap" not in command:
    print("    not wired to this tool; leaving settings.json alone")
    sys.exit(0)

# If we chained an earlier statusline, hand it back rather than dropping it.
match = re.search(r"--exec\s+(.+)$", command)
if match:
    restored = shlex.split(match.group(1))[0] if match.group(1).startswith(("'", '"')) else match.group(1)
    settings["statusLine"] = {"type": "command", "command": restored}
    print(f"    restored your previous statusline: {restored}")
else:
    settings.pop("statusLine", None)
    print("    removed statusLine")

with open(path, "w") as f:
    json.dump(settings, f, indent=2)
    f.write("\n")
PY
fi

rm -rf "$HOME/.claude/usage-menubar"
echo
echo "Removed. Your settings.json backups are still in ~/.claude/."
