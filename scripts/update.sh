#!/usr/bin/env bash
# Update-only release: publish just the components whose sources changed, each
# at its next patch version, then pin them in install.sh and a new support
# snapshot. Two phases:
#   scripts/update.sh            # --plan (default): preview versions, no writes
#   scripts/update.sh --apply    # build, upload, verify, commit and push pins
# Limit kinds with --only (python clients web-ui motifs skills-wasm sdk core membrane).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=release/common.sh
source "$SCRIPT_DIR/release/common.sh"
export PYTHONDONTWRITEBYTECODE=1
python=$(release_python "$DEPLOY_DIR" python3.12)
exec "$python" "$SCRIPT_DIR/lib/release-changed-components.py" "$@"
