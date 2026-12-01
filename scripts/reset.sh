#!/bin/bash
# Puts this Mac back to before Chronos was first installed, except for what it recorded, to try installing it afresh:
# quits it, turns off opening at login, and deletes the installed app, Firefox's registration of its helper, its
# preferences, and its permissions.
#
# With --permissions, only quits it and resets its permissions, deleting nothing: for when System Settings shows a
# permission as allowed but Chronos says it isn't, because it was given to a build signed differently.
#
# It never touches the data folder, ~/Library/Application Support/Chronos (the database, its backups and the schedule),
# nor build/, where make run keeps its own: every path it deletes is spelled out below.
#
# Usage: scripts/reset.sh [INSTALLED_APP], by default ~/Applications/Chronos.app
#        scripts/reset.sh --permissions

set -euo pipefail

RECORDER=com.kingbuzzman.chronos
VIEWER=com.kingbuzzman.chronos.viewer
DATA="$HOME/Library/Application Support/Chronos"

fail() {
    echo "error: $1" >&2
    exit 1
}

# The recorder, or the viewer nested in it, whose path starts the same way.
chronos_running() { pgrep -f "Chronos.app/Contents/MacOS/Chronos" > /dev/null; }
recorder_running() { pgrep -f "Chronos.app/Contents/MacOS/Chronos( |$)" > /dev/null; }

# Only an app inside Chronos's install, never anything in the data folder.
check_installed() {
    case "$1" in
    *"$DATA"*) fail "$1 is in Chronos's data folder, which this never deletes" ;;
    *.app) ;;
    *) fail "$1 isn't an app, so it isn't deleted: pass the installed Chronos.app" ;;
    esac
}

# Only a running recorder can take itself out of the login items: there's no command for one app's. Through the same
# request as Settings' switch (LoginChannel.set).
turn_off_login() {
    if ! recorder_running; then
        echo "Chronos isn't running, so opening at login can't be turned off from here:" \
            "if it was on, it goes with the app"
        return
    fi
    echo "Turning off opening at login"
    osascript -l JavaScript > /dev/null -e "ObjC.import('Foundation');
        \$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
            '$RECORDER.login.set', \$(), \$({enabled: false}), true)"
    sleep 1
}

# Asked to quit, Chronos writes the slot it has open first; killed, that slot would be lost. A running Chronos would
# also keep the answers macOS already gave it. Only asks apps that are running: telling one that isn't to quit can
# start it first.
quit() {
    echo "Quitting Chronos"
    for id in "$VIEWER" "$RECORDER"; do
        osascript -e "if application id \"$id\" is running then tell application id \"$id\" to quit" \
            2> /dev/null || true
    done
    for _ in {1..20}; do
        chronos_running || return 0
        sleep 0.5
    done
    fail "Chronos is still running after being asked to quit. Quit it from its menu, then try again."
}

delete_install() {
    echo "Deleting the installed app, $1"
    rm -rf "$1"

    echo "Deleting Firefox's registration of chronos-ff's helper"
    rm -f "$HOME/Library/Application Support/Mozilla/NativeMessagingHosts/$RECORDER.json"

    echo "Deleting preferences, saved window state and caches"
    for id in "$RECORDER" "$VIEWER"; do
        defaults delete "$id" 2> /dev/null || true
        rm -rf "$HOME/Library/Saved Application State/$id.savedState" "$HOME/Library/Caches/$id"
    done
}

reset_permissions() {
    echo "Resetting permissions: Accessibility, Automation and the rest macOS keeps for Chronos"
    for id in "$RECORDER" "$VIEWER"; do
        tccutil reset All "$id" > /dev/null && continue
        echo "warning: couldn't reset $id's permissions; remove them in System Settings → Privacy & Security" >&2
    done
}

if [ "${1:-}" = "--permissions" ]; then
    quit
    reset_permissions
    echo
    echo "Done. Open Chronos again: it asks for Accessibility at launch, and for Automation the first time each browser"
    echo "or Terminal comes to the front."
    exit 0
fi

installed=${1:-$HOME/Applications/Chronos.app}
check_installed "$installed"
turn_off_login
quit
delete_install "$installed"
reset_permissions
echo
echo "Done. Your data is untouched, in $DATA:"
ls -l "$DATA"
echo
echo "Left for you, since there's no command for them:"
echo "- chronos-ff in Firefox: a temporary add-on is gone once Firefox quits, or remove it in about:debugging"
echo "- Notifications: macOS keeps Chronos's answer; remove it in System Settings → Notifications if it's listed"
