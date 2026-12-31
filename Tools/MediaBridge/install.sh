#!/bin/bash
set -euo pipefail
umask 077

bridge_source="$(cd "$(dirname "$0")" && pwd)"
bridge_support="$HOME/Library/Application Support/HomeApp Media Bridge"
agent_dir="$HOME/Library/LaunchAgents"
agent_path="$agent_dir/HomeApp.MediaBridge.plist"
domain="gui/$(id -u)"
label="HomeApp.MediaBridge"
python_bin="${MEDIA_BRIDGE_PYTHON:-python3}"

if [[ "$(uname -s)" != Darwin ]]; then
    printf '%s\n' 'Install the media bridge on a Mac.' >&2
    exit 1
fi

"$python_bin" -c 'import sys; sys.exit(sys.version_info < (3, 9))'
mkdir -p "$bridge_support" "$agent_dir"
chmod 700 "$bridge_support"
"$python_bin" -m venv "$bridge_support/venv"
bridge_python="$bridge_support/venv/bin/python"
"$bridge_python" -m pip --disable-pip-version-check install -r "$bridge_source/requirements.txt"
install -m 600 "$bridge_source/media_bridge.py" "$bridge_support/media_bridge.py"

"$bridge_python" - "$bridge_source/HomeApp.MediaBridge.plist" "$agent_path" "$bridge_support" <<'PY'
from pathlib import Path
import plistlib
import sys

template, target, support = map(Path, sys.argv[1:])
config = plistlib.loads(template.read_bytes())
config["WorkingDirectory"] = str(support)
config["ProgramArguments"] = [str(support / "venv/bin/python"), "-B", str(support / "media_bridge.py")]
target.write_bytes(plistlib.dumps(config))
PY

launchctl bootout "$domain/$label" 2>/dev/null || true
# bootout returns before the old job is gone; bootstrapping too early fails with error 5.
for _ in {1..20}; do
    launchctl print "$domain/$label" >/dev/null 2>&1 || break
    sleep 0.5
done
launchctl enable "$domain/$label"
launchctl bootstrap "$domain" "$agent_path"

printf '%s\n' 'Media bridge installed. Use --copy-setup-code on the Mac to enter its code in Home App.'
