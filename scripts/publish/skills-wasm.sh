#!/usr/bin/env bash
# Publish the mn-skills WIT components as the GAR generic package mn-skills-wasm:
# one <skill>.wasm per skill, each with a .sha256, plus components.json, the
# manifest that pins every component's name, type, version and sha256. The
# runtime resolves a skill component by the digest in that manifest.
set -euo pipefail
scripts=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=../release/common.sh
source "$scripts/release/common.sh"
# shellcheck source=../release/generic-packages.sh
source "$scripts/release/generic-packages.sh"
version=""
project=${MN_GAR_PROJECT:-mirrorneuron-public-packages}
location=${MN_GAR_LOCATION:-us-central1}
repository=${MN_SKILLS_WASM_GAR_REPOSITORY:-mirrorneuron-binaries}
artifacts=""
output=""
ref=""
apply=false
usage() {
  echo "Usage: scripts/publish/publish-component.sh skills-wasm --version vX.Y.Z [--project P] [--location L] [--repository R] [--ref GIT_REF] [--artifacts DIR | --output DIR] [--apply]"
  echo "Builds mn-skills/scripts/build_wit_skills.py from the sibling checkout at tag vX.Y.Z"
  echo "(or a clean HEAD when that tag does not exist) unless --artifacts names a built dist/wit."
  echo "--output DIR builds and stages the release into DIR without uploading."
}
while [ "$#" -gt 0 ]; do
  case "$1" in
  --version | --project | --location | --repository | --artifacts | --output | --ref)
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
version="v${version#v}"
"$scripts/release/client-artifacts.sh" tag "$version" >/dev/null
printf '%s\n' "$location/$project/$repository/mn-skills-wasm@$version/components.json"
[ "$apply" = true ] || [ -n "$output" ] || exit 0

workspace=${MN_SKILLS_SOURCE_ROOT:-$(cd "$scripts/../.." && pwd)}
skills=$workspace/mn-skills
python=${MN_SKILLS_PYTHON:-python3.12}
stage=$(mktemp -d "${TMPDIR:-/tmp}/mn-skills-wasm-publish.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT

if [ -z "$artifacts" ]; then
  # Default: the release tag, else a clean HEAD. --ref pins another commit (update-only releases).
  ref=${ref:-refs/tags/$version}
  if [ "$ref" = "refs/tags/$version" ] && ! git -C "$skills" rev-parse --verify --quiet "$ref^{commit}" >/dev/null; then
    [ -z "$(git -C "$skills" status --porcelain)" ] || {
      echo "mn-skills has no tag $version and uncommitted changes; commit or tag first." >&2
      exit 1
    }
    ref=HEAD
  fi
  mkdir -p "$stage/source"
  git -C "$skills" archive "$ref" | tar -x -C "$stage/source"
  artifacts="$stage/build"
  # Python skills bundle their pinned packages, so build in a venv with
  # requirements-wit.txt installed, as mn-skills CI does.
  build_python=$python
  componentize="componentize-py"
  if [ -f "$stage/source/requirements-wit.txt" ]; then
    "$python" -m venv "$stage/venv"
    "$stage/venv/bin/python" -m pip install --quiet -r "$stage/source/requirements-wit.txt"
    build_python="$stage/venv/bin/python"
    componentize="$stage/venv/bin/componentize-py"
  fi
  # Reuse the checkout's Cargo target directory so repeat releases stay incremental.
  (cd "$stage/source" && "$build_python" scripts/build_wit_skills.py --output "$artifacts" \
    --target-dir "${MN_SKILLS_TARGET_DIR:-$skills/target}" --componentize-py "$componentize")
fi

# Stage exactly the files the manifest names, checking each digest and the
# WebAssembly component header before anything is uploaded.
out=${output:-$stage/upload}
mkdir -p "$out"
out=$(cd "$out" && pwd)
"$python" - "$artifacts" "$out" <<'PY'
import hashlib, json, shutil, sys
from pathlib import Path

source, out = Path(sys.argv[1]), Path(sys.argv[2])
entries = json.loads((source / "components.json").read_text())
if not isinstance(entries, list) or not entries:
    sys.exit("components.json must be a non-empty list")
names = set()
for entry in entries:
    name = entry["name"]
    if name in names or "/" in name:
        sys.exit(f"Invalid or duplicate component name: {name}")
    names.add(name)
    data = (source / f"{name}.wasm").read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if digest != entry["sha256"]:
        sys.exit(f"{name}.wasm sha256 {digest} does not match components.json")
    if data[:8] != b"\0asm\x0d\x00\x01\x00":
        sys.exit(f"{name}.wasm is not a WebAssembly component")
    shutil.copyfile(source / f"{name}.wasm", out / f"{name}.wasm")
shutil.copyfile(source / "components.json", out / "components.json")
print(f"Staged {len(entries)} skill components.")
PY
(
  cd "$out"
  files=()
  for path in *.wasm components.json; do files+=("$path"); done
  generic_write_checksums "$out" "${files[@]}"
)
[ -z "$output" ] || exit 0
generic_upload_and_verify "$project" "$location" "$repository" mn-skills-wasm "$version" "$out"
