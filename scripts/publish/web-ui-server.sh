#!/usr/bin/env bash
# Publish the native web UI proxy as the GAR generic package mn-web-ui-server:
# mn-web-ui-server-<target> for each install.sh platform, each with a .sha256.
# It is versioned with mn-api, whose crate holds the binary.
set -euo pipefail
scripts=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=../release/common.sh
source "$scripts/release/common.sh"
# shellcheck source=../release/generic-packages.sh
source "$scripts/release/generic-packages.sh"
version=""
project=${MN_GAR_PROJECT:-mirrorneuron-public-packages}
location=${MN_GAR_LOCATION:-us-central1}
repository=${MN_CLIENT_GAR_REPOSITORY:-mirrorneuron-binaries}
artifacts=""
output=""
source_root=""
apply=false
usage() {
  echo "Usage: scripts/publish/publish-component.sh web-ui-server --version vX.Y.Z [--project P] [--location L] [--repository R] [--source-root DIR] [--artifacts DIR | --output DIR] [--apply]"
  echo "Builds mn-api (with its mn-client-support path dependency) at tag vX.Y.Z unless --artifacts names a built release."
  echo "--source-root DIR builds from extracted mn-api and mn-client-support trees in DIR instead (update-only releases)."
  echo "--output DIR builds the release into DIR without uploading."
}
while [ "$#" -gt 0 ]; do
  case "$1" in
  --version | --project | --location | --repository | --artifacts | --output | --source-root)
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
    --source-root) source_root=$2 ;;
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
for target in "${targets[@]}"; do
  printf '%s\n' "$location/$project/$repository/mn-web-ui-server@$version/mn-web-ui-server-$target"
done
[ "$apply" = true ] || [ -n "$output" ] || exit 0

workspace=${MN_CLIENT_SOURCE_ROOT:-$(cd "$scripts/../.." && pwd)}
stage=$(mktemp -d "${TMPDIR:-/tmp}/mn-web-ui-server-publish.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT

build_release() {
  local out=$1 target repo rust_version cache crates
  # mn-api builds against ../mn-client-support, so both come from the same tag.
  for repo in mn-api mn-client-support; do
    mkdir -p "$stage/source/$repo"
    if [ -n "$source_root" ]; then
      cp -R "$source_root/$repo/." "$stage/source/$repo/"
    else
      git -C "$workspace/$repo" archive "refs/tags/$version" | tar -x -C "$stage/source/$repo"
    fi
  done
  mkdir -p "$out"
  cache=$(release_build_cache web-ui-server)
  crates=$(local_crate_options "$stage/source/mn-api")
  for target in aarch64-apple-darwin x86_64-apple-darwin; do
    rustup target add "$target" >/dev/null
    # shellcheck disable=SC2086 # crates is a list of options.
    cargo clean --locked --release --manifest-path "$stage/source/mn-api/Cargo.toml" --target "$target" \
      --target-dir "$cache" $crates
    cargo build --locked --release --manifest-path "$stage/source/mn-api/Cargo.toml" --target "$target" \
      --target-dir "$cache" --bin mn-web-ui-server
    install -m 755 "$cache/$target/release/mn-web-ui-server" "$out/mn-web-ui-server-$target"
  done
  # Linux builds share Core's Debian baseline; x86_64 cross-links from the arm64 container.
  rust_version=$(rustc --version | awk '{print $2}')
  podman run --rm --platform linux/arm64 --security-opt label=disable \
    --volume "$stage/source:/src:ro" --volume "$out:/output:rw" \
    --volume mn-release-build:/cache --workdir /src/mn-api \
    --env CARGO_HOME=/cache/cargo --env CARGO_TARGET_DIR="/cache/web-ui-server/$rust_version" \
    --env LOCAL_CRATES="$crates" \
    --env CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER=x86_64-linux-gnu-gcc \
    --env CC_x86_64_unknown_linux_gnu=x86_64-linux-gnu-gcc \
    "docker.io/library/rust:${rust_version}-bookworm" sh -ec '
      apt-get update -qq
      apt-get install -y -qq gcc-x86-64-linux-gnu libc6-dev-amd64-cross >/dev/null
      rustup target add x86_64-unknown-linux-gnu >/dev/null
      mkdir -p /cache/web-ui-server
      find /cache/web-ui-server -mindepth 1 -maxdepth 1 ! -path "$CARGO_TARGET_DIR" -exec rm -rf {} +
      for target in aarch64-unknown-linux-gnu x86_64-unknown-linux-gnu; do
        cargo clean --locked --release --target "$target" $LOCAL_CRATES
        cargo build --locked --release --target "$target" --bin mn-web-ui-server
        install -m 755 "$CARGO_TARGET_DIR/$target/release/mn-web-ui-server" "/output/mn-web-ui-server-$target"
      done'
  for target in "${targets[@]}"; do generic_write_checksums "$out" "mn-web-ui-server-$target"; done
}

if [ -n "$output" ]; then
  mkdir -p "$output"
  build_release "$(cd "$output" && pwd)"
  exit 0
fi
if [ -z "$artifacts" ]; then
  artifacts="$stage/release"
  build_release "$artifacts"
fi
mkdir "$stage/upload"
for target in "${targets[@]}"; do
  cp "$artifacts/mn-web-ui-server-$target" "$artifacts/mn-web-ui-server-$target.sha256" "$stage/upload/"
done
generic_verify_dir "$stage/upload"
host=$(rustc -vV | awk '$1 == "host:" {print $2}')
"$stage/upload/mn-web-ui-server-$host" --version >/dev/null
generic_upload_and_verify "$project" "$location" "$repository" mn-web-ui-server "$version" "$stage/upload"
