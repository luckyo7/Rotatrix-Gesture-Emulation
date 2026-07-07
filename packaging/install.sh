#!/usr/bin/env bash
#
# Install rotatrix-gestures as a per-user launchd background service (LaunchAgent).
# Builds the release binary, installs it + a config to Application Support, writes
# a LaunchAgent that starts it at login and keeps it alive, and loads it now.
#
set -euo pipefail

LABEL="com.rotatrix.gestures"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

APP_SUPPORT="$HOME/Library/Application Support/RotatrixGestures"
DEST_BIN="$APP_SUPPORT/rotatrix-gestures"
DEST_CONFIG="$APP_SUPPORT/config.json"
LAUNCH_AGENTS="$HOME/Library/LaunchAgents"
PLIST="$LAUNCH_AGENTS/$LABEL.plist"
LOG_DIR="$HOME/Library/Logs"
OUT_LOG="$LOG_DIR/rotatrix-gestures.out.log"
ERR_LOG="$LOG_DIR/rotatrix-gestures.err.log"
UID_NUM="$(id -u)"

echo "==> Building release binary"
( cd "$PROJECT_DIR" && swift build -c release )
BUILT_BIN="$PROJECT_DIR/.build/release/rotatrix-gestures"
[ -x "$BUILT_BIN" ] || { echo "build failed: $BUILT_BIN not found"; exit 1; }

echo "==> Installing binary to $DEST_BIN"
mkdir -p "$APP_SUPPORT" "$LOG_DIR" "$LAUNCH_AGENTS"
cp -f "$BUILT_BIN" "$DEST_BIN"
# Ad-hoc code-sign so the Accessibility (TCC) grant attaches to a stable identity.
codesign --force --sign - "$DEST_BIN" 2>/dev/null || true

# Install a default config only if the user doesn't already have one.
if [ ! -f "$DEST_CONFIG" ]; then
  cp "$PROJECT_DIR/config.example.json" "$DEST_CONFIG"
  echo "    wrote default config:   $DEST_CONFIG"
else
  echo "    keeping existing config: $DEST_CONFIG"
fi

echo "==> Writing LaunchAgent $PLIST"
cat > "$PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$DEST_BIN</string>
        <string>--config</string>
        <string>$DEST_CONFIG</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardOutPath</key>
    <string>$OUT_LOG</string>
    <key>StandardErrorPath</key>
    <string>$ERR_LOG</string>
</dict>
</plist>
PLISTEOF

plutil -lint "$PLIST" >/dev/null

echo "==> Loading service into gui/$UID_NUM"
launchctl bootout   "gui/$UID_NUM/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST"
launchctl enable    "gui/$UID_NUM/$LABEL"
launchctl kickstart -k "gui/$UID_NUM/$LABEL"

cat <<DONE

Installed and started.
  Binary:  $DEST_BIN
  Config:  $DEST_CONFIG
  Logs:    $ERR_LOG

IMPORTANT — grant Accessibility permission, or gestures are silently dropped:
  System Settings > Privacy & Security > Accessibility
  Add and enable:  $DEST_BIN
Then restart the service:
  launchctl kickstart -k gui/$UID_NUM/$LABEL

Manage the service:
  Status:   launchctl print gui/$UID_NUM/$LABEL | grep -E 'state|pid'
  Restart:  launchctl kickstart -k gui/$UID_NUM/$LABEL
  Stop:     launchctl bootout gui/$UID_NUM/$LABEL
  Uninstall: $SCRIPT_DIR/uninstall.sh
DONE
