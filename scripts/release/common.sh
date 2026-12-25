#!/usr/bin/env bash
# Release commands run only when the publisher sets APPLY=Y.

log() {
  printf '%s\n' "$*"
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

quote_args() {
  local arg
  for arg in "$@"; do
    printf ' %q' "$arg"
  done
  printf '\n'
}

run_or_echo() {
  if [ "$APPLY" = "Y" ]; then
    "$@"
  else
    printf 'DRY RUN:'
    quote_args "$@"
  fi
}

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

release_wasmtime() {
  local engine="${MN_WASMTIME_BIN:-}"
  if [ -z "$engine" ]; then
    engine="$(command -v wasmtime || true)"
    if [ -z "$engine" ]; then
      engine="${MN_HOME:-$HOME/.mn}/client-current/bin/wasmtime"
    fi
  fi
  if ! command_exists "$engine" || [ ! -x "$engine" ]; then
    printf 'error: Wasmtime was not found or is not executable: %s. Install the MirrorNeuron clients or set MN_WASMTIME_BIN to the Wasmtime executable.\n' "$engine" >&2
    return 1
  fi
  printf '%s/%s\n' "$(cd "$(dirname "$engine")" && pwd -P)" "$(basename "$engine")"
}

# Use the selected publishing environment, then the operation's system Python.
release_python() {
  local interpreter="${MN_PUBLISH_PYTHON:-${MN_GAR_PUBLISH_VENV:-$1/.venv-gar-publish}/bin/python}"
  if ! command_exists "$interpreter"; then
    interpreter="${MN_PUBLISH_PYTHON:-$2}"
  fi
  if ! command_exists "$interpreter"; then
    printf 'error: set MN_PUBLISH_PYTHON to a publishing interpreter (%s was not found).\n' "$interpreter" >&2
    return 1
  fi
  printf '%s\n' "$interpreter"
}

# Print the build folder that NAME keeps between releases. Each Rust version has
# its own folder, and folders of other versions are removed.
release_build_cache() {
  local root version path
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/dist/build-cache/${1:?}" || return 1
  version="$(rustc --version | awk '{print $2}')"
  if [ -z "$version" ]; then
    printf 'error: could not read the Rust version.\n' >&2
    return 1
  fi
  # Cargo creates the version folder: it will not clean one made by another tool.
  mkdir -p "$root"
  for path in "$root"/*; do
    [ "$path" = "$root/$version" ] || rm -rf "$path"
  done
  printf '%s\n' "$root/$version"
}

# Print the -p options that select every crate in a Cargo.lock without a source.
# Cargo trusts file dates, so a kept build folder could return an old build of our
# own code. Run cargo clean with these options before each release build: only
# packages that Cargo.lock pins are then reused.
local_crate_options() {
  awk '
    function finish() { if (name != "" && !pinned) print "-p " name }
    /^\[\[package\]\]/ { finish(); name = ""; pinned = 0 }
    /^name = / { gsub(/"/, "", $3); name = $3 }
    /^source = / { pinned = 1 }
    END { finish() }' "$1/Cargo.lock"
}

sha256_file() {
  if command_exists sha256sum; then
    sha256sum "$@"
  else
    shasum -a 256 "$@"
  fi
}

package_version_tag() {
  local value="$1"
  value="${value#refs/tags/}"
  value="${value#release/}"
  case "$value" in
  v*) printf '%s' "$value" ;;
  *) printf 'v%s' "$value" ;;
  esac
}
