#!/usr/bin/env bash
#
# Stop and remove the rotatrix-gestures LaunchAgent. Leaves the installed binary,
# config and logs in place (pass --purge to remove those too).
#
set -euo pipefail

LABEL="com.rotatrix.gestures"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
APP_SUPPORT="$HOME/Library/Application Support/RotatrixGestures"
UID_NUM="$(id -u)"

echo "==> Stopping and removing service"
launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
rm -f "$PLIST"
echo "    removed $PLIST"

if [ "${1:-}" = "--purge" ]; then
  rm -rf "$APP_SUPPORT"
  rm -f "$HOME/Library/Logs/rotatrix-gestures.out.log" \
        "$HOME/Library/Logs/rotatrix-gestures.err.log"
  echo "    purged $APP_SUPPORT and logs"
else
  echo "    left in place: $APP_SUPPORT  (re-run with --purge to delete)"
fi

echo "You may also remove its entry in System Settings > Privacy & Security > Accessibility."
