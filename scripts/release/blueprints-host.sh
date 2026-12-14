#!/usr/bin/env bash
# Standalone administration of the hosted blueprint inventory. Not an mn command.
set -euo pipefail
scripts=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=common.sh
source "$scripts/release/common.sh"
python=$(release_python "$scripts/.." python3)
export PYTHONDONTWRITEBYTECODE=1
exec "$python" "$scripts/lib/manage-host-blueprints.py" "$@"
