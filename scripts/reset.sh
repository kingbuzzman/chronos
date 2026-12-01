#!/bin/bash
# Puts this Mac back to before Chronos was first installed, except for what it recorded, to try installing it afresh:
# quits it, turns off opening at login, and deletes the installed app, Firefox's registration of its helper, its
# preferences, and its permissions.
#
# It never touches the data folder, ~/Library/Application Support/Chronos (the database, its backups and the schedule),
# nor build/, where make run keeps its own: every path it deletes is spelled out below.
#
# Usage: scripts/reset.sh [INSTALLED_APP], by default ~/Applications/Chronos.app

set -euo pipefail

RECORDER=com.kingbuzzman.chronos
VIEWER=com.kingbuzzman.chronos.viewer
INSTALLED=${1:-$HOME/Applications/Chronos.app}
DATA="$HOME/Library/Application Support/Chronos"

case "$INSTALLED" in
*"$DATA"*)
    echo "error: $INSTALLED is in Chronos's data folder, which this never deletes" >&2
    exit 1
    ;;
*.app) ;;
*)
    echo "error: $INSTALLED isn't an app, so it isn't deleted: pass the installed Chronos.app" >&2
    exit 1
    ;;
esac

# The recorder, or the viewer nested in it, whose path starts the same way.
running() { pgrep -f "Chronos.app/Contents/MacOS/Chronos" > /dev/null; }

# Only a running recorder can take itself out of the login items: there's no command for one app's. Through the same
# request as Settings' switch (LoginChannel.set).
if pgrep -f "Chronos.app/Contents/MacOS/Chronos( |$)" > /dev/null; then
    echo "Turning off opening at login"
    osascript -l JavaScript -e "ObjC.import('Foundation');
        \$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
            '$RECORDER.login.set', \$(), \$({enabled: false}), true)" > /dev/null
    sleep 1
else
    echo "Chronos isn't running, so opening at login can't be turned off from here: if it was on, it goes with the app"
fi

# Asked to quit, Chronos writes the slot it has open first; killed, that slot would be lost.
echo "Quitting Chronos"
# Only if running: telling an app that isn't to quit can start it first.
for id in "$VIEWER" "$RECORDER"; do
    osascript -e "if application id \"$id\" is running then tell application id \"$id\" to quit" 2> /dev/null || true
done
for _ in {1..20}; do running || break; sleep 0.5; done
if running; then
    echo "error: Chronos is still running after being asked to quit. Quit it from its menu, then try again." >&2
    exit 1
fi

echo "Deleting the installed app, $INSTALLED"
rm -rf "$INSTALLED"

echo "Deleting Firefox's registration of chronos-ff's helper"
rm -f "$HOME/Library/Application Support/Mozilla/NativeMessagingHosts/$RECORDER.json"

echo "Deleting preferences, saved window state and caches"
for id in "$RECORDER" "$VIEWER"; do
    defaults delete "$id" 2> /dev/null || true
    rm -rf "$HOME/Library/Saved Application State/$id.savedState" "$HOME/Library/Caches/$id"
done

echo "Resetting permissions: Accessibility, Automation and the rest macOS keeps for Chronos"
for id in "$RECORDER" "$VIEWER"; do
    tccutil reset All "$id" > /dev/null || echo "warning: couldn't reset $id's permissions; remove them in System Settings → Privacy & Security" >&2
done

echo
echo "Done. Your data is untouched, in $DATA:"
ls -l "$DATA"
echo
echo "Left for you, since there's no command for them:"
echo "- chronos-ff in Firefox: a temporary add-on is gone once Firefox quits, or remove it in about:debugging"
echo "- Notifications: macOS keeps Chronos's answer; remove it in System Settings → Notifications if it's listed"
