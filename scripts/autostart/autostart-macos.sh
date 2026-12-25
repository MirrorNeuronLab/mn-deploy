#!/usr/bin/env bash
# Start the MirrorNeuron runtime when you log in to this Mac.
#
# Usage: ./autostart-macos.sh [--remove]
set -euo pipefail

label=io.mirrorneuron.runtime
home=${MN_HOME:-$HOME/.mn}
plist=$HOME/Library/LaunchAgents/$label.plist
starter=$home/autostart-runtime.sh
log=$home/logs/autostart.log

fail() {
  printf '%s\n' "$1" >&2
  exit 1
}

[ "$(uname -s)" = Darwin ] || fail 'This script is for macOS.'

case "${1:-}" in
  '') ;;
  --remove)
    launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || :
    rm -f "$plist" "$starter"
    echo 'Autostart removed. A running runtime is left running.'
    exit 0
    ;;
  *) fail 'Usage: autostart-macos.sh [--remove]' ;;
esac

[ -x "$home/bin/mn-runtime" ] || fail "No runtime is installed in $home."
podman=$(command -v podman) || fail 'Podman is not on PATH.'

# The plist is XML, and the paths below go into it.
case "$starter$log" in *[\&\<\>]*) fail 'MN_HOME cannot contain &, < or >.' ;; esac

mkdir -p "$home/logs" "$(dirname "$plist")"

# launchd starts jobs with a short PATH, so record the one the runtime needs.
{
  echo '#!/usr/bin/env bash'
  printf 'export MN_HOME=%q\n' "$home"
  printf 'export PATH=%q\n' "$(dirname "$podman"):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  cat <<'STARTER'
# Retry, because a disk or the network can be late after a restart.
for attempt in 1 2 3 4 5; do
  date
  podman info >/dev/null 2>&1 || podman machine start </dev/null || :
  if "$MN_HOME/bin/mn-runtime" start; then exit 0; fi
  sleep 30
done
exit 1
STARTER
} >"$starter"
chmod 700 "$starter"

# AbandonProcessGroup keeps launchd from killing the Podman machine and the
# runtime's services when the starter exits.
cat >"$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$starter</string></array>
  <key>RunAtLoad</key><true/>
  <key>AbandonProcessGroup</key><true/>
  <key>StandardOutPath</key><string>$log</string>
  <key>StandardErrorPath</key><string>$log</string>
</dict>
</plist>
PLIST
plutil -lint "$plist" >/dev/null

launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || :
launchctl bootstrap "gui/$(id -u)" "$plist"
echo "Autostart enabled. The runtime is starting now; see $log"
