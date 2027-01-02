#!/usr/bin/env bash
# Local release gate. The live option provisions and removes its own two runtimes.
set -euo pipefail
DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORKSPACE_ROOT="$(cd "$DEPLOY_DIR/.." && pwd)"
VALIDATION_PYTHON="${MN_VALIDATION_PYTHON:-$WORKSPACE_ROOT/mn-system-tests/.venv/bin/python}"
usage() {
  echo 'Usage: scripts/release.sh check-runtime [--offline|--two-runtimes]'
}
if [[ $# -gt 1 ]]; then
  usage >&2
  exit 2
fi
case "${1:---offline}" in
--offline) live=N ;;
--two-runtimes) live=Y ;;
-h | --help)
  usage
  exit 0
  ;;
*)
  usage >&2
  exit 2
  ;;
esac
# Resolve against the caller's installation before MN_HOME is isolated below.
source "$DEPLOY_DIR/scripts/release/common.sh"
engine=$(release_wasmtime)
export MN_WASMTIME_BIN="$engine"
test -x "$VALIDATION_PYTHON" || {
  printf 'Set MN_VALIDATION_PYTHON to the provisioned system-test Python environment.\n' >&2
  exit 1
}
VALIDATION_HOME="$(mktemp -d "${TMPDIR:-/tmp}/mn-split-validation.XXXXXX")"
trap 'rm -rf "$VALIDATION_HOME"' EXIT
export MN_HOME="$VALIDATION_HOME" MN_ENV=test RUN_MN_SYSTEM_TESTS=1
# Caller catalog settings take precedence over the runtime attached by each test.
unset MN_BLUEPRINT_SOURCE MN_BLUEPRINT_LOCAL MN_BLUEPRINT_REPO MN_BLUEPRINT_HOST_URL

# Before preparation, validate a candidate inventory rather than rejecting the
# source changes that the release is about to version. Resumes pass the frozen index.
release_index="${MN_RELEASE_INDEX_FILE:-$VALIDATION_HOME/python-packages.toml}"
if [[ -z "${MN_RELEASE_INDEX_FILE:-}" ]]; then
  "$VALIDATION_PYTHON" - "$DEPLOY_DIR" "$WORKSPACE_ROOT" "$release_index" <<'PY_INDEX'
import importlib.util, shutil, sys
from pathlib import Path
deploy, workspace, index = map(Path, sys.argv[1:])
spec = importlib.util.spec_from_file_location("inventory", deploy / "scripts/lib/python-package-index.py")
inventory = importlib.util.module_from_spec(spec)
spec.loader.exec_module(inventory)
shutil.copyfile(deploy / "package-index/python-packages.toml", index)
inventory.synchronize(index, workspace, "0.0.0", independent=True, write_projects=False)
PY_INDEX
fi
"$VALIDATION_PYTHON" "$DEPLOY_DIR/scripts/lib/python-package-index.py" \
  "$release_index" "$WORKSPACE_ROOT" 0.0.0 --verify-worktree --verify-dependencies

CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$(release_build_cache check-runtime)}"
export CARGO_TARGET_DIR
for component in mn-client-support mn-cli mn-api mn-sdk/rust; do
  crates=$(local_crate_options "$WORKSPACE_ROOT/$component")
  # shellcheck disable=SC2086 # crates is a list of options.
  cargo clean --locked --manifest-path "$WORKSPACE_ROOT/$component/Cargo.toml" $crates
  [ "$component" = mn-sdk/rust ] && continue
  # shellcheck disable=SC2086
  cargo clean --locked --release --target wasm32-wasip2 \
    --manifest-path "$WORKSPACE_ROOT/$component/Cargo.toml" $crates
done
for component in mn-client-support mn-cli mn-api; do
  cargo test --locked --manifest-path "$WORKSPACE_ROOT/$component/Cargo.toml"
  cargo build --locked --manifest-path "$WORKSPACE_ROOT/$component/Cargo.toml" --bins
done
export MN_RUST_CLIENT_BIN="$VALIDATION_HOME/wasm-bin"
mkdir -p "$MN_RUST_CLIENT_BIN"
"$DEPLOY_DIR/scripts/release/client-artifacts.sh" clients "$MN_RUST_CLIENT_BIN" --wasm-only
ln -s "$engine" "$MN_RUST_CLIENT_BIN/wasmtime"
for command in mn mn-api mn-client-support; do
  "$engine" run -C cache=n "$MN_RUST_CLIENT_BIN/mn-client-support.wasm" --print-launcher >"$MN_RUST_CLIENT_BIN/$command"
  chmod 755 "$MN_RUST_CLIENT_BIN/$command"
done
cp "$CARGO_TARGET_DIR/debug/mn-web-ui-server" "$MN_RUST_CLIENT_BIN/"
(cd "$WORKSPACE_ROOT/mn-system-tests" && "$VALIDATION_PYTHON" -m pytest tests/integration/installer -q)
(cd "$WORKSPACE_ROOT/mn-system-tests" && "$VALIDATION_PYTHON" -m pytest \
  tests/integration/contracts/test_api_contracts.py \
  tests/integration/contracts/test_worker_supervision_transport.py \
  tests/integration/contracts/test_surface_proxy_publication.py \
  tests/integration/contracts/test_runtime_retirement_transport.py \
  tests/integration/contracts/test_cli_contracts.py \
  tests/integration/contracts/test_model_replica_contracts.py \
  tests/integration/contracts/test_provider_default_overrides.py \
  tests/integration/contracts/test_run_admission_contracts.py \
  tests/integration/contracts/test_federated_model_status_contract.py \
  tests/integration/contracts/test_blueprint_runtime_model_preflight_contract.py -q)
(cd "$DEPLOY_DIR" && "$VALIDATION_PYTHON" -m pytest tests/test_job_ui_proxy.py -q)
(cd "$WORKSPACE_ROOT/mn-system-tests" && "$VALIDATION_PYTHON" -m pytest -q \
  tests/integration/contracts/test_native_rust_client.py \
  tests/integration/contracts/test_cli_python_parity.py \
  tests/integration/contracts/test_api_python_parity.py \
  tests/integration/contracts/test_wasm_release.py)
(cd "$WORKSPACE_ROOT/MirrorNeuron" && mix test --no-start tests/unit/grpc/runtime_control_auth_test.exs tests/unit/grpc/runtime_membership_test.exs tests/unit/grpc/runtime_control_route_test.exs tests/unit/runner/core_environment_test.exs tests/e2e/runner/core_connection_test.exs)
if [ "$live" = Y ]; then
  (cd "$WORKSPACE_ROOT/mn-system-tests" && MN_SPLIT_RUNTIME_ACCEPTANCE=1 "$VALIDATION_PYTHON" -m pytest -q \
    tests/integration/live/test_split_runtime_acceptance.py \
    tests/integration/live/test_node_lifecycle.py)
else
  printf 'Offline gate passed. Release also requires --two-runtimes (Podman and Elixir).\n'
fi
