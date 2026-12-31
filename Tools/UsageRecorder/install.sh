#!/bin/bash
# Builds Home App for this Mac, puts it in ~/Applications, and has launchd open it at login and
# again whenever it stops while Record Usage on This Mac is on.
set -euo pipefail
umask 077

project="$(cd "$(dirname "$0")/../.." && pwd)"
app="$HOME/Applications/Home App.app"
domain="gui/$(id -u)"
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT

/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild build -project "$project/Home App.xcodeproj" -scheme HomeApp \
    -configuration Debug -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath "$build" \
    -allowProvisioningUpdates SWIFT_OPTIMIZATION_LEVEL=-O -quiet
built="$build/Build/Products/Debug-maccatalyst/HomeApp.app"
codesign --verify --strict "$built"
bundle_id="$(/usr/bin/defaults read "$built/Contents/Info" CFBundleIdentifier)"
label="$bundle_id.Recorder"
agent="$HOME/Library/LaunchAgents/$label.plist"

launchctl bootout "$domain/$label" 2>/dev/null || true
# bootout returns before the old job is gone; bootstrapping too early fails with error 5.
for _ in {1..20}; do
    launchctl print "$domain/$label" >/dev/null 2>&1 || break
    sleep 0.5
done
# `open` started the app, so it outlives the job. The log is written line by line, and the next
# start logs the time between as a gap.
pkill -TERM -xf "$app/Contents/MacOS/HomeApp" || true
for _ in {1..20}; do
    pgrep -qxf "$app/Contents/MacOS/HomeApp" || break
    sleep 0.5
done
if pgrep -qf "$app/Contents/MacOS/HomeApp"; then
    printf '%s\n' 'Home App is open. Quit it, then run this again.' >&2
    exit 1
fi
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
rm -rf "$app"
ditto "$built" "$app"

/usr/bin/python3 - "$agent" "$label" "$app" "$bundle_id" <<'PY'
import plistlib
import sys

path, label, app, bundle_id = sys.argv[1:]
# Opened with `open`, not run directly: macOS gives a program launchd runs itself no window, and
# HomeKit answers only an app with an open window. `open -W` waits for it to stop, then a failing
# exit has launchd open it again, unless recording is off.
watch = ('/usr/bin/open -W "$0"; '
         '[ "$(/usr/bin/defaults read "$1" recordUsageOnThisMac 2>/dev/null)" != 1 ]')
with open(path, "wb") as file:
    plistlib.dump({
        "Label": label,
        "ProgramArguments": ["/bin/sh", "-c", watch, app, bundle_id],
        "RunAtLoad": True,
        "KeepAlive": {"SuccessfulExit": False},
        "ThrottleInterval": 10,
        "LimitLoadToSessionType": "Aqua",
        "ProcessType": "Interactive",
    }, file)
PY

launchctl enable "$domain/$label"
launchctl bootstrap "$domain" "$agent"
printf '%s\n' 'Home App is open. Turn on Record Usage on This Mac in Rooms › ••• › Settings.'
