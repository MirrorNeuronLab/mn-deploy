#!/usr/bin/env bash
# Delete package versions from the public GAR project. DANGEROUS: lists every
# selected version, then deletes only after you type exactly YES.
#   scripts/release/clear-gar.sh -v 1.3.48 --dry-run   # preview versions below 1.3.48
#   scripts/release/clear-gar.sh -v 1.3.48             # delete versions below 1.3.48
#   scripts/release/clear-gar.sh -a                    # delete every stored version
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec "${MN_CLEAN_GAR_PYTHON:-python3}" "${SCRIPT_DIR}/lib/clean-artifact-registry.py" "$@"
