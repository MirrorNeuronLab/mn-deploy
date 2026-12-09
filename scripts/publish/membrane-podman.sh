#!/usr/bin/env bash
# Build the Membrane runtime image with Podman and publish it to the public
# Artifact Registry repository that the installers download from.
set -euo pipefail

scripts=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
deploy=$(cd "$scripts/.." && pwd -P)

# shellcheck source=../release/common.sh
source "$scripts/release/common.sh"
# shellcheck source=../release/artifact-registry.sh
source "$scripts/release/artifact-registry.sh"

usage() {
  cat <<'EOF'
Usage: scripts/publish/membrane-podman.sh [options]

Publish the Membrane image with Podman (Docker is not needed). Without --apply
or --build-only this only prints what would happen.

  --apply               Build, upload and verify anonymous download.
  --build-only          Build the image without uploading it.
  --version VERSION     Tag to publish. Default: the installer's pinned version.
  --platforms LIST      Default: linux/amd64,linux/arm64.
  --membrane-dir PATH   Membrane checkout. Default: ../Membrane.
  --no-latest           Do not move the latest tag.
  --force               Replace a version that is already published.
  -h, --help            Show this help.

Uploading requires `gcloud auth login`.
EOF
}

APPLY=N
BUILD_ONLY=N
FORCE=N
LATEST=Y
version=""
platforms=linux/amd64,linux/arm64
source_dir="${MN_MEMBRANE_DIR:-$deploy/../Membrane}"
GCLOUD_BIN="${MN_GCLOUD_BIN:-gcloud}"
location="${MN_GAR_LOCATION:-us-central1}"
project="${MN_GAR_PROJECT:-mirrorneuron-public-packages}"
registry="$location-docker.pkg.dev"
repository="$project/mirrorneuron-runtime/membrane-context-engine"
image="$registry/$repository"

while [ "$#" -gt 0 ]; do
  case "$1" in
  --apply) APPLY=Y ;;
  --build-only) BUILD_ONLY=Y ;;
  --force) FORCE=Y ;;
  --no-latest) LATEST=N ;;
  --version | --platforms | --membrane-dir)
    [ "$#" -gt 1 ] || die "$1 requires a value."
    case "$1" in
    --version) version=$2 ;;
    --platforms) platforms=$2 ;;
    --membrane-dir) source_dir=$2 ;;
    esac
    shift
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  *) die "Unknown option: $1" ;;
  esac
  shift
done
[ "$APPLY" = N ] || [ "$BUILD_ONLY" = N ] || die "Choose --apply or --build-only."

if [ -z "$version" ]; then
  version=$(sed -n 's/^MN_DEFAULT_MEMBRANE_CONTEXT_ENGINE_VERSION=.*:-\(v[0-9.]*\)}"$/\1/p' "$deploy/install.sh")
fi
version=$(package_version_tag "$version")
[[ "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Version must look like v1.4.0; got '$version'."
tags=("$version" "${version#v}")
if [ "$LATEST" = Y ]; then tags+=(latest); fi

log "Membrane image: $image"
log "  tags: ${tags[*]}"
log "  platforms: $platforms"
log "  source: $source_dir"
if [ "$APPLY" = N ] && [ "$BUILD_ONLY" = N ]; then
  log "Dry run only. Use --build-only to build, or --apply to build and publish."
  exit 0
fi

[ -f "$source_dir/Dockerfile" ] || die "Membrane Dockerfile was not found in $source_dir."
command_exists podman || die "podman was not found."
revision=$(git -C "$source_dir" rev-parse HEAD) || die "$source_dir must be a Git checkout."

# Read the public registry without credentials, as an installer would.
manifest_status() {
  curl --silent --show-error --max-time 30 --output "$2" --write-out '%{http_code}' \
    --header 'Accept: application/vnd.oci.image.index.v1+json' \
    --header 'Accept: application/vnd.docker.distribution.manifest.list.v2+json' \
    "https://$registry/v2/$repository/manifests/$1"
}

work=$(mktemp -d "${TMPDIR:-/tmp}/mn-membrane-publish.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
# A private auth file keeps credential helpers out of the build and removes the
# access token when this script exits.
authfile="$work/auth.json"
printf '{"auths":{}}\n' >"$authfile"

if [ "$APPLY" = Y ]; then
  # Fail before the long build when the upload could not happen.
  command_exists "$GCLOUD_BIN" || die "'$GCLOUD_BIN' was not found."
  command_exists curl || die "curl was not found."
  [ -z "$(git -C "$source_dir" status --porcelain)" ] ||
    die "Commit or stash the changes in $source_dir before publishing."
  check_gcloud_auth
  status=$(manifest_status "$version" "$work/existing.json")
  case "$status" in
  404) ;;
  200) [ "$FORCE" = Y ] || die "$version is already published. Use a new --version, or --force to replace it." ;;
  *) die "Could not check the registry (HTTP $status)." ;;
  esac
fi

local_manifest="localhost/membrane-context-engine-publish:$version"
# Podman appends to an existing manifest list, so start with a new one.
if podman manifest exists "$local_manifest"; then podman manifest rm "$local_manifest" >/dev/null; fi
podman build --authfile "$authfile" --target runtime --platform "$platforms" \
  --file "$scripts/release/membrane.Containerfile" \
  --manifest "$local_manifest" \
  --label "org.opencontainers.image.version=$version" \
  --label "org.opencontainers.image.revision=$revision" \
  "$source_dir"

if [ "$BUILD_ONLY" = Y ]; then
  log "Built $local_manifest. Nothing was uploaded."
  exit 0
fi

"$GCLOUD_BIN" auth print-access-token |
  podman login --authfile "$authfile" --username oauth2accesstoken --password-stdin "$registry"
for tag in "${tags[@]}"; do
  podman manifest push --authfile "$authfile" --all "$local_manifest" "docker://$image:$tag"
done

IFS=, read -r -a wanted <<<"$platforms"
for tag in "${tags[@]}"; do
  status=$(manifest_status "$tag" "$work/published.json")
  [ "$status" = 200 ] || die "$image:$tag is not publicly downloadable (HTTP $status)."
  for platform in "${wanted[@]}"; do
    grep -Eq "\"architecture\": *\"${platform#*/}\"" "$work/published.json" ||
      die "$image:$tag is missing $platform."
  done
done
log "Published and verified $image:$version."
