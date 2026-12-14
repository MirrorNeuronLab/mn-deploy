#!/usr/bin/env bash
# Private blueprint packages and their public metadata catalog.
set -euo pipefail
scripts=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=../release/common.sh
source "$scripts/release/common.sh"
python=$(release_python "$scripts/.." python3)
export PYTHONDONTWRITEBYTECODE=1
exec "$python" "$scripts/lib/publish-blueprints.py" "$@"
