#!/usr/bin/env bash
# Publish the mn-motifs catalog as the GAR generic package mn-motifs:
# mn-motifs.tar.gz (index.json, graphs, components, commands, agents) and its
# .sha256. index.json pins every component digest; install.sh verifies it by
# opening the catalog with mn-sdk.
set -euo pipefail
scripts=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=../release/common.sh
source "$scripts/release/common.sh"
# shellcheck source=../release/generic-packages.sh
source "$scripts/release/generic-packages.sh"
version=""
project=${MN_GAR_PROJECT:-mirrorneuron-public-packages}
location=${MN_GAR_LOCATION:-us-central1}
repository=${MN_MOTIFS_GAR_REPOSITORY:-mirrorneuron-binaries}
output=""
artifacts=""
ref=""
apply=false
usage() {
  echo "Usage: scripts/publish/publish-component.sh motifs --version vX.Y.Z [--project P] [--location L] [--repository R] [--ref GIT_REF] [--output DIR | --artifacts DIR] [--apply]"
  echo "Archives the sibling mn-motifs checkout at tag vX.Y.Z, or at a clean HEAD when that tag does not exist."
  echo "--output DIR writes the release into DIR without uploading."
}
while [ "$#" -gt 0 ]; do
  case "$1" in
  --version | --project | --location | --repository | --output | --ref | --artifacts)
    if [[ $# -lt 2 || -z $2 ]]; then
      printf 'error: %s requires a value\n' "$1" >&2
      exit 2
    fi
    case "$1" in
    --version) version=$2 ;;
    --project) project=$2 ;;
    --location) location=$2 ;;
    --repository) repository=$2 ;;
    --output) output=$2 ;;
    --artifacts) artifacts=$2 ;;
    --ref) ref=$2 ;;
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
[ -z "$output" ] || [ -z "$artifacts" ] || {
  echo "--output and --artifacts are mutually exclusive" >&2
  exit 2
}
version="v${version#v}"
"$scripts/release/client-artifacts.sh" tag "$version" >/dev/null
printf '%s\n' "$location/$project/$repository/mn-motifs@$version/mn-motifs.tar.gz"
[ "$apply" = true ] || [ -n "$output" ] || exit 0

workspace=${MN_MOTIFS_SOURCE_ROOT:-$(cd "$scripts/../.." && pwd)}
motifs=$workspace/mn-motifs
stage=$(mktemp -d "${TMPDIR:-/tmp}/mn-motifs-publish.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
if [ -n "$artifacts" ]; then
  generic_upload_and_verify "$project" "$location" "$repository" mn-motifs "$version" "$artifacts"
  exit
fi
# Default: the release tag, else a clean HEAD. --ref pins another commit (update-only releases).
ref=${ref:-refs/tags/$version}
if [ "$ref" = "refs/tags/$version" ] && ! git -C "$motifs" rev-parse --verify --quiet "$ref^{commit}" >/dev/null; then
  [ -z "$(git -C "$motifs" status --porcelain)" ] || {
    echo "mn-motifs has no tag $version and uncommitted changes; commit or tag first." >&2
    exit 1
  }
  ref=HEAD
fi
out=${output:-$stage/release}
mkdir -p "$out"
out=$(cd "$out" && pwd)
git -C "$motifs" archive --format=tar.gz --output "$out/mn-motifs.tar.gz" "$ref"
tar -tzf "$out/mn-motifs.tar.gz" | grep -qx index.json || {
  echo "mn-motifs archive at $ref has no index.json" >&2
  exit 1
}
generic_write_checksums "$out" mn-motifs.tar.gz
[ -z "$output" ] || exit 0
generic_upload_and_verify "$project" "$location" "$repository" mn-motifs "$version" "$out"
