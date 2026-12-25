#!/usr/bin/env bash
# Start the MirrorNeuron runtime when this Linux computer boots, through a
# systemd user service. The installer sets this up; run it to restore it.
#
# Usage: ./autostart-linux.sh [--remove]
set -euo pipefail

home=${MN_HOME:-$HOME/.mn}

fail() {
  printf '%s\n' "$1" >&2
  exit 1
}

[ "$(uname -s)" = Linux ] || fail 'This script is for Linux.'
[ -d /run/systemd/system ] || fail 'Autostart needs systemd, which is not running here.'
[ -x "$home/bin/mn-runtime" ] || fail "No runtime is installed in $home."

case "${1:-}" in
  '')
    systemctl --user enable --now podman.socket
    # Also turns on lingering, so the service starts without a login.
    MN_HOME=$home "$home/bin/mn-runtime" boot-service --start
    echo 'Autostart enabled. Check it with: systemctl --user status "mirror-neuron-runtime-*"'
    ;;
  --remove)
    MN_HOME=$home "$home/bin/mn-runtime" boot-service --remove
    echo 'Autostart removed, and the runtime is stopped.'
    ;;
  *) fail 'Usage: autostart-linux.sh [--remove]' ;;
esac
