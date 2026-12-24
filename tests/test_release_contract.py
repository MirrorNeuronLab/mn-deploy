"""Offline release-policy regressions using isolated Git repositories and wheels."""

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import zipfile

import pytest


SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"


def module(filename):
    spec = importlib.util.spec_from_file_location(filename, SCRIPTS / "lib" / filename)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


indexer = module("python-package-index.py")
contract = module("release-contract.py")
validator = module("validate-python-dists.py")
stager = module("stage-python-sources.py")


@pytest.mark.parametrize("publish_scripts", ["N", "Y"])
def test_prepared_release_failure_recommends_publishing_phase(
    tmp_path, publish_scripts
):
    repo = repository(tmp_path, "mn-deploy")
    (repo / "install.sh").write_text("prepared\n")
    commit(repo)
    git(repo, "tag", "v2.0.2")
    (repo / "tooling").write_text("fix\n")
    commit(repo)
    source = (SCRIPTS / "release.sh").read_text().split('\ncase "${1:-}" in')[0]
    functions = repo / "scripts/functions.sh"
    functions.parent.mkdir()
    functions.write_text(source)
    result = subprocess.run(
        [
            "bash",
            "-c",
            'source "$1"; REPOSITORIES=(mn-deploy); '
            f"VERSION=2.0.2; TAG=v2.0.2; CURRENT_PHASE=prepare; PUBLISH_SCRIPTS={publish_scripts}; exit 1",
            "test",
            str(functions),
        ],
        capture_output=True,
        text=True,
    )
    assert result.returncode == 1
    assert "--resume-from computer-use" in result.stderr
    assert "--resume-from prepare" not in result.stderr
    assert ("--publish-scripts" in result.stderr) == (publish_scripts == "Y")


def test_wasmtime_resolution_uses_installed_client_and_rejects_invalid_override(
    tmp_path,
):
    home = tmp_path / "runtime home"
    engine = home / "client-current/bin/wasmtime"
    engine.parent.mkdir(parents=True)
    engine.write_text("#!/bin/sh\nexit 0\n")
    engine.chmod(0o755)
    common = SCRIPTS / "release/common.sh"
    command = ["bash", "-c", 'source "$1"; release_wasmtime', "test", str(common)]
    env = {**os.environ, "PATH": "/usr/bin:/bin", "MN_HOME": str(home)}
    env.pop("MN_WASMTIME_BIN", None)
    found = subprocess.run(command, env=env, capture_output=True, text=True)
    assert found.returncode == 0, found.stderr
    assert Path(found.stdout.strip()).resolve() == engine.resolve()
    missing = subprocess.run(
        command,
        env={**env, "MN_WASMTIME_BIN": str(home / "missing")},
        capture_output=True,
        text=True,
    )
    assert missing.returncode != 0
    assert "set MN_WASMTIME_BIN" in missing.stderr


def test_tagged_wasm_publish_retains_original_build_after_upload_failure(tmp_path):
    tools = tmp_path / "tools"
    tools.mkdir()
    for name in ("mn-cli", "mn-api", "mn-client-support"):
        repo = repository(tmp_path, name)
        (repo / "source.txt").write_text(name)
        if name == "mn-client-support":
            build = repo / "scripts/build-wasm.sh"
            build.parent.mkdir()
            build.write_text("""#!/bin/bash
set -eu
echo "$2" >> "$BUILD_LOG"
mkdir -p "$3/wasm32-wasip2/release"
printf '%s %s\n' "$2" "$MN_CLIENT_RELEASE_VERSION" > "$3/wasm32-wasip2/release/$2.wasm"
""")
            build.chmod(0o755)
        commit(repo)
        git(repo, "tag", "v2.0.1")
    engine = tools / "wasmtime"
    engine.write_text("""#!/bin/bash
if [ "${@: -1}" = --print-launcher ]; then
    printf '#!/bin/bash\\n%s\\n' "${TEST_LAUNCHER:-exec wasmtime}"
else
    cat "${@: -2:1}"
fi
""")
    engine.chmod(0o755)
    build_log = tmp_path / "builds"
    upload_log = tmp_path / "uploads"
    gcloud = tools / "gcloud"
    gcloud.write_text('#!/bin/sh\necho upload >> "$UPLOAD_LOG"\nexit 1\n')
    gcloud.chmod(0o755)
    env = {
        **os.environ,
        "MN_CLIENT_SOURCE_ROOT": str(tmp_path),
        "XDG_CACHE_HOME": str(tmp_path / "cache"),
        "MN_WASMTIME_BIN": str(engine),
        "WASI_SDK_PATH": str(tools),
        "BUILD_LOG": str(build_log),
        "UPLOAD_LOG": str(upload_log),
        "MN_GCLOUD_BIN": str(gcloud),
    }
    publish = [
        SCRIPTS / "publish/publish-component.sh",
        "clients",
        "--from-tag",
        "--version",
        "v2.0.1",
        "--apply",
    ]
    for _ in range(2):
        result = subprocess.run(publish, env=env, capture_output=True, text=True)
        assert result.returncode == 1, result.stderr
    assert build_log.read_text().splitlines() == ["mn-client-support", "mn", "mn-api"]
    assert upload_log.read_text().splitlines() == ["upload", "upload"]
    cached = list((tmp_path / "cache").rglob("*.wasm"))
    assert sorted(path.name for path in cached) == [
        "mn-api.wasm",
        "mn-client-support.wasm",
        "mn.wasm",
    ]
    result = subprocess.run(
        publish,
        env={**env, "TEST_LAUNCHER": 'GIT_TERMINAL_PROMPT=0 git clone "$repo"'},
        capture_output=True,
        text=True,
    )
    assert result.returncode == 1
    assert "still uses host Git" in result.stderr
    assert upload_log.read_text().splitlines() == ["upload", "upload"]
    cached[0].write_bytes(b"corrupt")
    result = subprocess.run(publish, env=env, capture_output=True, text=True)
    assert result.returncode and "Invalid checksum" in result.stderr


def test_sdk_publisher_requires_container_runtime_before_upload(tmp_path):
    artifacts = tmp_path / "artifacts"
    artifacts.mkdir()
    for target in (
        "aarch64-apple-darwin",
        "x86_64-apple-darwin",
        "aarch64-unknown-linux-gnu",
        "x86_64-unknown-linux-gnu",
    ):
        for command in ("mn-sdk", "mn-runtime", "mn-native-sdk-grpc"):
            binary = artifacts / f"{command}-{target}"
            source = (
                '#!/bin/sh\necho "mn-sdk 1.0.0"\n'
                if command == "mn-sdk"
                else '#!/bin/sh\nprintf "%s\\n" "${TEST_RUNTIME_HELP:-prepare}"\n'
            )
            binary.write_text(source)
            binary.chmod(0o755)
            binary.with_suffix(".sha256").write_text(
                hashlib.sha256(binary.read_bytes()).hexdigest() + "\n"
            )
    rustc = tmp_path / "rustc"
    rustc.write_text("#!/bin/sh\necho 'host: aarch64-apple-darwin'\n")
    rustc.chmod(0o755)
    marker = tmp_path / "upload"
    gcloud = tmp_path / "gcloud"
    gcloud.write_text('#!/bin/sh\ntouch "$UPLOAD_MARKER"\nexit 1\n')
    gcloud.chmod(0o755)
    env = {
        **os.environ,
        "PATH": f"{tmp_path}:{os.environ['PATH']}",
        "MN_GCLOUD_BIN": str(gcloud),
        "UPLOAD_MARKER": str(marker),
    }
    publish = [
        SCRIPTS / "publish/publish-component.sh",
        "sdk",
        "--version",
        "v1.0.0",
        "--artifacts",
        artifacts,
        "--apply",
    ]
    rejected = subprocess.run(publish, env=env, capture_output=True, text=True)
    assert rejected.returncode == 1
    assert "does not support the Podman runtime" in rejected.stderr
    assert not marker.exists()
    compatible = subprocess.run(
        publish,
        env={**env, "TEST_RUNTIME_HELP": "--container-sdk"},
        capture_output=True,
        text=True,
    )
    assert compatible.returncode == 1  # Fake registry refuses the upload.
    assert marker.exists()


def test_release_preparation_reads_package_index_with_bash_32(tmp_path):
    release = SCRIPTS / "release.sh"
    source, separator, _ = release.read_text().partition('\ncase "${1:-}" in')
    assert separator
    functions = tmp_path / "release-functions.sh"
    functions.write_text(source)

    (tmp_path / "scripts/lib").mkdir(parents=True)
    shutil.copy2(SCRIPTS / "lib/release-contract.py", tmp_path / "scripts/lib")
    compose = tmp_path / "docker-compose.yml"
    compose.write_text("services:\n  core: {}\n")

    index = tmp_path / "package-index" / "python-packages.toml"
    index.parent.mkdir()
    # A historical index can still contain Python CLI/API packages; none of
    # them sets an installer version.
    index.write_text("""\
[[packages]]
name = "mirrorneuron-cli"
path = "mn-cli"
version = "1.3.52"

[[packages]]
name = "mirrorneuron-api"
path = "mn-api"
version = "1.3.51"

[[packages]]
name = "example"
path = "mn-api/component with spaces"
version = "1.0.0"
""")
    shell = """\
source "$FUNCTIONS_FILE"
DEPLOY_DIR="$TEST_DEPLOY_DIR"
VERSION=1.3.55
TAG=v1.3.55
MN_RELEASE_BASELINE=v1.3.54
REPOSITORIES=(mn-api no-packages)
python3() {
  if [[ "$1" == */scripts/lib/python-package-index.py ]]; then
    return 0
  fi
  "$TEST_PYTHON" "$@"
}
PUBLISH_PYTHON=python3
prepare_install_support_snapshot() { :; }
set_installer_default_version() { printf 'PIN:%s=%s\\n' "$1" "$2"; }
commit_if_changed() {
  printf 'COMMIT:%s' "$1"
  shift 2
  printf ' <%s>' "$@"
  printf '\\n'
}
prepare_release_metadata
"""
    result = subprocess.run(
        ["bash", "-c", shell],
        capture_output=True,
        text=True,
        env={
            **os.environ,
            "FUNCTIONS_FILE": str(functions),
            "TEST_PYTHON": sys.executable,
            "TEST_DEPLOY_DIR": str(tmp_path),
        },
    )
    assert result.returncode == 0, result.stderr
    assert compose.read_text() == "services:\n  core: {}\n"
    assert result.stdout.splitlines() == [
        "PIN:MN_DEFAULT_CORE_VERSION=v1.3.55",
        "PIN:MN_DEFAULT_WEB_UI_VERSION=v1.3.55",
        "PIN:MN_DEFAULT_WEB_UI_SERVER_VERSION=v1.3.55",
        "PIN:MN_DEFAULT_CLIENT_VERSION=v1.3.55",
        "PIN:MN_DEFAULT_CLI_VERSION=v1.3.55",
        "PIN:MN_DEFAULT_API_VERSION=v1.3.55",
        "PIN:MN_DEFAULT_AGENT_PACKAGE_INDEX_VERSION=v1.3.55",
        "PIN:MN_DEFAULT_MEMBRANE_CONTEXT_ENGINE_VERSION=v1.3.55",
        "PIN:MN_DEFAULT_MOTIFS_VERSION=v1.3.55",
        "PIN:MN_DEFAULT_SKILLS_WASM_VERSION=v1.3.55",
        "PIN:MN_DEFAULT_INSTALL_VERSION=v1.3.55",
        "PIN:MN_DEFAULT_INSTALL_SUPPORT_VERSION=v1.3.55",
        "COMMIT:mn-deploy <install.sh> <package-index/python-packages.toml> "
        "<docker-compose.yml> <install_support/v1.3.55>",
        "COMMIT:mn-api <pyproject.toml> <component with spaces/pyproject.toml>",
    ]


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args], text=True).strip()


def repository(root, name="repo"):
    repo = root / name
    repo.mkdir()
    git(repo, "init", "-q")
    git(repo, "config", "user.email", "test@example.invalid")
    git(repo, "config", "user.name", "Test")
    return repo


def commit(repo):
    git(repo, "add", ".")
    git(repo, "commit", "-qm", "fixture")


def test_aggregate_installer_publication_resumes_from_the_pushed_tag(tmp_path):
    deploy = repository(tmp_path, "mn-deploy")
    website = repository(tmp_path, "mn-website")
    scripts = ("install.sh", "uninstall.sh", "install.ps1", "uninstall.ps1")
    for name in scripts:
        (deploy / name).write_text(f"released {name}\n")
        (deploy / name).chmod(0o755)
    for name in (
        "release.sh",
        "release/common.sh",
        "lib/release-changed-components.py",
        "lib/publish-release-scripts.py",
    ):
        target = deploy / "scripts" / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(SCRIPTS / name, target)
    (website / "public").mkdir()
    # The website does not have the Windows scripts before their first release.
    for name in scripts[:2]:
        (website / "public" / name).write_text(f"old {name}\n")
    remotes = {}
    for repo in (deploy, website):
        commit(repo)
        git(repo, "branch", "-M", "main")
        remote = tmp_path / f"{repo.name}.git"
        git(repo, "init", "--bare", "--initial-branch=main", "-q", str(remote))
        git(repo, "remote", "add", "origin", str(remote))
        git(repo, "push", "-q", "origin", "main")
        remotes[repo] = remote
    tag = "v2.0.3"
    git(deploy, "tag", "-a", tag, "-m", "release")
    env = {
        **os.environ,
        "MN_WEBSITE_DIR": str(website),
        "MN_PUBLISH_PYTHON": sys.executable,
        "PYTHONDONTWRITEBYTECODE": "1",
    }

    def prepare():
        return subprocess.run(
            [
                sys.executable,
                deploy / "scripts/lib/publish-release-scripts.py",
                "prepare",
                tag,
            ],
            env=env,
            capture_output=True,
            text=True,
        )

    prepared = prepare()
    assert prepared.returncode == 0, prepared.stderr

    # A snapshot saved before the Windows scripts were added is still valid while
    # the website is unchanged, but not after another change adds one of them.
    snapshot = deploy / "dist/aggregate-releases" / tag / "website.json"
    state = json.loads(snapshot.read_text())
    for name in scripts[2:]:
        assert state["previous"].pop(f"public/{name}") is None
    snapshot.write_text(json.dumps(state))
    prepared = prepare()
    assert prepared.returncode == 0, prepared.stderr
    (website / "public/install.ps1").write_text("concurrent website change\n")
    commit(website)
    changed = prepare()
    assert changed.returncode != 0
    assert "changed since release preparation" in changed.stderr
    git(website, "reset", "-q", "--hard", "HEAD^")

    def resume():
        return subprocess.run(
            [
                deploy / "scripts/release.sh",
                "all",
                "-v",
                tag[1:],
                "--apply",
                "--publish-scripts",
                "--resume-from",
                "publish-scripts",
            ],
            env=env,
            capture_output=True,
            text=True,
        )

    unpushed = resume()
    assert unpushed.returncode != 0
    assert "must be pushed" in unpushed.stderr
    assert (website / "public/install.sh").read_text() == "old install.sh\n"
    git(deploy, "push", "-q", "origin", f"refs/tags/{tag}")
    (deploy / "install.sh").write_text("later development installer\n")
    commit(deploy)

    website_installer = website / "public/install.sh"
    website_installer.write_text("concurrent website change\n")
    conflict = resume()
    assert conflict.returncode != 0
    assert "changed during publishing" in conflict.stderr
    assert (website / "public/uninstall.sh").read_text() == "old uninstall.sh\n"
    website_installer.write_text("old install.sh\n")
    (website / "unrelated.txt").write_text("staged\n")
    git(website, "add", "unrelated.txt")

    git(website, "remote", "set-url", "origin", str(tmp_path / "missing.git"))
    failed_push = resume()
    assert failed_push.returncode != 0
    assert "--resume-from publish-scripts --publish-scripts" in failed_push.stderr
    assert git(website, "diff", "--cached", "--name-only") == "unrelated.txt"
    published_commit = git(website, "rev-parse", "HEAD")
    git(website, "remote", "set-url", "origin", str(remotes[website]))
    succeeded = resume()
    assert succeeded.returncode == 0, succeeded.stderr
    assert git(remotes[website], "rev-parse", "main") == published_commit
    for name in scripts:
        assert (
            git(remotes[website], "show", f"main:public/{name}") == f"released {name}"
        )
        assert (website / "public" / name).stat().st_mode & 0o111
    assert git(website, "diff", "--cached", "--name-only") == "unrelated.txt"


@pytest.mark.parametrize("platform", ["linux/amd64", "linux/arm64"])
def test_core_publisher_only_adds_qemu_build_flags_for_emulation(tmp_path, platform):
    core = repository(tmp_path, "Core checkout")
    (core / "Dockerfile").write_text("FROM scratch\n")
    commit(core)
    git(core, "tag", "v1.0.0")
    plan = subprocess.check_output(
        [
            "bash",
            str(SCRIPTS / "publish/publish-component.sh"),
            "core",
            "--core-dir",
            str(core),
            "--version",
            "v1.0.0",
            "--docker-platforms",
            platform,
            "--qemu",
            "auto",
            "--engine",
            "docker",
            "--docker",
            "false",
            "--gcloud",
            "false",
        ],
        cwd=tmp_path,
        env={**os.environ, "MN_CORE_HOST_ARCH": "arm64"},
        text=True,
    )
    build = plan.index("DRY RUN: false buildx build")
    if platform == "linux/amd64":
        assert plan.index("--install amd64") < build
        assert "--build-arg ERL_AFLAGS=" in plan[build:]
    else:
        assert "--install amd64" not in plan
        assert "ERL_AFLAGS=" not in plan


@pytest.mark.parametrize("platform", ["linux/amd64", "linux/arm64"])
def test_core_publisher_builds_with_podman_by_default(tmp_path, platform):
    core = repository(tmp_path, "Core checkout")
    (core / "Dockerfile").write_text(
        (SCRIPTS.parents[1] / "MirrorNeuron/Dockerfile").read_text()
    )
    commit(core)
    git(core, "tag", "v1.0.0")
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    (bin_dir / "podman").write_text("#!/bin/sh\nexit 1\n")
    (bin_dir / "podman").chmod(0o755)
    plan = subprocess.check_output(
        [
            "bash",
            str(SCRIPTS / "publish/publish-component.sh"),
            "core",
            "--core-dir",
            str(core),
            "--version",
            "v1.0.0",
            "--docker-platforms",
            platform,
            "--gcloud",
            "false",
        ],
        cwd=tmp_path,
        env={
            **os.environ,
            "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            "MN_CORE_HOST_ARCH": "arm64",
            "MN_CONTAINER_ENGINE": "",
        },
        text=True,
    )
    assert "buildx" not in plan and "configure-docker" not in plan
    build = plan.index(
        "DRY RUN: podman build --manifest localhost/mn-release-core:v1.0.0"
    )
    pushes = [
        line for line in plan.splitlines() if "podman manifest push --all" in line
    ]
    assert [line.rsplit(":", 1)[-1] for line in pushes] == ["v1.0.0", "1.0.0", "latest"]
    assert ("--build-arg ERL_AFLAGS=" in plan[build:]) == (platform == "linux/amd64")


@pytest.mark.parametrize(
    "selection", ["default-venv", "custom-venv", "explicit", "path"]
)
@pytest.mark.parametrize("working_directory", ["deploy", "workspace"])
@pytest.mark.parametrize("mode_args", [["--plan"], []], ids=["plan", "default"])
def test_release_preview_uses_available_planning_python_without_writes(
    tmp_path,
    selection,
    working_directory,
    mode_args,
):
    workspace = tmp_path / "release workspace"
    deploy = workspace / "mn-deploy"
    scripts = deploy / "scripts"
    (scripts / "lib").mkdir(parents=True)
    shutil.copy2(SCRIPTS / "release.sh", scripts / "release.sh")
    shutil.copy2(
        SCRIPTS / "lib/python-package-index.py",
        scripts / "lib/python-package-index.py",
    )
    (scripts / "lib/release-contract.py").write_text(
        "import sys\nassert sys.argv[1] == 'next-version'\nprint('1.4.0')\n"
    )
    (scripts / "lib/publish-computer-use-app.py").write_text(
        "import sys\nassert len(sys.argv) == 1, 'preview must not apply changes'\n"
    )
    (deploy / "install.sh").write_text(
        'MN_DEFAULT_INSTALL_VERSION="${MN_DEFAULT_INSTALL_VERSION:-v1.2.3}"\n'
    )
    repo = repository(workspace)
    project = repo / "pyproject.toml"
    project.write_text('[project]\nname="one"\nversion="1.0.0"\n')
    commit(repo)
    git(repo, "tag", "v1.2.3")
    (repo / "code.py").write_text("changed\n")
    commit(repo)
    index = deploy / "package-index/python-packages.toml"
    index.parent.mkdir()
    index.write_text('[[packages]]\nname="one"\npath="repo"\nversion = "1.0.0"\n')
    before = (index.read_bytes(), project.read_bytes())

    # Only allow the read-only commands used by preview. uv, publishers and
    # network commands cannot run even if preview accidentally reaches them.
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    for name in ("bash", "dirname", "sed", "git"):
        (bin_dir / name).symlink_to(shutil.which(name))
    environment = {"PATH": str(bin_dir), "PYTHONDONTWRITEBYTECODE": "1"}
    python = {
        "default-venv": deploy / ".venv-gar-publish/bin/python",
        "custom-venv": tmp_path / "custom publishing venv/bin/python",
        "explicit": tmp_path / "explicit python",
        "path": bin_dir / "python3",
    }[selection]
    python.parent.mkdir(parents=True, exist_ok=True)
    # Preview must not require build or Twine. Reject checks that ask for them,
    # then run the actual planner with the test environment's Python 3.12.
    python.write_text(
        '#!/bin/sh\nif [ "$1" = "-c" ]; then\n'
        '  case "$2" in *build*|*twine*) exit 1 ;; esac\nfi\n'
        f'exec {shlex.quote(sys.executable)} "$@"\n'
    )
    python.chmod(0o755)
    if selection == "explicit":
        environment["MN_PUBLISH_PYTHON"] = str(python)
    elif selection == "custom-venv":
        environment["MN_GAR_PUBLISH_VENV"] = str(python.parent.parent)
    version_args = ["-v", "1.4.0"] if working_directory == "deploy" else []
    result = subprocess.run(
        [str(scripts / "release.sh"), "all", *version_args, *mode_args],
        cwd=deploy if working_directory == "deploy" else workspace,
        env=environment,
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "Next release: v1.4.0" in result.stdout
    assert "one: 1.0.0 -> 1.0.1" in result.stderr
    assert (index.read_bytes(), project.read_bytes()) == before
    assert git(repo, "status", "--porcelain") == ""
    assert not (deploy / "install_support").exists()
    assert not (deploy / "dist").exists()
    if selection != "default-venv":
        assert not (deploy / ".venv-gar-publish").exists()


@pytest.mark.parametrize("failure", ["missing", "dependencies"])
def test_release_preview_preserves_explicit_python_and_never_installs(
    tmp_path, failure
):
    release = SCRIPTS / "release.sh"
    source, _, _ = release.read_text().partition('\ncase "${1:-}" in')
    functions = tmp_path / "release-functions.sh"
    functions.write_text(source)
    python = tmp_path / "selected python"
    if failure == "dependencies":
        python.write_text("#!/bin/sh\nexit 1\n")
        python.chmod(0o755)
    result = subprocess.run(
        ["bash", "-c", 'source "$FUNCTIONS_FILE"; select_python_plan_environment'],
        capture_output=True,
        text=True,
        timeout=10,
        env={
            "PATH": "/usr/bin:/bin",
            "FUNCTIONS_FILE": str(functions),
            "MN_PUBLISH_PYTHON": str(python),
        },
    )
    assert result.returncode != 0
    assert "Release preview requires Python 3.12 with packaging" in result.stderr
    assert "--plan does not install dependencies" in result.stderr


@pytest.mark.parametrize(
    "state", ["missing", "old-python", "missing-dependencies", "ready"]
)
def test_publishing_prepares_python_312_and_reuses_ready_environment(tmp_path, state):
    source, _, _ = (SCRIPTS / "release.sh").read_text().partition('\ncase "${1:-}" in')
    functions = tmp_path / "release-functions.sh"
    functions.write_text(source)
    deploy = tmp_path / "mn-deploy"
    deploy.mkdir()
    venv = deploy / ".venv-gar-publish"
    python = venv / "bin/python"
    version_ready = tmp_path / "python-312"
    dependencies_ready = tmp_path / "dependencies"
    template = tmp_path / "python-template"
    template.write_text(
        '#!/bin/sh\ncase "$2" in\n'
        f"  *sys.version_info*) [ -f {shlex.quote(str(version_ready))} ] || exit 1 ;;\nesac\n"
        'case "$2" in\n'
        f'  *"import build"*) [ -f {shlex.quote(str(dependencies_ready))} ] || exit 1 ;;\nesac\n'
        "exit 0\n"
    )
    template.chmod(0o755)
    if state != "missing":
        python.parent.mkdir(parents=True)
        shutil.copy2(template, python)
    if state in ("ready", "missing-dependencies"):
        version_ready.touch()
    if state in ("ready", "old-python"):
        dependencies_ready.touch()
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    uv = bin_dir / "uv"
    log = tmp_path / "uv.log"
    uv.write_text(
        "#!/bin/sh\nset -eu\n"
        f'printf "%s\\n" "$*" >> {shlex.quote(str(log))}\n'
        'if [ "$1" = "venv" ]; then\n'
        f'  [ "$2" = "--python" ] && [ "$3" = "3.12" ] && [ "$4" = {shlex.quote(str(venv))} ] && [ "$5" = "--clear" ]\n'
        f"  /bin/mkdir -p {shlex.quote(str(python.parent))}\n"
        f"  /bin/cp {shlex.quote(str(template))} {shlex.quote(str(python))}\n"
        f"  /usr/bin/touch {shlex.quote(str(version_ready))}\n"
        f"  /bin/rm -f {shlex.quote(str(dependencies_ready))}\n"
        'else\n  [ "$1 $2" = "pip install" ]\n'
        f"  /usr/bin/touch {shlex.quote(str(dependencies_ready))}\nfi\n"
    )
    uv.chmod(0o755)
    result = subprocess.run(
        [
            "bash",
            "-c",
            'source "$FUNCTIONS_FILE"; DEPLOY_DIR="$TEST_DEPLOY_DIR"; '
            'prepare_python_publish_environment; prepare_python_publish_environment; printf "%s\\n" "$PUBLISH_PYTHON"',
        ],
        capture_output=True,
        text=True,
        timeout=10,
        env={
            "PATH": f"{bin_dir}:/usr/bin:/bin",
            "FUNCTIONS_FILE": str(functions),
            "TEST_DEPLOY_DIR": str(deploy),
        },
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert result.stdout.splitlines()[-1] == str(python)
    calls = log.read_text().splitlines() if log.exists() else []
    assert (
        len(calls)
        == {"missing": 2, "old-python": 2, "missing-dependencies": 1, "ready": 0}[state]
    )
    if state in ("missing", "old-python"):
        assert calls[0] == f"venv --python 3.12 {venv} --clear"
    if calls:
        assert calls[-1].startswith(f"pip install --python {python} --upgrade ")
        assert "keyrings.google-artifactregistry-auth" in calls[-1]


def test_independent_versions_and_retry(tmp_path):
    repo = repository(tmp_path)
    for name in ("one", "two"):
        project = repo / name
        project.mkdir()
        (project / "pyproject.toml").write_text(
            f'[project]\nname = "{name}"\ndynamic = ["version"]\n'
        )
        (project / "code.py").write_text("value = 1\n")
    commit(repo)
    git(repo, "tag", "v1.2.3")
    index = tmp_path / "index.toml"
    index.write_text(
        "".join(
            f'[[packages]]\nname = "{n}"\npath = "repo/{n}"\nversion = "1.2.3"\n\n'
            for n in ("one", "two")
        )
    )
    (repo / "one/code.py").write_text("value = 2\n")
    commit(repo)
    indexer.synchronize(index, tmp_path, "1.9.0", independent=True, baseline="v1.2.3")
    data = indexer.tomllib.loads(index.read_text())["packages"]
    assert [p["version"] for p in data] == ["1.2.4", "1.2.3"]
    before = index.read_text()
    indexer.synchronize(index, tmp_path, "1.9.0", independent=True, baseline="v1.2.3")
    assert index.read_text() == before


def test_static_version_bump_does_not_cause_another_bump(tmp_path):
    repo = repository(tmp_path)
    project = repo / "pyproject.toml"
    project.write_text('[project]\nname = "one"\nversion = "1.2.3"\n')
    (repo / "code.py").write_text("old\n")
    commit(repo)
    git(repo, "tag", "v1.2.3")
    (repo / "code.py").write_text("new\n")
    commit(repo)
    index = tmp_path / "index.toml"
    index.write_text('[[packages]]\nname = "one"\npath = "repo"\nversion = "1.2.3"\n')
    indexer.synchronize(index, tmp_path, "1.9.0", independent=True, baseline="v1.2.3")
    assert 'version = "1.2.4"' in project.read_text()
    commit(repo)
    before = index.read_text()
    indexer.synchronize(index, tmp_path, "1.9.0", independent=True)
    assert index.read_text() == before


def test_auto_release_noop_and_numeric_tag_order(tmp_path):
    repo = repository(tmp_path)
    (repo / "code").write_text("one")
    commit(repo)
    git(repo, "tag", "v1.2.9")
    git(repo, "tag", "v1.2.10")
    assert contract.next_release(tmp_path, ["repo"]) == ""
    (repo / "code").write_text("two")
    commit(repo)
    assert contract.next_release(tmp_path, ["repo"]) == "1.2.11"


def test_blueprint_pins_are_package_aware(tmp_path):
    manifest = tmp_path / "manifest.json"
    manifest.write_text(
        json.dumps(
            {
                "version": "1.2.3",
                "requirements": ["one[x]==1.2.3", "external==1.2.3", "two>=1.2.3"],
                "skills": [{"package": "two", "version": "1.2.3"}],
            }
        )
    )
    contract.update_blueprints(tmp_path, {"one": "1.2.4", "two": "2.0.0"})
    data = json.loads(manifest.read_text())
    assert data["version"] == "1.2.3"
    assert data["requirements"] == ["one[x]==1.2.4", "external==1.2.3", "two>=1.2.3"]
    assert data["skills"][0]["version"] == "2.0.0"


def test_wheel_gate_catches_blueprint_extra_conflict(tmp_path):
    index = tmp_path / "index.toml"
    index.write_text(
        '[[packages]]\nname="one"\nversion="1.0.0"\n[[packages]]\nname="two"\nversion="2.0.0"\n'
    )
    for name, version, requirement in [
        ("one", "1.0.0", 'Requires-Dist: two<2; extra == "blueprint"\n'),
        ("two", "2.0.0", ""),
    ]:
        with zipfile.ZipFile(
            tmp_path / f"{name}-{version}-py3-none-any.whl", "w"
        ) as wheel:
            wheel.writestr(
                f"{name}-{version}.dist-info/METADATA",
                f"Metadata-Version: 2.1\nName: {name}\nVersion: {version}\n{requirement}",
            )
    with pytest.raises(SystemExit, match="one requires two<2"):
        validator.validate(index, tmp_path)


def dependency_workspace(tmp_path, requirements, *, static=False):
    sdk = repository(tmp_path, "mn-python-sdk")
    common = sdk / "packages/common"
    common.mkdir(parents=True)
    version = 'version="1.3.53"' if static else 'dynamic=["version"]'
    for path, name in [
        (sdk, "mirrorneuron-python-sdk"),
        (common, "mn-python-sdk-common"),
    ]:
        (path / "pyproject.toml").write_text(f'[project]\nname="{name}"\n{version}\n')
    api = repository(tmp_path, "mn-api")
    (api / "pyproject.toml").write_text(
        '[project]\nname="mirrorneuron-api"\ndynamic=["version"]\n'
        'dependencies=["external>=99", "mirrorneuron-python-sdk[local-source]>=1.3.58.dev83,<2"]\n'
        "[project.optional-dependencies]\nblueprint=" + json.dumps(requirements) + "\n"
    )
    for repo in (sdk, api):
        commit(repo)
        git(repo, "tag", "v1.3.58")
    index = tmp_path / "index.toml"
    index.write_text(
        "".join(
            f'[[packages]]\nname="{name}"\npath="{path}"\nversion = "1.3.53"\n\n'
            for name, path in [
                ("mirrorneuron-python-sdk", "mn-python-sdk"),
                ("mn-python-sdk-common", "mn-python-sdk/packages/common"),
                ("mirrorneuron-api", "mn-api"),
            ]
        )
    )
    return index, sdk, common


def test_dependency_promotion_preview_is_read_only(tmp_path, capsys):
    index, sdk, common = dependency_workspace(tmp_path, [], static=True)
    paths = [index, sdk / "pyproject.toml", common / "pyproject.toml"]
    before = [p.read_text() for p in paths]
    indexer.synchronize(
        index, tmp_path, "1.3.59", independent=True, baseline="v1.3.58", dry_run=True
    )
    assert [p.read_text() for p in paths] == before
    assert "mirrorneuron-python-sdk: 1.3.53 -> 1.3.58" in capsys.readouterr().err


@pytest.mark.parametrize(
    ("constraint", "expected"),
    [
        (">=1.3.58.dev0,<2", "1.3.58"),
        (">1.3.58,<2", "1.3.59"),
        ("~=1.4.2", "1.4.2"),
        ("==1.4.*", "1.4.0"),
        (">=1.3.58,!=1.3.58,!=1.3.59", "1.3.60"),
        (">=1.3.58,!=1.3.*", "1.4.0"),
        (">=1.3.58,!=1.*", "2.0.0"),
        ("==1.3.58", "1.3.58"),
    ],
)
def test_stable_dependency_selection_respects_pep440_boundaries(constraint, expected):
    packages = [
        {"name": "one", "path": "repo/one"},
        {"name": "two", "path": "repo/two"},
    ]
    projects = {"one": {"dependencies": ["two" + constraint]}, "two": {}}
    versions = {"one": "1.0.0", "two": "1.3.53"}
    assert (
        indexer.compatible_versions(packages, projects, versions, independent=True)[
            "two"
        ]
        == expected
    )


@pytest.mark.parametrize(
    "constraint",
    [
        "<1.3.53",
        "==1.3.52",
        ">1.3.58,<1.3.59",
        "==1.3.58.dev83",
        "@ https://example.invalid/two.whl",
    ],
)
def test_stable_dependency_selection_rejects_conflicts_without_downgrades(constraint):
    packages = [
        {"name": "one", "path": "repo/one"},
        {"name": "two", "path": "repo/two"},
    ]
    projects = {"one": {"dependencies": ["two" + constraint]}, "two": {}}
    with pytest.raises(SystemExit, match="No compatible stable version"):
        indexer.compatible_versions(
            packages, projects, {"one": "1.0.0", "two": "1.3.53"}, independent=True
        )


def test_frozen_release_dependencies_are_verified_without_reselection(tmp_path):
    index, _, _ = dependency_workspace(tmp_path, [])
    before = index.read_text()
    with pytest.raises(SystemExit, match="prepare a new release"):
        indexer.verify_dependencies(index, tmp_path)
    assert index.read_text() == before


def test_planning_never_selects_a_development_version():
    packages = [{"name": "one", "path": "repo"}]
    with pytest.raises(SystemExit, match="final MAJOR.MINOR.PATCH"):
        indexer.compatible_versions(
            packages, {"one": {}}, {"one": "1.3.58.dev83"}, independent=True
        )


def test_incompatible_frozen_index_has_a_distinct_failure_status(tmp_path):
    index, _, _ = dependency_workspace(tmp_path, [])
    result = subprocess.run(
        [
            sys.executable,
            str(SCRIPTS / "lib/python-package-index.py"),
            str(index),
            str(tmp_path),
            "unused",
            "--verify-dependencies",
        ],
        capture_output=True,
        text=True,
    )
    assert result.returncode == 65
    assert "prepare a new release" in result.stderr


def test_publisher_rejects_frozen_conflict_before_builds_or_artifact_cleanup(tmp_path):
    index, _, _ = dependency_workspace(tmp_path, [])
    # Absolute fixture paths keep every project lookup inside the temporary workspace.
    source = index.read_text()
    for relative in ("mn-python-sdk/packages/common", "mn-python-sdk", "mn-api"):
        source = source.replace(f'path="{relative}"', f'path="{tmp_path / relative}"')
    index.write_text(source)
    dist = tmp_path / "dist"
    dist.mkdir()
    sentinel = dist / "preserve-existing-artifacts"
    sentinel.write_text("unchanged")
    gcloud = tmp_path / "gcloud"
    gcloud.write_text("#!/bin/sh\nexit 99\n")
    gcloud.chmod(0o755)
    publisher = SCRIPTS / "publish/publish-component.sh"
    result = subprocess.run(
        [
            "bash",
            str(publisher),
            "python",
            "--index-file",
            str(index),
            "--dist-dir",
            str(dist),
            "--local-index-dir",
            str(tmp_path / "simple"),
            "--project",
            "test-project",
            "--python",
            sys.executable,
        ],
        capture_output=True,
        text=True,
        env={**os.environ, "MN_GCLOUD_BIN": str(gcloud)},
    )
    assert result.returncode == 65, result.stdout + result.stderr
    assert "prepare a new release" in result.stderr
    assert "Building indexed Python packages" not in result.stdout
    assert sentinel.read_text() == "unchanged"


def test_frozen_conflict_does_not_recommend_resuming_python(tmp_path):
    release = SCRIPTS / "release.sh"
    source, _, _ = release.read_text().partition('\ncase "${1:-}" in')
    functions = tmp_path / "release-functions.sh"
    functions.write_text(source)
    result = subprocess.run(
        [
            "bash",
            "-c",
            'source "$FUNCTIONS_FILE"; VERSION=1.3.58; CURRENT_PHASE=python; exit 65',
        ],
        capture_output=True,
        text=True,
        env={**os.environ, "FUNCTIONS_FILE": str(functions)},
    )
    assert result.returncode == 65
    assert "prepare a new aggregate version" in result.stderr
    assert "--resume-from python" not in result.stderr


def test_build_sources_preserve_sdk_layout_and_do_not_dirty_tracked_artifacts(tmp_path):
    repo = repository(tmp_path, "mn-python-sdk")
    component = repo / "packages/common"
    component.mkdir(parents=True)
    (repo / "pyproject.toml").write_text('[project]\nname="sdk"\nversion="1.0.0"\n')
    (component / "pyproject.toml").write_text(
        '[project]\nname="common"\nversion="1.0.0"\n'
    )
    artifact = component / "src/common.egg-info/PKG-INFO"
    artifact.parent.mkdir(parents=True)
    artifact.write_text("previous generated metadata")
    commit(repo)
    rows = tmp_path / "rows.tsv"
    rows.write_text(f"sdk\t{repo}\twheel\t1.0.0\ncommon\t{component}\twheel\t1.0.0\n")
    staging = tmp_path / "build sources"
    stager.stage_sources(rows, staging)
    sdk, common = [Path(line.split("\t")[1]) for line in rows.read_text().splitlines()]
    assert common == sdk / "packages/common"
    (common / "src/common.egg-info/PKG-INFO").write_text("rewritten during build")
    (common / "build").mkdir()
    (common / "build/backend-output").write_text("new")
    assert artifact.read_text() == "previous generated metadata"
    assert not (component / "build").exists()
    assert git(repo, "status", "--porcelain") == ""


def test_build_staging_rejects_uncommitted_source(tmp_path):
    repo = repository(tmp_path)
    (repo / "pyproject.toml").write_text('[project]\nname="one"\nversion="1.0.0"\n')
    commit(repo)
    (repo / "code.py").write_text("uncommitted work")
    rows = tmp_path / "rows.tsv"
    rows.write_text(f"one\t{repo}\twheel\t1.0.0\n")
    with pytest.raises(SystemExit, match="Uncommitted source changes"):
        stager.stage_sources(rows, tmp_path / "build")
    assert (repo / "code.py").read_text() == "uncommitted work"


def test_gar_records_update_without_relabeling_payload_sources(tmp_path):
    path = tmp_path / "manifest.json"
    records = [
        {"type": "pip", "source": source, "name": "one", "version": "1.0.0"}
        for source in ("gar", "payload")
    ]
    path.write_text(json.dumps({"skill_dependencies": records}))
    contract.update_blueprints(tmp_path, {"one": "1.2.4"})
    assert [
        p["version"] for p in json.loads(path.read_text())["skill_dependencies"]
    ] == ["1.2.4", "1.0.0"]


def test_publishing_rejects_source_changed_after_preparation(tmp_path):
    repo = repository(tmp_path)
    (repo / "pyproject.toml").write_text('[project]\nname="one"\ndynamic=["version"]\n')
    commit(repo)
    index = tmp_path / "index.toml"
    index.write_text('[[packages]]\nname="one"\npath="repo"\nversion = "1.0.0"\n')
    indexer.synchronize(index, tmp_path, "1.1.0", independent=True)
    indexer.verify_sources(index, tmp_path)
    (repo / "code.py").write_text("new code\n")
    with pytest.raises(SystemExit, match="Uncommitted source"):
        indexer.verify_sources(index, tmp_path)
    commit(repo)
    with pytest.raises(SystemExit, match="Source changed"):
        indexer.verify_sources(index, tmp_path)


def test_package_preview_never_writes_static_project_or_index(tmp_path):
    repo = repository(tmp_path)
    project = repo / "pyproject.toml"
    project.write_text('[project]\nname="one"\nversion="1.0.0"\n')
    commit(repo)
    index = tmp_path / "index.toml"
    index.write_text('[[packages]]\nname="one"\npath="repo"\nversion = "1.0.0"\n')
    before = (project.read_text(), index.read_text())
    indexer.synchronize(index, tmp_path, "1.1.0", independent=True, dry_run=True)
    assert (project.read_text(), index.read_text()) == before


def test_static_metadata_commit_does_not_reorder_fingerprint_inputs(tmp_path):
    import hashlib

    repo = repository(tmp_path)
    project = repo / "optimizer"
    project.mkdir()
    old = '[project]\nname="optimizer"\nversion="1.3.47"\n'
    new = old.replace("1.3.47", "1.3.48")

    def blob_id(content):
        data = content.encode()
        return hashlib.sha1(f"blob {len(data)}\0".encode() + data).hexdigest()

    low, high = sorted([blob_id(old), blob_id(new)])
    # A blob between the two metadata IDs proves the old sorter changes order.
    code = next(
        f"value = {i}\n" for i in range(10000) if low < blob_id(f"value = {i}\n") < high
    )
    (project / "pyproject.toml").write_text(old)
    (project / "code.py").write_text(code)
    commit(repo)
    stable = indexer.source_fingerprint(tmp_path, "repo/optimizer")
    (project / "pyproject.toml").write_text(new)
    commit(repo)
    assert indexer.source_fingerprint(tmp_path, "repo/optimizer") == stable
    assert stable.startswith("v2:")
    index = tmp_path / "index.toml"
    index.write_text(
        f'[[packages]]\nname="optimizer"\npath="repo/optimizer"\nversion = "1.3.48"\nsource_hash = "{stable}"\n'
    )
    indexer.verify_sources(index, tmp_path)
    indexer.synchronize(index, tmp_path, "1.3.49", independent=True)
    record = indexer.tomllib.loads(index.read_text())["packages"][0]
    assert record["version"] == "1.3.48"
    assert record["source_hash"] == stable
    (project / "code.py").write_text("actual new behavior\n")
    commit(repo)
    assert indexer.source_fingerprint(tmp_path, "repo/optimizer") != stable
