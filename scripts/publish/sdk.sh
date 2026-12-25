#!/usr/bin/env bash
# Publish one mn-sdk release as the GAR generic package mn-sdk: native host
# binaries for each platform, which include the Linux worker CLI. Every file has
# a .sha256 file; install.sh verifies both. The authoring wheel is published to
# the public agent-skills Python index (publish.sh python) and the motif catalog
# to its own generic package (publish.sh motifs).
set -euo pipefail
scripts=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=../release/common.sh
source "$scripts/release/common.sh"
version=""
project=${MN_GAR_PROJECT:-mirrorneuron-public-packages}
location=${MN_GAR_LOCATION:-us-central1}
repository=${MN_SDK_GAR_REPOSITORY:-mirrorneuron-binaries}
artifacts=""
output=""
apply=false
usage() {
  echo "Usage: scripts/publish/publish-component.sh sdk --version vX.Y.Z [--project P] [--location L] [--repository R] [--artifacts DIR | --output DIR] [--apply]"
  echo "Builds from the sibling mn-sdk checkout unless --artifacts names a built release."
  echo "--output DIR builds the release into DIR without uploading."
}
while [ "$#" -gt 0 ]; do
  case "$1" in
  --version | --project | --location | --repository | --artifacts | --output)
    if [[ $# -lt 2 || -z $2 ]]; then
      printf 'error: %s requires a value\n' "$1" >&2
      exit 2
    fi
    case "$1" in
    --version) version=$2 ;;
    --project) project=$2 ;;
    --location) location=$2 ;;
    --repository) repository=$2 ;;
    --artifacts) artifacts=$2 ;;
    --output) output=$2 ;;
    esac
    shift 2
    ;;
  --apply)
    apply=true
    shift
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  *)
    usage >&2
    exit 2
    ;;
  esac
done
version="v${version#v}"
"$scripts/release/client-artifacts.sh" tag "$version" >/dev/null
targets=(aarch64-apple-darwin x86_64-apple-darwin aarch64-unknown-linux-gnu x86_64-unknown-linux-gnu)
commands=(mn-sdk mn-runtime mn-native-sdk-grpc)
files=()
for target in "${targets[@]}"; do
  for command in "${commands[@]}"; do files+=("$command-$target"); done
done
for file in "${files[@]}"; do printf '%s\n' "$location/$project/$repository/mn-sdk@$version/$file"; done
[ "$apply" = true ] || [ -n "$output" ] || exit 0

workspace=${MN_SDK_SOURCE_ROOT:-$(cd "$scripts/../.." && pwd)}
sdk=$workspace/mn-sdk
stage=$(mktemp -d "${TMPDIR:-/tmp}/mn-sdk-publish.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT

build_release() {
  local out=$1 target command rust_version declared cache crates
  # A staged release source (git archive with its version files set) has no .git.
  if [ -e "$sdk/.git" ] && [ -n "$(git -C "$sdk" status --porcelain)" ]; then
    echo "Commit or stash changes in $sdk before publishing." >&2
    exit 1
  fi
  declared=$(sed -n 's/^version = "\(.*\)"$/\1/p' "$sdk/python/pyproject.toml" | head -n 1)
  [ "$declared" = "${version#v}" ] || {
    echo "mn-sdk/python declares $declared, not ${version#v}" >&2
    exit 1
  }
  declared=$(sed -n '/^\[workspace.package\]/,/^\[/ s/^version = "\(.*\)"$/\1/p' "$sdk/rust/Cargo.toml")
  [ "$declared" = "${version#v}" ] || {
    echo "mn-sdk/rust declares $declared, not ${version#v}" >&2
    exit 1
  }
  mkdir -p "$out"
  cache=$(release_build_cache sdk)
  crates=$(local_crate_options "$sdk/rust")
  for target in aarch64-apple-darwin x86_64-apple-darwin; do
    rustup target add "$target" >/dev/null
    # shellcheck disable=SC2086 # crates is a list of options.
    cargo clean --locked --release --manifest-path "$sdk/rust/Cargo.toml" --target "$target" \
      --target-dir "$cache" $crates
    cargo build --locked --release --manifest-path "$sdk/rust/Cargo.toml" --target "$target" \
      --target-dir "$cache" -p mn-sdk-cli -p mn-sdk-runtime --bins
    for command in "${commands[@]}"; do
      install -m 755 "$cache/$target/release/$command" "$out/$command-$target"
    done
  done
  # Linux hosts and workers share Core's Debian baseline, so one glibc floor
  # covers both. The x86_64 build cross-links from the arm64 container.
  rust_version=$(rustc --version | awk '{print $2}')
  # mn-sdk's membrane-host builds Membrane's native host from the sibling
  # checkout (../Membrane), so mount it where that relative path resolves.
  podman run --rm --platform linux/arm64 --security-opt label=disable \
    --volume "$sdk:/src:ro" --volume "$workspace/Membrane:/Membrane:ro" \
    --volume "$out:/output:rw" --volume mn-release-build:/cache --workdir /src/rust \
    --env CARGO_HOME=/cache/cargo --env CARGO_TARGET_DIR="/cache/sdk/$rust_version" \
    --env LOCAL_CRATES="$crates" \
    --env CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER=x86_64-linux-gnu-gcc \
    --env CC_x86_64_unknown_linux_gnu=x86_64-linux-gnu-gcc \
    --env CXX_x86_64_unknown_linux_gnu=x86_64-linux-gnu-g++ \
    "docker.io/library/rust:${rust_version}-bookworm" sh -ec '
      apt-get update -qq
      apt-get install -y -qq gcc-x86-64-linux-gnu g++-x86-64-linux-gnu libc6-dev-amd64-cross >/dev/null
      rustup target add x86_64-unknown-linux-gnu >/dev/null
      # DuckDB compiles C++ files that need over 1 GB each, so allow one job per 2 GB.
      CARGO_BUILD_JOBS=$(awk -v cpus="$(nproc)" "/^MemAvailable:/ {
        n = int(\$2 / 2097152); if (n < 1) n = 1; if (n > cpus) n = cpus; print n }" /proc/meminfo)
      export CARGO_BUILD_JOBS
      mkdir -p /cache/sdk
      find /cache/sdk -mindepth 1 -maxdepth 1 ! -path "$CARGO_TARGET_DIR" -exec rm -rf {} +
      for target in aarch64-unknown-linux-gnu x86_64-unknown-linux-gnu; do
        cargo clean --locked --release --target "$target" $LOCAL_CRATES
        cargo build --locked --release --target "$target" -p mn-sdk-cli -p mn-sdk-runtime --bins
        for command in mn-sdk mn-runtime mn-native-sdk-grpc; do
          install -m 755 "$CARGO_TARGET_DIR/$target/release/$command" "/output/$command-$target"
        done
      done'
  for file in "${files[@]}"; do (cd "$out" && sha256_file "$file" >"$file.sha256"); done
}

if [ -n "$output" ]; then
  build_release "$output"
  exit 0
fi
if [ -z "$artifacts" ]; then
  artifacts="$stage/release"
  build_release "$artifacts"
fi
# Validate the entire release before its first upload.
mkdir "$stage/upload"
for file in "${files[@]}"; do
  expected=$(awk 'NR==1 {print $1}' "$artifacts/$file.sha256")
  actual=$(sha256_file "$artifacts/$file")
  [[ "$expected" =~ ^[0-9a-f]{64}$ && "${actual%% *}" = "$expected" ]] || {
    echo "Invalid checksum for $file" >&2
    exit 1
  }
  cp "$artifacts/$file" "$artifacts/$file.sha256" "$stage/upload/"
done
host=$(rustc -vV | awk '$1 == "host:" {print $2}')
identity=$("$artifacts/mn-sdk-$host" --version)
[ "$identity" = "mn-sdk ${version#v}" ] || {
  echo "mn-sdk-$host reports '$identity', expected ${version#v}" >&2
  exit 1
}
if ! "$stage/upload/mn-runtime-$host" prepare --help | grep -q -- '--container-sdk'; then
  printf 'error: SDK %s does not support the Podman runtime. Build the SDK with container support before publishing.\n' "$version" >&2
  exit 1
fi
gcloud=${MN_GCLOUD_BIN:-gcloud}
"$gcloud" artifacts generic upload --project="$project" --location="$location" --repository="$repository" \
  --package=mn-sdk --version="$version" --source-directory="$stage/upload" --skip-existing
for path in "$stage/upload/"*; do
  url="https://artifactregistry.googleapis.com/download/v1/projects/$project/locations/$location/repositories/$repository/files/mn-sdk%3A$version%3A${path##*/}:download?alt=media"
  curl --proto '=https' --proto-redir '=https' --retry 3 --retry-all-errors -fsSL "$url" -o "$stage/download"
  cmp "$path" "$stage/download" || {
    echo "Published bytes differ for mn-sdk $version ${path##*/}" >&2
    exit 1
  }
done
