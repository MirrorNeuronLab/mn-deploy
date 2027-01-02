#!/usr/bin/env bash
# Prepare the host tools required by install_dev.sh.
set -euo pipefail

usage='Usage: ./scripts/prepare_dev.sh'
case ${1:-} in
-h | --help)
  echo "$usage"
  echo 'Prepare native build tools, Rust with its coverage tools, Python, Node.js and npm, Elixir/Hex/Rebar and OpenJDK (macOS), WAC, the WASI SDK and Podman.'
  exit 0
  ;;
esac
if [[ $# -ne 0 ]]; then
  echo "$usage" >&2
  exit 2
fi

scripts_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
dev_root=${XDG_DATA_HOME:-$HOME/.local/share}/mirrorneuron/dev
user_bin=${XDG_BIN_HOME:-$HOME/.local/bin}
cargo_bin=${CARGO_HOME:-$HOME/.cargo}/bin
caller_path=$PATH
export PATH="$cargo_bin:$user_bin:$PATH"

fail() {
  echo "error: $*" >&2
  exit 1
}

admin() {
  if [[ $(id -u) == 0 ]]; then
    "$@"
  elif [[ -t 0 ]]; then
    sudo "$@"
  else
    sudo -n "$@"
  fi
}

native_tools_ready() {
  local tool
  for tool in git curl cc c++ make cmake pkg-config protoc tar gzip; do
    command -v "$tool" >/dev/null || return 1
  done
  command -v sha256sum >/dev/null || command -v shasum >/dev/null || return 1
  cc -x c -fsyntax-only - <<<'#include <stdio.h>' >/dev/null 2>&1 &&
    c++ -x c++ -fsyntax-only - <<<'#include <cstdlib>' >/dev/null 2>&1
}

# TLA+ model checking in mn-system-tests needs Java 11 or later. macOS ships a
# java stub that only prints an install prompt, and Homebrew does not link its
# JDK, so run each candidate instead of checking PATH.
java_ready() {
  local java
  for java in "${JAVA_HOME:+$JAVA_HOME/bin/}java" java "$(brew --prefix openjdk 2>/dev/null)/bin/java"; do
    if "$java" -version 2>&1 | grep -E 'version "(1[1-9]|[2-9][0-9])' >/dev/null; then return; fi
  done
  return 1
}

prepare_native_tools() {
  local os prefix
  os=$(uname -s)
  case $os in
  Darwin)
    xcode-select -p >/dev/null 2>&1 ||
      fail 'Run xcode-select --install, complete the Command Line Tools installation, and rerun.'
    # A non-login shell may not have Homebrew on PATH yet.
    if ! command -v brew >/dev/null; then
      for prefix in /opt/homebrew /usr/local; do
        if [[ -x $prefix/bin/brew ]]; then
          export PATH="$prefix/bin:$PATH"
          break
        fi
      done
    fi
    if ! command -v cmake >/dev/null || ! command -v pkg-config >/dev/null ||
      ! command -v protoc >/dev/null || ! command -v elixir >/dev/null || ! java_ready; then
      command -v brew >/dev/null ||
        fail 'Install Homebrew (https://brew.sh/) to provision cmake, pkg-config, protoc, Elixir and OpenJDK, then rerun.'
      local -a packages=()
      command -v cmake >/dev/null || packages+=(cmake)
      command -v pkg-config >/dev/null || packages+=(pkgconf)
      command -v protoc >/dev/null || packages+=(protobuf)
      command -v elixir >/dev/null || packages+=(elixir)
      java_ready || packages+=(openjdk)
      HOMEBREW_NO_ASK=1 HOMEBREW_ASK='' brew install --formula "${packages[@]}"
    fi
    if ! command -v elixir >/dev/null || ! command -v mix >/dev/null; then
      fail 'Elixir or Mix is unavailable. Check the Homebrew output and rerun.'
    fi
    java_ready || fail 'Java 11 or later is unavailable. Check the Homebrew output and rerun.'
    echo '==> Preparing Hex and Rebar'
    mix local.hex --force --if-missing
    mix local.rebar --force --if-missing
    ;;
  Linux)
    if native_tools_ready; then return; fi
    echo '==> Installing native build dependencies'
    if command -v apt-get >/dev/null; then
      admin apt-get update
      admin apt-get install -y --no-install-recommends build-essential cmake pkg-config protobuf-compiler \
        git curl ca-certificates tar gzip coreutils
    elif command -v dnf >/dev/null; then
      local -a packages=(gcc gcc-c++ make cmake pkgconf-pkg-config protobuf-compiler git ca-certificates tar gzip)
      command -v curl >/dev/null || packages+=(curl)
      admin dnf install -y "${packages[@]}"
    elif command -v pacman >/dev/null; then
      admin pacman -S --needed --noconfirm base-devel cmake pkgconf protobuf git curl ca-certificates tar gzip coreutils
    else
      fail 'Install the C/C++ compiler and headers, make, cmake, pkg-config, protoc, Git and curl for your Linux distribution, then rerun.'
    fi
    ;;
  *) fail "Unsupported development host OS: $os" ;;
  esac
  native_tools_ready || fail 'Native build tools are incomplete. Check the compiler, system headers and package manager output.'
}

download() {
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 "$@"
}

prepare_rust() {
  echo '==> Preparing Rust and Cargo'
  if ! command -v rustup >/dev/null; then
    download https://sh.rustup.rs -o "$stage/rustup.sh"
    RUSTUP_INIT_SKIP_PATH_CHECK=yes sh "$stage/rustup.sh" -y --profile minimal --default-toolchain stable
  fi
  if ! rustc --version >/dev/null 2>&1 || ! cargo --version >/dev/null 2>&1; then
    rustup default stable
  fi
  if ! command -v rustup >/dev/null || ! rustc --version || ! cargo --version; then
    fail 'Rust is unavailable. Check the rustup output and rerun.'
  fi
  # The minimal profile omits the components that the pre-push hooks run.
  if ! cargo fmt --version >/dev/null 2>&1 || ! cargo clippy --version >/dev/null 2>&1; then
    rustup component add rustfmt clippy
  fi
  if ! cargo fmt --version || ! cargo clippy --version; then
    fail 'rustfmt or Clippy is unavailable. Check the rustup output and rerun.'
  fi
  # mn_test --rust-coverage in mn-system-tests needs the LLVM tools and cargo-llvm-cov.
  if ! rustup component list --installed | grep '^llvm-tools' >/dev/null; then
    rustup component add llvm-tools
  fi
  if ! cargo llvm-cov --version >/dev/null 2>&1; then
    cargo install cargo-llvm-cov --version 0.9.2 --locked
  fi
  cargo llvm-cov --version || fail 'cargo-llvm-cov is unavailable. Check the Cargo output and rerun.'
}

python_ready() {
  "$1" -c 'import ensurepip, sys, venv; print(".".join(map(str, sys.version_info[:2])))' 2>/dev/null |
    grep -Fxq "$2"
}

prepare_python() {
  local python_version=${MN_MANAGED_PYTHON_VERSION:-${MN_DEFAULT_MANAGED_PYTHON_VERSION:-3.12}}
  echo "==> Preparing uv and Python $python_version"
  if ! command -v uv >/dev/null; then
    download https://astral.sh/uv/install.sh -o "$stage/uv.sh"
    UV_UNMANAGED_INSTALL="$user_bin" sh "$stage/uv.sh"
  fi
  uv --version
  if [[ -n ${MN_PYTHON:-} ]]; then
    python_ready "$MN_PYTHON" "$python_version" || fail "MN_PYTHON must identify a working Python $python_version with venv support."
    return
  fi
  if ! python_ready "python$python_version" "$python_version" &&
    ! python_ready python3 "$python_version" && ! python_ready python "$python_version"; then
    UV_PYTHON_BIN_DIR="$user_bin" uv python install "$python_version"
    python_ready "python$python_version" "$python_version" || fail "Python $python_version is unavailable. Check the uv installation output."
  fi
}

node_ready() {
  # Match the minimum versions accepted by the Web UI's locked dependencies.
  node -e '
    const [major, minor] = process.versions.node.split(".").map(Number);
    const supported = (major === 20 && minor >= 19) || (major === 22 && minor >= 13) || major >= 24;
    process.exit(supported ? 0 : 1);
  ' >/dev/null 2>&1 &&
    npm --version >/dev/null 2>&1
}

expose_node_tools() {
  local node_dir=$1 tool target
  for tool in node nodejs npm npx; do
    target="$node_dir/bin/$tool"
    if [[ $tool == nodejs ]]; then target="$node_dir/bin/node"; fi
    if [[ -x $target && ! -e $user_bin/$tool && ! -L $user_bin/$tool ]]; then
      ln -s "$target" "$user_bin/$tool"
    fi
  done
}

prepare_node() {
  echo '==> Preparing Node.js and npm'
  local node_dir="$dev_root/node24" platform archive digest actual name
  if [[ -e $node_dir || -L $node_dir ]]; then
    export PATH="$node_dir/bin:$PATH"
    if [[ ! -x $node_dir/bin/node || ! -x $node_dir/bin/npm ]] || ! node_ready; then
      fail "The cached Node.js installation at $node_dir is unusable. Move it aside and rerun."
    fi
    expose_node_tools "$node_dir"
    return
  fi
  if node_ready; then return; fi
  case "$(uname -s)/$(uname -m)" in
  Linux/x86_64) platform=linux-x64 ;;
  Linux/aarch64 | Linux/arm64) platform=linux-arm64 ;;
  Darwin/x86_64) platform=darwin-x64 ;;
  Darwin/arm64) platform=darwin-arm64 ;;
  *) fail 'Install Node.js 24 with npm for this architecture, then rerun.' ;;
  esac
  # Resolve the current Node 24 release from its official checksum manifest.
  download https://nodejs.org/dist/latest-v24.x/SHASUMS256.txt -o "$stage/node-shasums.txt"
  archive=$(awk -v platform="$platform" '$2 ~ ("^node-v24\\.[0-9]+\\.[0-9]+-" platform "\\.tar\\.gz$") {print $2}' "$stage/node-shasums.txt")
  [[ -n $archive ]] || fail 'Could not resolve the Node.js 24 archive.'
  name=${archive%.tar.gz}
  digest=$(awk -v archive="$archive" '$2 == archive {print $1}' "$stage/node-shasums.txt")
  [[ $digest =~ ^[0-9a-f]{64}$ ]] || fail 'Node.js checksum manifest is invalid.'
  local version=${name#node-}
  version=${version%-"$platform"}
  download "https://nodejs.org/dist/$version/$archive" -o "$stage/node.tar.gz"
  if command -v sha256sum >/dev/null; then
    actual=$(sha256sum <"$stage/node.tar.gz")
  else
    actual=$(shasum -a 256 <"$stage/node.tar.gz")
  fi
  [[ ${actual%% *} == "$digest" ]] || fail 'Node.js archive checksum failed. Rerun to retry.'
  tar -xzf "$stage/node.tar.gz" -C "$stage"
  [[ -x $stage/$name/bin/node && -x $stage/$name/bin/npm ]] || fail 'Node.js archive is incomplete.'
  PATH="$stage/$name/bin:$PATH" node_ready || fail 'The downloaded Node.js and npm cannot run on this host.'
  mv "$stage/$name" "$stage/node24"
  mv -n "$stage/node24" "$dev_root/" || [[ -d $node_dir ]]
  export PATH="$node_dir/bin:$PATH"
  node_ready || fail 'Node.js or npm is unavailable after installation.'
  expose_node_tools "$node_dir"
}

prepare_wac() (
  # Share the release installer's platform selection and SHA-256 pins.
  # shellcheck source=../install.sh
  source "$scripts_dir/../install.sh"
  if ! wac --version >/dev/null 2>&1; then
    [[ ! -e $user_bin/wac && ! -L $user_bin/wac ]] ||
      fail "The existing $user_bin/wac cannot run. Move it aside and rerun."
    echo "==> Preparing WAC $MN_WAC_VERSION"
    BIN_DIR=$user_bin
    mn_install_wac 3>&2
  fi
  wac --version || fail 'WAC is unavailable. Check the binary and rerun.'
)

echo '==> Checking host build dependencies'
prepare_native_tools
mkdir -p "$dev_root" "$user_bin"
dev_root=$(cd "$dev_root" && pwd -P)
stage=$(mktemp -d "$dev_root/.prepare.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT

prepare_rust
prepare_python
prepare_node
echo "✓ Node.js $(node --version), npm $(npm --version)"

prepare_wac
sdk=$("$scripts_dir/dev/prepare-dev-toolchain.sh")
echo "✓ WASI SDK: $sdk"
echo '✓ Developer host is ready.'
if [[ -x $dev_root/node24/bin/node ]] && ! PATH="$caller_path" node_ready; then
  printf "For Node.js and npm in this shell, run: export PATH=%q:\"\$PATH\"\n" "$dev_root/node24/bin"
fi
if [[ -x $user_bin/wac ]] && ! PATH="$caller_path" wac --version >/dev/null 2>&1; then
  printf "For WAC in this shell, run: export PATH=%q:\"\$PATH\"\n" "$user_bin"
fi
echo 'Next: run ./install_dev.sh from the mn-deploy checkout.'
