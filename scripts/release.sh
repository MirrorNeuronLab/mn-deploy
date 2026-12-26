#!/usr/bin/env bash

# Release every tagged MirrorNeuron component from a clean workspace.
# Run from mn-deploy or the workspace root, for example:
#   mn-deploy/scripts/release.sh all --plan             # read-only preview (default)
#   mn-deploy/scripts/release.sh all -v 1.2.30 --apply  # publish

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
WORKSPACE_ROOT="$(cd "${DEPLOY_DIR}/.." && pwd)"
VERSION=""
TAG=""
PROJECT="mirrorneuron-public-packages"
LOCATION="us-central1"
PYTHON_REPOSITORY="agent-skills"
NPM_REPOSITORY="mirrorneuron-npm"
PUBLISH_PYTHON=""
RESUME_FROM=""
RESUME_REQUESTED="N"
CURRENT_PHASE=""
PLAN="Y"
APPLY_SEEN="N"
PLAN_SEEN="N"
PUBLISH_SCRIPTS="N"
PUBLISH_CLIENTS_TO_IOS="N"

REPOSITORIES=(
  mn-api
  mn-cli
  mn-web-ui
  mn-deploy
  mn-client-support
  mn-docs
  mn-motifs
  mn-sdk
  mn-skills
  MirrorNeuron
  Membrane
  Synapse
)

usage() {
  cat <<'EOF'
Usage: scripts/release.sh all [-v MAJOR.MINOR.PATCH] [--plan | --apply] [--publish-scripts] [--publish-clients-to-ios] [--resume-from PHASE]

Preview or publish the complete multi-repository release. The preview uses local
tags and committed sources; publishing verifies artifacts before pushing tags.

Options:
  -v, --version VERSION  Set the aggregate MAJOR.MINOR.PATCH version.
      --auto             Choose the next patch if source changed (default).
      --plan             Preview without writes or publishing (default).
      --apply            Publish the release.
      --publish-scripts  Publish install.sh, uninstall.sh, install.ps1 and uninstall.ps1 to the public website
                         after release (requires --apply).
      --publish-clients-to-ios  Copy the three released client Wasms into the local iOS app (requires --apply).
      --resume-from PHASE  Resume a prepared release; requires -v and --apply.
  -h, --help             Show this help.

Examples:
  scripts/release.sh all --plan
  scripts/release.sh all -v 1.2.30 --apply
  scripts/release.sh all --apply --publish-scripts
  scripts/release.sh all --apply --publish-clients-to-ios
  scripts/release.sh all -v 1.2.30 --apply --resume-from web-ui

Phases: prepare, computer-use, python, clients, sdk, motifs, skills-wasm,
web-ui, membrane, core, tags, finalize, publish-scripts, publish-clients-to-ios.

See HOW_TO_RELEASE.md for prerequisites, artifacts, and recovery instructions.
EOF
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "Required command was not found: $1"
}

prepare_python_publish_environment() {
  local publish_venv="${MN_GAR_PUBLISH_VENV:-${DEPLOY_DIR}/.venv-gar-publish}"

  if [[ -n "${MN_PUBLISH_PYTHON:-}" ]]; then
    PUBLISH_PYTHON="$MN_PUBLISH_PYTHON"
  else
    require_command uv
    PUBLISH_PYTHON="${publish_venv}/bin/python"
    if [[ ! -x "$PUBLISH_PYTHON" ]] ||
      ! "$PUBLISH_PYTHON" -c 'import sys; assert sys.version_info[:2] == (3, 12)' >/dev/null 2>&1; then
      printf 'Preparing Python publishing environment with uv: %s\n' "$publish_venv"
      uv venv --python 3.12 "$publish_venv" --clear
    fi
    if ! "$PUBLISH_PYTHON" -c 'import build, packaging, tomllib, twine' >/dev/null 2>&1; then
      printf 'Installing Python publishing dependencies with uv.\n'
      uv pip install --python "$PUBLISH_PYTHON" --upgrade \
        build \
        packaging \
        twine \
        keyring \
        keyrings.google-artifactregistry-auth
    fi
  fi

  command -v "$PUBLISH_PYTHON" >/dev/null 2>&1 ||
    die "Python publishing command was not found: ${PUBLISH_PYTHON}."
  if ! "$PUBLISH_PYTHON" -c 'import sys; assert sys.version_info[:2] == (3, 12); import build, packaging, tomllib, twine' >/dev/null 2>&1; then
    die "Python publishing requires Python 3.12 with build, packaging, and twine: ${PUBLISH_PYTHON}."
  fi
}

select_python_plan_environment() {
  PUBLISH_PYTHON="${MN_PUBLISH_PYTHON:-${MN_GAR_PUBLISH_VENV:-${DEPLOY_DIR}/.venv-gar-publish}/bin/python}"
  if ! command -v "$PUBLISH_PYTHON" >/dev/null 2>&1; then
    PUBLISH_PYTHON="${MN_PUBLISH_PYTHON:-python3}"
  fi
  if ! command -v "$PUBLISH_PYTHON" >/dev/null 2>&1 ||
    ! "$PUBLISH_PYTHON" -c 'import sys; assert sys.version_info[:2] == (3, 12); import packaging, tomllib' >/dev/null 2>&1; then
    die "Release preview requires Python 3.12 with packaging. Set MN_PUBLISH_PYTHON to a suitable interpreter; --plan does not install dependencies."
  fi
}

validate_version() {
  [[ "$1" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    die "Version must be MAJOR.MINOR.PATCH, got '$1'."
}

set_installer_default_version() {
  local setting="$1"
  local tag="$2"
  local expected

  # Perl syntax and the generated shell expression must remain literal.
  # shellcheck disable=SC2016
  env MN_RELEASE_SETTING="$setting" MN_RELEASE_TAG="$tag" perl -0pi -e \
    's~^(\Q$ENV{MN_RELEASE_SETTING}\E="\$\{\Q$ENV{MN_RELEASE_SETTING}\E:-)[^}]+(\}")~$1$ENV{MN_RELEASE_TAG}$2~m' \
    "${DEPLOY_DIR}/install.sh"
  # This is a literal shell default expression for grep, not an expansion.
  # shellcheck disable=SC2016
  printf -v expected '%s="${%s:-%s}"' "$setting" "$setting" "$tag"
  grep -Fq "$expected" "${DEPLOY_DIR}/install.sh" ||
    die "Could not set ${setting} to ${tag} in install.sh."
}

prepare_install_support_snapshot() {
  local support_dir="${DEPLOY_DIR}/install_support/${TAG}"

  if [[ ! -d "$support_dir" ]]; then
    "${SCRIPT_DIR}/save_install_support.sh" --version "$TAG"
    return
  fi

  if [[ ! -f "${support_dir}/docker-compose.yml" ]] ||
    [[ ! -f "${support_dir}/package-index/python-packages.toml" ]] ||
    ! cmp -s "${DEPLOY_DIR}/docker-compose.yml" "${support_dir}/docker-compose.yml" ||
    ! cmp -s \
      "${DEPLOY_DIR}/package-index/python-packages.toml" \
      "${support_dir}/package-index/python-packages.toml"; then
    die "Existing install support snapshot ${support_dir} does not match the prepared release metadata; refusing to overwrite an immutable snapshot."
  fi

  printf 'Reusing matching install support snapshot: %s\n' "$support_dir"
}

commit_and_push_if_changed() {
  local repo="$1"
  local message="$2"
  shift 2

  if [[ -n "$(git -C "${WORKSPACE_ROOT}/${repo}" status --porcelain -- "$@")" ]]; then
    git -C "${WORKSPACE_ROOT}/${repo}" add -- "$@"
    git -C "${WORKSPACE_ROOT}/${repo}" commit -m "$message"
  fi
  git -C "${WORKSPACE_ROOT}/${repo}" push origin main
}

commit_if_changed() {
  local repo="$1" message="$2"
  shift 2
  if [[ -n "$(git -C "${WORKSPACE_ROOT}/${repo}" status --porcelain -- "$@")" ]]; then
    git -C "${WORKSPACE_ROOT}/${repo}" add -- "$@"
    git -C "${WORKSPACE_ROOT}/${repo}" commit -m "$message" --only -- "$@"
  fi
}

phase_rank() {
  case "$1" in
  prepare) printf '0' ;;
  computer-use) printf '1' ;;
  python) printf '2' ;;
  clients) printf '3' ;;
  sdk) printf '4' ;;
  motifs) printf '5' ;;
  skills-wasm) printf '6' ;;
  web-ui) printf '7' ;;
  membrane) printf '8' ;;
  core) printf '9' ;;
  tags) printf '10' ;;
  finalize) printf '11' ;;
  publish-scripts) printf '12' ;;
  publish-clients-to-ios) printf '13' ;;
  *) die "Unknown release phase: $1" ;;
  esac
}

should_run_phase() {
  [[ "$(phase_rank "$1")" -ge "$(phase_rank "$RESUME_FROM")" ]]
}

report_resume_command() {
  local status=$?
  local publish_option=""
  if [[ "$PUBLISH_SCRIPTS" == Y ]]; then publish_option=" --publish-scripts"; fi
  if [[ "$PUBLISH_CLIENTS_TO_IOS" == Y ]]; then publish_option+=" --publish-clients-to-ios"; fi
  if [[ "$status" -eq 65 && "$CURRENT_PHASE" == "python" ]]; then
    printf 'Next: prepare a new aggregate version with %s all --plan, then release it without --resume-from.\n' "$0" >&2
    return
  fi
  if [[ "$status" -ne 0 && -n "$CURRENT_PHASE" ]]; then
    # Tags are created only after the preparation gate and metadata commits.
    # Tooling can advance in mn-deploy after preparation, so retrying prepare
    # would reject its already-existing tag instead of resuming the release.
    if [[ "$CURRENT_PHASE" == prepare && -n "$TAG" ]]; then
      local repo prepared=Y path
      for repo in "${REPOSITORIES[@]}"; do
        path="${WORKSPACE_ROOT}/${repo}"
        if ! git -C "$path" rev-parse --verify --quiet "refs/tags/${TAG}^{commit}" >/dev/null; then
          prepared=N
          break
        fi
        if [[ "$repo" == mn-deploy ]]; then
          git -C "$path" diff --quiet "$TAG" HEAD -- install.sh docker-compose.yml \
            package-index "install_support/${TAG}" || prepared=N
        elif [[ "$(git -C "$path" rev-list -n 1 "$TAG")" != "$(git -C "$path" rev-parse HEAD)" ]]; then
          prepared=N
        fi
      done
      if [[ "$prepared" == Y ]]; then
        printf 'Next: the release is already prepared; run: %s all -v %s --apply --resume-from computer-use%s\n' \
          "$0" "$VERSION" "$publish_option" >&2
        return
      fi
    fi
    printf 'Next: fix the error, then run: %s all -v %s --apply --resume-from %s%s\n' \
      "$0" "$VERSION" "$CURRENT_PHASE" "$publish_option" >&2
  fi
}
trap report_resume_command EXIT

check_workspace() {
  local repo path
  if [[ -d "${WORKSPACE_ROOT}/otterdesk-blueprints/.git" ]]; then
    [[ -z "$(git -C "${WORKSPACE_ROOT}/otterdesk-blueprints" status --porcelain)" ]] ||
      die "Uncommitted changes in otterdesk-blueprints."
  fi

  for repo in "${REPOSITORIES[@]}"; do
    path="${WORKSPACE_ROOT}/${repo}"
    [[ -d "${path}/.git" ]] || die "Release checkout is missing: ${path}"
    [[ -z "$(git -C "$path" status --porcelain)" ]] ||
      die "Uncommitted changes in ${repo}."
    [[ "$(git -C "$path" branch --show-current)" == "main" ]] ||
      die "${repo} is not on main."
    git -C "$path" fetch --quiet origin main --tags
    if [[ "$(git -C "$path" rev-parse main)" != "$(git -C "$path" rev-parse origin/main)" ]]; then
      if [[ "$RESUME_REQUESTED" != Y ]] || ! git -C "$path" merge-base --is-ancestor origin/main main; then
        die "${repo}/main is not synchronized with origin/main."
      fi
    fi
    if git -C "$path" ls-remote --exit-code --tags origin "refs/tags/${TAG}" >/dev/null 2>&1; then
      die "${repo} already contains remote tag ${TAG}; tags are immutable release inputs."
    fi
    if git -C "$path" rev-parse --verify --quiet "refs/tags/${TAG}" >/dev/null; then
      [[ "$(git -C "$path" rev-list -n 1 "$TAG")" == "$(git -C "$path" rev-parse HEAD)" ]] ||
        die "${repo} has local ${TAG} on a different commit."
    fi
  done

  return 0
}

check_resume_workspace() {
  local repo path

  for repo in "${REPOSITORIES[@]}"; do
    path="${WORKSPACE_ROOT}/${repo}"
    [[ -d "${path}/.git" ]] || die "Release checkout is missing: ${path}"
    [[ -z "$(git -C "$path" status --porcelain)" ]] ||
      die "Uncommitted changes in ${repo}."
    [[ "$(git -C "$path" branch --show-current)" == "main" ]] ||
      die "${repo} is not on main."
    git -C "$path" fetch --quiet origin main --tags
    git -C "$path" merge-base --is-ancestor origin/main main ||
      die "${repo}/main diverged from origin/main; reconcile before resuming."
    git -C "$path" rev-parse --verify --quiet "refs/tags/${TAG}^{commit}" >/dev/null ||
      die "${repo} is missing release tag ${TAG}; resume from prepare."
    if [[ "$repo" == "mn-deploy" ]]; then
      # Tooling fixes may be needed to recover a release. Its artifact inputs
      # and immutable support contract must still match the prepared tag.
      git -C "$path" diff --quiet "$TAG" HEAD -- install.sh docker-compose.yml \
        package-index "install_support/${TAG}" ||
        die "Release metadata changed since ${TAG}; restore the prepared release inputs before resuming."
    else
      [[ "$(git -C "$path" rev-list -n 1 "$TAG")" == "$(git -C "$path" rev-parse HEAD)" ]] ||
        die "${repo} advanced after ${TAG}; publishing must resume from the prepared source."
    fi
  done
}

prepare_release_metadata() {
  local index_file="${DEPLOY_DIR}/package-index/python-packages.toml"
  local pyproject metadata_output

  # The aggregate tag identifies a release set, not every distribution version.
  # Solve dependencies before changing installer/Compose pins or freezing them.
  "$PUBLISH_PYTHON" \
    "${DEPLOY_DIR}/scripts/lib/python-package-index.py" \
    "$index_file" "$WORKSPACE_ROOT" "$VERSION" --independent \
    --baseline "$MN_RELEASE_BASELINE" >/dev/null

  "$PUBLISH_PYTHON" "${DEPLOY_DIR}/scripts/lib/release-contract.py" pin-compose-web-ui \
    "${DEPLOY_DIR}/docker-compose.yml" "$VERSION"
  update_installer_pins
  prepare_install_support_snapshot

  commit_if_changed \
    mn-deploy \
    "Prepare ${TAG} package index and installer support" \
    install.sh package-index/python-packages.toml docker-compose.yml "install_support/${TAG}"
  local repo
  for repo in "${REPOSITORIES[@]}"; do
    metadata_output="$(
      "$PUBLISH_PYTHON" - "$index_file" "$repo" <<'PYTHON'
import sys, tomllib
from pathlib import PurePosixPath
for package in tomllib.loads(open(sys.argv[1]).read())["packages"]:
    parts = PurePosixPath(package["path"]).parts
    if parts[0] == sys.argv[2]:
        print(str(PurePosixPath(*parts[1:]) / "pyproject.toml"))
        if package["name"] == "mn-sdk":
            print("rust/Cargo.toml")
            print("rust/Cargo.lock")
PYTHON
    )" || die "Could not read package metadata paths for ${repo}."
    [[ -n "$metadata_output" ]] || continue
    local metadata_paths=()
    while IFS= read -r pyproject; do
      metadata_paths+=("$pyproject")
    done <<<"$metadata_output"
    commit_if_changed "$repo" "Prepare ${TAG} package metadata" "${metadata_paths[@]}"
  done
}

create_release_tags() {
  local repo path

  for repo in "${REPOSITORIES[@]}"; do
    path="${WORKSPACE_ROOT}/${repo}"
    if ! git -C "$path" rev-parse --verify --quiet "refs/tags/${TAG}" >/dev/null; then
      git -C "$path" tag -a "$TAG" -m "Release ${TAG}"
    fi
  done
}

push_release_tags() {
  local repo

  for repo in "${REPOSITORIES[@]}"; do
    git -C "${WORKSPACE_ROOT}/${repo}" push --atomic origin main "refs/tags/${TAG}"
  done
}

publish_and_verify_gar() {
  local image tags_file core_image core_tags_file
  local membrane_worktree_root membrane_dir

  if should_run_phase computer-use; then
    CURRENT_PHASE="computer-use"
    "$PUBLISH_PYTHON" "${SCRIPT_DIR}/lib/publish-computer-use-app.py" \
      --skills-dir "${WORKSPACE_ROOT}/mn-skills" --project "$PROJECT" --location "$LOCATION" --apply
  fi

  if should_run_phase python; then
    CURRENT_PHASE="python"
    "${SCRIPT_DIR}/publish/publish-component.sh" python \
      --python "$PUBLISH_PYTHON" \
      --project "$PROJECT" \
      --location "$LOCATION" \
      --repository "$PYTHON_REPOSITORY" \
      --apply
  fi

  if should_run_phase clients; then
    CURRENT_PHASE="clients"
    "${SCRIPT_DIR}/publish/publish-component.sh" clients --version "$TAG" --project "$PROJECT" --location "$LOCATION" --from-tag --apply
    publish_generic_component web-ui-server "$TAG"
  fi

  if should_run_phase sdk; then
    CURRENT_PHASE="sdk"
    # mn-sdk keeps its own version line; publish its binaries only when that version is new.
    sdk_tag="v$(sed -n 's/^version = "\(.*\)"$/\1/p' "${WORKSPACE_ROOT}/mn-sdk/python/pyproject.toml" | head -n 1)"
    publish_generic_component sdk "$sdk_tag"
  fi

  if should_run_phase motifs; then
    CURRENT_PHASE="motifs"
    publish_generic_component motifs "$TAG"
  fi

  if should_run_phase skills-wasm; then
    CURRENT_PHASE="skills-wasm"
    publish_generic_component skills-wasm "$TAG"
  fi

  if should_run_phase web-ui; then
    CURRENT_PHASE="web-ui"
    "${SCRIPT_DIR}/publish/publish-component.sh" web-ui \
      --version "$VERSION" \
      --project "$PROJECT" \
      --location "$LOCATION" \
      --repository "$NPM_REPOSITORY" \
      --apply
  fi

  if should_run_phase membrane; then
    CURRENT_PHASE="membrane"
    image="${LOCATION}-docker.pkg.dev/${PROJECT}/mirrorneuron-runtime/membrane-context-engine"
    tags_file="$(mktemp "${TMPDIR:-/tmp}/mn-membrane-tags.XXXXXX")"
    gcloud artifacts docker tags list "$image" --format='value(tag)' >"$tags_file"

    if ! grep -qx "$VERSION" "$tags_file" ||
      ! grep -qx "$TAG" "$tags_file" ||
      ! grep -qx latest "$tags_file"; then
      membrane_worktree_root="$(mktemp -d "${TMPDIR:-/tmp}/mn-membrane-release.XXXXXX")"
      membrane_dir="${membrane_worktree_root}/source"
      (
        trap 'git -C "${WORKSPACE_ROOT}/Membrane" worktree remove --force "$membrane_dir" >/dev/null 2>&1 || true; rm -rf "$membrane_worktree_root"' EXIT
        git -C "${WORKSPACE_ROOT}/Membrane" worktree add \
          --detach "$membrane_dir" "refs/tags/${TAG}" >/dev/null
        "${SCRIPT_DIR}/publish/publish-component.sh" membrane \
          --apply \
          --version "$TAG" \
          --membrane-dir "$membrane_dir" \
          --skip-binary
      )
      gcloud artifacts docker tags list "$image" --format='value(tag)' >"$tags_file"
    fi

    grep -qx "$VERSION" "$tags_file" || die "Membrane Docker tag ${VERSION} was not published."
    grep -qx "$TAG" "$tags_file" || die "Membrane Docker tag ${TAG} was not published."
    grep -qx latest "$tags_file" || die "Membrane Docker latest tag was not published."
    rm -f "$tags_file"
  fi

  if should_run_phase core; then
    CURRENT_PHASE="core"
    core_image="${LOCATION}-docker.pkg.dev/${PROJECT}/mirrorneuron-runtime/mirror-neuron-core"
    core_tags_file="$(mktemp "${TMPDIR:-/tmp}/mn-core-tags.XXXXXX")"
    gcloud artifacts docker tags list "$core_image" --format='value(tag)' >"$core_tags_file"

    if ! grep -qx "$VERSION" "$core_tags_file" ||
      ! grep -qx "$TAG" "$core_tags_file" ||
      ! grep -qx latest "$core_tags_file"; then
      "${SCRIPT_DIR}/publish/publish-component.sh" core \
        --apply \
        --version "$TAG" \
        --project "$PROJECT" \
        --location "$LOCATION"
      gcloud artifacts docker tags list "$core_image" --format='value(tag)' >"$core_tags_file"
    fi

    grep -qx "$VERSION" "$core_tags_file" || die "Core Docker tag ${VERSION} was not published."
    grep -qx "$TAG" "$core_tags_file" || die "Core Docker tag ${TAG} was not published."
    grep -qx latest "$core_tags_file" || die "Core Docker latest tag was not published."
    rm -f "$core_tags_file"
  fi
}

update_installer_pins() {
  local setting
  for setting in MN_DEFAULT_CORE_VERSION MN_DEFAULT_WEB_UI_VERSION MN_DEFAULT_WEB_UI_SERVER_VERSION MN_DEFAULT_CLIENT_VERSION MN_DEFAULT_CLI_VERSION MN_DEFAULT_API_VERSION \
    MN_DEFAULT_AGENT_PACKAGE_INDEX_VERSION MN_DEFAULT_MEMBRANE_CONTEXT_ENGINE_VERSION \
    MN_DEFAULT_MOTIFS_VERSION MN_DEFAULT_SKILLS_WASM_VERSION \
    MN_DEFAULT_INSTALL_VERSION MN_DEFAULT_INSTALL_SUPPORT_VERSION; do
    set_installer_default_version "$setting" "$TAG"
  done
  # mn-sdk is versioned by its own project, not by the aggregate tag.
  local sdk_project="${WORKSPACE_ROOT}/mn-sdk/python/pyproject.toml" sdk_version
  if [[ -f "$sdk_project" ]]; then
    sdk_version="$(sed -n 's/^version = "\(.*\)"$/\1/p' "$sdk_project" | head -n 1)"
    [[ -n "$sdk_version" ]] || die "Cannot read the mn-sdk version from ${sdk_project}."
    set_installer_default_version MN_DEFAULT_SDK_VERSION "v${sdk_version}"
  fi
}

# Retain the original build bytes across an interrupted multi-file upload.
publish_generic_component() (
  local kind="$1" version="$2" cache
  generic_build=""
  if "$PUBLISH_PYTHON" "$SCRIPT_DIR/lib/verify-generic-release.py" "$kind" "$version" --project "$PROJECT" --location "$LOCATION"; then
    return
  fi
  cache="$DEPLOY_DIR/dist/generic-releases/$kind/$version"
  mkdir -p "$(dirname "$cache")"
  if [[ ! -d "$cache" ]]; then
    generic_build="$(mktemp -d "$(dirname "$cache")/.build.XXXXXXXX")"
    trap 'rm -rf "$generic_build"' EXIT
    "$SCRIPT_DIR/publish/publish-component.sh" "$kind" --version "$version" --output "$generic_build/artifacts"
    mv "$generic_build/artifacts" "$cache"
  fi
  "$SCRIPT_DIR/publish/publish-component.sh" "$kind" --version "$version" --project "$PROJECT" --location "$LOCATION" --artifacts "$cache" --apply
  "$PUBLISH_PYTHON" "$SCRIPT_DIR/lib/verify-generic-release.py" "$kind" "$version" --project "$PROJECT" --location "$LOCATION"
)

update_post_release_pins() {
  if ! grep -Fq "## ${TAG} " "${DEPLOY_DIR}/released.md"; then
    cat >>"${DEPLOY_DIR}/released.md" <<EOF

## ${TAG} -- $(date +%F)

- GAR generic: mn-cli, mn-api and mn-client-support Wasm components and the
  mn-web-ui-server proxy at ${TAG}; mn-motifs and mn-skills-wasm at ${TAG};
  mn-sdk native binaries at the mn-sdk version in install.sh.
- GAR npm: mirrorneuron-web-ui@${VERSION} in ${NPM_REPOSITORY}.
- GAR Python: all packages in package-index/python-packages.toml.
- GAR generic: signed, notarized mirrorneuron-pc-use for macOS arm64 and x86_64;
  immutable native-source versions in mirrorneuron-binaries/mn-computer-use.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  ${TAG}, ${VERSION}, and latest (pointing to this release at confirmation).
- GitHub tag: ${TAG} across the release repositories.
EOF
  fi

  commit_and_push_if_changed \
    mn-deploy \
    "Document ${TAG} release" \
    install.sh released.md

  if [[ -d "${WORKSPACE_ROOT}/otterdesk-blueprints/.git" ]]; then
    [[ -z "$(git -C "${WORKSPACE_ROOT}/otterdesk-blueprints" status --porcelain)" ]] ||
      die "Blueprint checkout changed during release; commit or stash before finalizing."
    [[ "$(git -C "${WORKSPACE_ROOT}/otterdesk-blueprints" branch --show-current)" == "main" ]] ||
      die "otterdesk-blueprints is not on main."
    git -C "${WORKSPACE_ROOT}/otterdesk-blueprints" fetch --quiet origin main
    [[ "$(git -C "${WORKSPACE_ROOT}/otterdesk-blueprints" rev-parse HEAD)" == "$(git -C "${WORKSPACE_ROOT}/otterdesk-blueprints" rev-parse origin/main)" ]] ||
      die "otterdesk-blueprints is not synchronized with origin/main."
    "$PUBLISH_PYTHON" "${DEPLOY_DIR}/scripts/lib/release-contract.py" blueprints \
      "${DEPLOY_DIR}/package-index/python-packages.toml" "${WORKSPACE_ROOT}/otterdesk-blueprints"
    commit_and_push_if_changed otterdesk-blueprints "Pin blueprint dependencies for ${TAG}" .
  fi
}

release_usage() {
  cat <<'EOF'
Usage: scripts/release.sh COMMAND [OPTIONS]

Commands:
  all            Preview or publish the complete tagged release.
  changed        Preview or publish only changed components.
  check-runtime  Run release checks; --two-runtimes runs acceptance checks.

Examples:
  scripts/release.sh all --plan
  scripts/release.sh all --apply
  scripts/release.sh all --apply --publish-scripts
  scripts/release.sh all --apply --publish-clients-to-ios
  scripts/release.sh changed --plan
  scripts/release.sh changed --apply --only python web-ui
  scripts/release.sh changed --apply --publish-scripts
  scripts/release.sh changed --apply --publish-clients-to-ios
  scripts/release.sh check-runtime --two-runtimes

Both release commands default to a read-only plan; --apply publishes.
The --publish-scripts option publishes the installers with all or changed --apply.
The --publish-clients-to-ios option copies released client Wasms to the local iOS app.
Run scripts/release.sh COMMAND --help for command-specific options.
See HOW_TO_RELEASE.md for the full release guide.
EOF
}

case "${1:-}" in
all) shift ;;
changed)
  # Update-only release: publish just the components whose sources changed,
  # each at its next patch version (--plan by default, --apply publishes).
  shift
  # shellcheck source=release/common.sh
  source "$SCRIPT_DIR/release/common.sh"
  export PYTHONDONTWRITEBYTECODE=1
  python=$(release_python "$DEPLOY_DIR" python3.12)
  exec "$python" "$SCRIPT_DIR/lib/release-changed-components.py" "$@"
  ;;
check-runtime)
  shift
  exec bash "$SCRIPT_DIR/release/check-runtime.sh" "$@"
  ;;
"" | -h | --help)
  release_usage
  exit 0
  ;;
*)
  printf 'error: unknown release command %s\n' "$1" >&2
  release_usage >&2
  exit 2
  ;;
esac

while [[ "$#" -gt 0 ]]; do
  case "$1" in
  -v | --version)
    shift
    [[ "$#" -gt 0 ]] || die "--version requires a value."
    VERSION="$1"
    ;;
  --resume-from)
    shift
    [[ "$#" -gt 0 ]] || die "--resume-from requires a phase."
    RESUME_FROM="$1"
    RESUME_REQUESTED=Y
    ;;
  --resume-from=*) RESUME_FROM="${1#*=}" RESUME_REQUESTED=Y ;;
  --auto) VERSION="" ;;
  --plan) PLAN="Y" PLAN_SEEN="Y" ;;
  --apply) PLAN="N" APPLY_SEEN="Y" ;;
  --publish-scripts) PUBLISH_SCRIPTS="Y" ;;
  --publish-clients-to-ios) PUBLISH_CLIENTS_TO_IOS="Y" ;;
  -h | --help)
    usage
    exit 0
    ;;
  *)
    die "Unknown argument: $1"
    ;;
  esac
  shift
done
[[ "$PLAN_SEEN" == "N" || "$APPLY_SEEN" == "N" ]] || die "--plan and --apply are mutually exclusive."
[[ -z "$RESUME_FROM" || "$PLAN" == "N" ]] || die "--resume-from publishes; add --apply."
[[ "$PUBLISH_SCRIPTS" == N || "$PLAN" == N ]] || die "--publish-scripts requires --apply."
[[ "$RESUME_FROM" != publish-scripts || "$PUBLISH_SCRIPTS" == Y ]] || die "--resume-from publish-scripts requires --publish-scripts."
[[ "$PUBLISH_CLIENTS_TO_IOS" == N || "$PLAN" == N ]] || die "--publish-clients-to-ios requires --apply."
[[ "$RESUME_FROM" != publish-clients-to-ios || "$PUBLISH_CLIENTS_TO_IOS" == Y ]] || die "--resume-from publish-clients-to-ios requires --publish-clients-to-ios."

if [[ "$PLAN" == "Y" ]]; then
  select_python_plan_environment
else
  # shellcheck source=release/common.sh
  source "$SCRIPT_DIR/release/common.sh"
  PUBLISH_PYTHON=$(release_python "$DEPLOY_DIR" python3)
fi

if [[ -z "$VERSION" ]]; then
  [[ -z "$RESUME_FROM" ]] || die "Resuming requires the original explicit --version."
  if [[ "$PLAN" != "Y" ]]; then
    for repo in "${REPOSITORIES[@]}"; do
      [[ -z "$(git -C "${WORKSPACE_ROOT}/${repo}" status --porcelain)" ]] || die "Uncommitted changes in ${repo}."
      git -C "${WORKSPACE_ROOT}/${repo}" fetch --quiet origin main --tags
    done
  fi
  VERSION="$("$PUBLISH_PYTHON" "${DEPLOY_DIR}/scripts/lib/release-contract.py" next-version \
    "$WORKSPACE_ROOT" "${REPOSITORIES[@]}")"
  [[ -n "$VERSION" ]] || {
    printf 'No source changes since the last release.\n'
    exit 0
  }
fi
MN_RELEASE_BASELINE="$(sed -n 's/^MN_DEFAULT_INSTALL_VERSION=.*:-\(v[0-9.]*\)}"/\1/p' "${DEPLOY_DIR}/install.sh")"
validate_version "$VERSION"
if [[ "$PLAN" == "Y" ]]; then
  printf 'Next release: v%s (local tags and committed source; publish refreshes remote tags).\n' "$VERSION"
  "$PUBLISH_PYTHON" "${DEPLOY_DIR}/scripts/lib/python-package-index.py" \
    "${DEPLOY_DIR}/package-index/python-packages.toml" "$WORKSPACE_ROOT" "$VERSION" \
    --independent --baseline "$MN_RELEASE_BASELINE" --dry-run >/dev/null
  "$PUBLISH_PYTHON" "${SCRIPT_DIR}/lib/publish-computer-use-app.py"
  exit 0
fi
TAG="v${VERSION}"
RESUME_FROM="${RESUME_FROM:-prepare}"
phase_rank "$RESUME_FROM" >/dev/null

if [[ "$PUBLISH_CLIENTS_TO_IOS" == Y ]]; then
  "$PUBLISH_PYTHON" "${SCRIPT_DIR}/lib/publish-clients-to-ios.py" check "$TAG"
fi

CURRENT_PHASE="$RESUME_FROM"
for command in git perl cmp; do
  require_command "$command"
done
if should_run_phase python; then
  require_command gcloud
  prepare_python_publish_environment
fi
"$PUBLISH_PYTHON" -c 'import tomllib' >/dev/null 2>&1 ||
  die "Set MN_PUBLISH_PYTHON to Python 3.12 to read the package index."
if should_run_phase web-ui; then
  require_command gcloud
  require_command npm
fi
if should_run_phase membrane || should_run_phase core; then
  require_command gcloud
  if [[ "${MN_CONTAINER_ENGINE:-podman}" == docker ]]; then
    require_command docker
    docker info >/dev/null 2>&1 ||
      die "Docker is not running or the current user cannot access the Docker daemon."
    docker buildx version >/dev/null 2>&1 ||
      die "Docker Buildx is required to publish multi-platform runtime images."
  else
    require_command podman
    podman info >/dev/null 2>&1 ||
      die "Podman is not running. Start it with: podman machine start"
  fi
fi

if [[ "$RESUME_FROM" == "prepare" ]]; then
  check_workspace
  if [[ "$PUBLISH_SCRIPTS" == Y ]]; then
    "$PUBLISH_PYTHON" "${SCRIPT_DIR}/lib/publish-release-scripts.py" prepare "$TAG"
  fi
  bash "${SCRIPT_DIR}/release/check-runtime.sh" --two-runtimes
  CURRENT_PHASE="prepare"
  prepare_release_metadata
  create_release_tags
elif [[ "$RESUME_FROM" != publish-scripts && "$RESUME_FROM" != publish-clients-to-ios ]]; then
  check_resume_workspace
  if [[ "$PUBLISH_SCRIPTS" == Y ]]; then
    "$PUBLISH_PYTHON" "${SCRIPT_DIR}/lib/publish-release-scripts.py" prepare "$TAG"
  fi
  MN_RELEASE_INDEX_FILE="${DEPLOY_DIR}/package-index/python-packages.toml" bash "${SCRIPT_DIR}/release/check-runtime.sh" --two-runtimes
fi

if should_run_phase computer-use || should_run_phase python || should_run_phase clients || should_run_phase sdk ||
  should_run_phase motifs || should_run_phase skills-wasm || should_run_phase web-ui ||
  should_run_phase membrane || should_run_phase core; then
  publish_and_verify_gar
fi
if should_run_phase tags; then
  CURRENT_PHASE="tags"
  push_release_tags
fi
if should_run_phase finalize; then
  CURRENT_PHASE="finalize"
  update_post_release_pins
fi
if [[ "$PUBLISH_SCRIPTS" == Y ]] && should_run_phase publish-scripts; then
  CURRENT_PHASE="publish-scripts"
  "$PUBLISH_PYTHON" "${SCRIPT_DIR}/lib/publish-release-scripts.py" publish "$TAG"
fi
if [[ "$PUBLISH_CLIENTS_TO_IOS" == Y ]]; then
  CURRENT_PHASE="publish-clients-to-ios"
  "$PUBLISH_PYTHON" "${SCRIPT_DIR}/lib/publish-clients-to-ios.py" publish "$TAG" \
    --project "$PROJECT" --location "$LOCATION" --repository "${MN_CLIENT_GAR_REPOSITORY:-mirrorneuron-binaries}"
fi

CURRENT_PHASE=""
printf 'Release %s completed successfully.\n' "$TAG"
