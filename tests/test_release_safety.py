"""Release preparation, artifact completeness and production rollback boundaries."""

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tomllib

import pytest

from test_release_contract import commit, git, indexer, repository
from test_update_changed_components import repair


DEPLOY = Path(__file__).resolve().parents[1]
SCRIPTS = DEPLOY / "scripts"


def test_core_cross_build_keeps_tagged_runtime_stages_and_rejects_unknown_layout(
    tmp_path,
):
    dockerfile = tmp_path / "Dockerfile"
    result = tmp_path / "cross.Dockerfile"
    source = (DEPLOY.parent / "MirrorNeuron/Dockerfile").read_text()
    dockerfile.write_text(source)
    command = [
        sys.executable,
        str(SCRIPTS / "lib/core-cross-dockerfile.py"),
        str(dockerfile),
        str(result),
    ]
    built = subprocess.run(command, capture_output=True, text=True)
    assert built.returncode == 0, built.stderr
    converted = result.read_text()
    assert "FROM --platform=linux/arm64" in converted
    assert "libc6-dev-amd64-cross" in converted
    assert "x86_64-unknown-linux-gnu" in converted
    assert (
        converted.split("FROM ${PYTHON_IMAGE}", 1)[1]
        == source.split("FROM ${PYTHON_IMAGE}", 1)[1]
    )
    dockerfile.write_text(source.replace("AS wasmtime-host", "AS changed"))
    failed = subprocess.run(command, capture_output=True, text=True)
    assert failed.returncode != 0
    assert "cannot safely cross-compile" in failed.stderr


@pytest.fixture
def sdk_workspace(tmp_path):
    sdk = repository(tmp_path, "mn-sdk")
    membrane = repository(tmp_path, "Membrane")
    deploy = repository(tmp_path, "mn-deploy")
    for relative, source in {
        "python/pyproject.toml": '[project]\nname = "mn-sdk"\nversion = "0.1.1"\n',
        "python/code.py": "old Python\n",
        "rust/Cargo.toml": '[workspace]\nmembers = []\n[workspace.package]\nversion = "0.1.1"\n',
        "rust/Cargo.lock": 'version = 4\n\n[[package]]\nname = "mn-sdk"\nversion = "0.1.1"\n',
        "rust/code.rs": "old Rust\n",
    }.items():
        target = sdk / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(source)
    (membrane / "membrane").mkdir()
    (membrane / "membrane/source.rs").write_text("old Membrane\n")
    commit(sdk)
    commit(membrane)
    source_paths = ["mn-sdk/rust", "Membrane/membrane"]
    fingerprint = indexer.source_fingerprint(
        tmp_path, "mn-sdk/python", source_paths=source_paths
    )
    (deploy / "package-index").mkdir()
    (deploy / "package-index/python-packages.toml").write_text(
        '[[packages]]\nname = "mn-sdk"\npath = "mn-sdk/python"\nversion = "0.1.1"\n'
        f"source_paths = {json.dumps(source_paths)}\nsource_hash = {json.dumps(fingerprint)}\n"
    )
    settings = {
        "INSTALL": "v2.0.0",
        "INSTALL_SUPPORT": "v2.0.0",
        "AGENT_PACKAGE_INDEX": "v2.0.0",
        "CORE": "v1.4.1",
        "SDK": "v0.1.1",
    }
    (deploy / "install.sh").write_text(
        "".join(
            f'MN_DEFAULT_{k}_VERSION="${{MN_DEFAULT_{k}_VERSION:-{v}}}"\n'
            for k, v in settings.items()
        )
    )
    (deploy / "docker-compose.yml").write_text("services: {}\n")
    commit(deploy)
    return tmp_path


@pytest.mark.parametrize(
    "relative", ["mn-sdk/rust/code.rs", "Membrane/membrane/source.rs"]
)
def test_native_sdk_inputs_select_one_release_and_survive_version_preparation(
    sdk_workspace, relative
):
    root = sdk_workspace
    path = root / relative
    path.write_text("new native behavior\n")
    commit(root / Path(relative).parts[0])
    plan = repair.plan(root, {"python", "sdk"})
    sdk = plan["components"][0]
    assert sdk["kind"] == "sdk" and sdk["version"] == "v0.1.2"
    assert sdk["dependencies"] == {
        "Membrane": git(root / "Membrane", "rev-parse", "HEAD")
    }
    index = root / "mn-deploy/package-index/python-packages.toml"
    index.write_text(plan["index"])
    for name, source in sdk["files"].items():
        (root / "mn-sdk" / name).write_text(source)
    indexer.verify_sources(index, root, worktree=True)
    commit(root / "mn-sdk")
    indexer.synchronize(index, root, "9.0.0", independent=True)
    assert tomllib.loads(index.read_text())["packages"][0]["version"] == "0.1.2"
    assert (
        tomllib.loads((root / "mn-sdk/rust/Cargo.toml").read_text())["workspace"][
            "package"
        ]["version"]
        == "0.1.2"
    )


def test_changed_sdk_publisher_stages_pinned_native_dependencies(
    sdk_workspace, monkeypatch, tmp_path
):
    root = sdk_workspace
    (root / "mn-sdk/rust/code.rs").write_text("new behavior\n")
    commit(root / "mn-sdk")
    component = repair.plan(root, {"python", "sdk"})["components"][0]
    original = repair.run
    observed = []

    def run(*command, **kwargs):
        if command[0] == "bash":
            staged = Path(kwargs["env"]["MN_SDK_SOURCE_ROOT"])
            assert (
                staged / "Membrane/membrane/source.rs"
            ).read_text() == "old Membrane\n"
            assert (
                tomllib.loads((staged / "mn-sdk/rust/Cargo.toml").read_text())[
                    "workspace"
                ]["package"]["version"]
                == "0.1.2"
            )
            if "--output" in command:
                output = Path(command[command.index("--output") + 1])
                output.mkdir()
                assert "--apply" not in command
                for target in repair.module("verify-generic-release.py").TARGETS:
                    for name in ("mn-sdk", "mn-runtime", "mn-native-sdk-grpc"):
                        asset = output / f"{name}-{target}"
                        asset.write_bytes(b"original native build")
                        asset.with_name(asset.name + ".sha256").write_text(
                            hashlib.sha256(asset.read_bytes()).hexdigest()
                        )
                observed.append("build")
            else:
                assert "--artifacts" in command and "--apply" in command
                observed.append("upload")
            return
        return original(*command, **kwargs)

    monkeypatch.setattr(repair, "run", run)
    repair.publish_component(
        type(
            "Args",
            (),
            dict(gcloud="fake", project="p", location="l", client_repository="r"),
        )(),
        root,
        component,
        tmp_path,
    )
    assert observed == ["build", "upload"]


def release_functions(path):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text((SCRIPTS / "release.sh").read_text().split('\ncase "${1:-}" in')[0])


def test_generic_retry_reuses_original_build_until_all_uploads_verify(tmp_path):
    deploy = tmp_path / "mn-deploy"
    functions = deploy / "scripts/functions.sh"
    release_functions(functions)
    publisher = deploy / "scripts/publish/publish-component.sh"
    publisher.parent.mkdir()
    log = tmp_path / "calls"
    complete = tmp_path / "complete"
    publisher.write_text("""#!/bin/bash
set -eu
while [ "$#" -gt 0 ]; do
  case "$1" in
  --output) output="$2"; shift ;;
  --artifacts) artifacts="$2"; shift ;;
  esac
  shift
done
if [ -n "${output:-}" ]; then
  echo build >> "$CALLS"
  mkdir -p "$output"
  echo original > "$output/payload"
else
  [ "$(cat "$artifacts/payload")" = original ]
  echo upload >> "$CALLS"
  [ "${FAIL_UPLOAD:-N}" != Y ] || exit 42
  touch "$COMPLETE"
fi
""")
    publisher.chmod(0o755)
    shell = """source "$1"
PUBLISH_PYTHON=fake_python
fake_python() { [ -f "$COMPLETE" ]; }
publish_generic_component sdk v0.1.2
"""
    env = {**os.environ, "CALLS": str(log), "COMPLETE": str(complete)}
    command = ["bash", "-c", shell, "test", str(functions)]
    failed = subprocess.run(
        command, env={**env, "FAIL_UPLOAD": "Y"}, capture_output=True, text=True
    )
    assert failed.returncode == 42, failed.stderr
    for _ in range(2):
        success = subprocess.run(command, env=env, capture_output=True, text=True)
        assert success.returncode == 0, success.stderr
    assert log.read_text().splitlines() == ["build", "upload", "upload"]


def test_aggregate_preparation_commits_matching_sdk_versions_without_pushing(
    sdk_workspace,
):
    root = sdk_workspace
    sdk = root / "mn-sdk"
    (sdk / "python/code.py").write_text("new Python\n")
    commit(sdk)
    deploy = root / "mn-deploy"
    functions = deploy / "scripts/functions.sh"
    release_functions(functions)
    for name in ("python-package-index.py", "release-contract.py"):
        target = deploy / "scripts/lib" / name
        target.parent.mkdir(exist_ok=True)
        shutil.copyfile(SCRIPTS / "lib" / name, target)
    result = subprocess.run(
        [
            "bash",
            "-c",
            """source "$1"
PUBLISH_PYTHON="$2" VERSION=9.0.0 TAG=v9.0.0 MN_RELEASE_BASELINE=""
REPOSITORIES=(mn-sdk)
update_installer_pins() { :; }
prepare_install_support_snapshot() {
  mkdir -p "$DEPLOY_DIR/install_support/$TAG"
  cp "$DEPLOY_DIR/docker-compose.yml" "$DEPLOY_DIR/install_support/$TAG/docker-compose.yml"
}
prepare_release_metadata
""",
            "test",
            str(functions),
            sys.executable,
        ],
        capture_output=True,
        text=True,
    )
    assert result.returncode == 0, result.stderr
    assert not git(sdk, "status", "--porcelain")
    assert (
        tomllib.loads((sdk / "rust/Cargo.toml").read_text())["workspace"]["package"][
            "version"
        ]
        == "0.1.2"
    )
    assert (
        tomllib.loads((sdk / "python/pyproject.toml").read_text())["project"]["version"]
        == "0.1.2"
    )
    assert "0.1.2" in (sdk / "rust/Cargo.lock").read_text()
    # There is no origin: any premature push would have failed this preparation.


def test_gate_checks_a_candidate_index_before_source_builds(sdk_workspace, tmp_path):
    root = sdk_workspace
    (root / "mn-sdk/rust/code.rs").write_text("new native behavior\n")
    commit(root / "mn-sdk")
    deploy = root / "mn-deploy"
    for source in (
        SCRIPTS / "release/check-runtime.sh",
        SCRIPTS / "release/common.sh",
        SCRIPTS / "lib/python-package-index.py",
    ):
        target = deploy / "scripts" / source.relative_to(SCRIPTS)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
    (root / "mn-client-support").mkdir()
    (root / "mn-client-support/Cargo.lock").touch()
    tools = tmp_path / "tools"
    tools.mkdir()
    cargo = tools / "cargo"
    cargo.write_text(
        "#!/bin/sh\n"
        "if env | grep -Eq '^MN_BLUEPRINT_(SOURCE|LOCAL|REPO|HOST_URL)='; then exit 43; fi\n"
        "exit 42\n"
    )
    cargo.chmod(0o755)
    env = {
        **os.environ,
        "PATH": f"{tools}:{os.environ['PATH']}",
        "MN_VALIDATION_PYTHON": sys.executable,
        "MN_WASMTIME_BIN": sys.executable,
        "MN_BLUEPRINT_SOURCE": "local",
        "MN_BLUEPRINT_LOCAL": str(tmp_path / "caller-catalog"),
        "MN_BLUEPRINT_REPO": "caller/blueprints",
        "MN_BLUEPRINT_HOST_URL": "https://catalog.invalid",
    }
    command = ["bash", str(deploy / "scripts/release/check-runtime.sh")]
    planned = subprocess.run(command, env=env, capture_output=True, text=True)
    assert planned.returncode == 42, planned.stderr
    frozen = subprocess.run(
        command,
        env={
            **env,
            "MN_RELEASE_INDEX_FILE": str(deploy / "package-index/python-packages.toml"),
        },
        capture_output=True,
        text=True,
    )
    assert (
        frozen.returncode == 1
        and "Source changed after version preparation" in frozen.stderr
    )


def test_kept_build_folder_rebuilds_local_crates_and_drops_old_rust_versions(
    tmp_path,
):
    release = tmp_path / "mn-deploy/scripts/release"
    release.mkdir(parents=True)
    shutil.copyfile(SCRIPTS / "release/common.sh", release / "common.sh")
    old_version = tmp_path / "mn-deploy/dist/build-cache/example/0.0.1/debug"
    old_version.mkdir(parents=True)
    crate = tmp_path / "crate"
    (crate / "helper/src").mkdir(parents=True)
    (crate / "src").mkdir()
    (crate / "Cargo.toml").write_text(
        '[package]\nname = "example"\nversion = "1.0.0"\nedition = "2021"\n'
        '[dependencies]\nhelper = { path = "helper" }\n'
    )
    (crate / "helper/Cargo.toml").write_text(
        '[package]\nname = "helper"\nversion = "1.0.0"\nedition = "2021"\n'
    )
    (crate / "src/main.rs").write_text('fn main() { println!("{}", helper::TEXT); }\n')
    source = crate / "helper/src/lib.rs"
    script = """
      set -euo pipefail
      source "$1"
      cache=$(release_build_cache example)
      cargo clean --locked --release --target-dir "$cache" $(local_crate_options .)
      cargo build --quiet --locked --release --offline --target-dir "$cache"
      "$cache/release/example"
    """

    def build(text):
        source.write_text(f'pub const TEXT: &str = "{text}";\n')
        # An archived checkout can carry dates from before the previous build.
        os.utime(source, (1, 1))
        result = subprocess.run(
            ["bash", "-c", script, "bash", str(release / "common.sh")],
            cwd=crate,
            capture_output=True,
            text=True,
        )
        assert result.returncode == 0, result.stderr
        return result.stdout.strip()

    source.touch()
    subprocess.run(["cargo", "generate-lockfile", "--offline"], cwd=crate, check=True)
    assert build("first") == "first"
    assert build("second") == "second"
    assert not old_version.exists()


def test_local_crate_options_exclude_pinned_packages(tmp_path):
    (tmp_path / "Cargo.lock").write_text(
        '[[package]]\nname = "ours"\nversion = "1.0.0"\ndependencies = [\n "theirs",\n]\n\n'
        '[[package]]\nname = "theirs"\nversion = "1.0.0"\nsource = "registry+https://example.test"\n\n'
        '[[package]]\nname = "also-ours"\nversion = "1.0.0"\n'
    )
    result = subprocess.run(
        ["bash", "-c", 'source "$1"; local_crate_options "$2"', "bash"]
        + [str(SCRIPTS / "release/common.sh"), str(tmp_path)],
        capture_output=True,
        text=True,
        check=True,
    )
    assert result.stdout.split() == ["-p", "ours", "-p", "also-ours"]


def generic_verifier():
    spec = importlib.util.spec_from_file_location(
        "verify_generic", SCRIPTS / "lib/verify-generic-release.py"
    )
    loaded = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(loaded)
    return loaded


@pytest.mark.parametrize("kind", ["sdk", "web-ui-server", "motifs", "skills-wasm"])
def test_generic_verification_requires_every_payload_and_checksum(kind):
    verifier = generic_verifier()
    if kind == "sdk":
        files = {
            f"{name}-{target}": b"native"
            for target in verifier.TARGETS
            for name in ("mn-sdk", "mn-runtime", "mn-native-sdk-grpc")
        }
    elif kind == "web-ui-server":
        files = {f"mn-web-ui-server-{target}": b"native" for target in verifier.TARGETS}
    elif kind == "motifs":
        files = {"mn-motifs.tar.gz": b"catalog"}
    else:
        wasm = b"\0asm\x0d\0\x01\0payload"
        files = {
            "one.wasm": wasm,
            "components.json": json.dumps(
                [dict(name="one", sha256=hashlib.sha256(wasm).hexdigest())]
            ).encode(),
        }
    for name, data in list(files.items()):
        files[name + ".sha256"] = hashlib.sha256(data).hexdigest().encode()
    verifier.verify(kind, files.__getitem__)
    for name in files:
        with pytest.raises((KeyError, ValueError)):
            verifier.verify(
                kind, {k: v for k, v in files.items() if k != name}.__getitem__
            )
    damaged = dict(files)
    damaged[next(iter(files))] = b"changed published bytes"
    with pytest.raises(ValueError, match="checksum"):
        verifier.verify(kind, damaged.__getitem__)


@pytest.mark.parametrize("activate", [False, True, "stop-failure"])
def test_failed_binary_upgrade_restores_files_and_stops_owned_services(
    tmp_path, activate
):
    home = tmp_path / "runtime home"
    binary = home / "venv/bin"
    binary.mkdir(parents=True)
    log = tmp_path / "calls"
    runtime = binary / "mn-runtime"
    runtime.write_text(
        f'#!/bin/sh\n[ -f "{home}/venv/old" ] || exit 90\nprintf "%s\\n" "$1" >> "{log}"\n'
        + ('[ "$1" != stop ] || exit 13\n' if activate == "stop-failure" else "")
    )
    runtime.chmod(0o755)
    (home / "venv/old").write_text("previous wheel")
    (home / "docker-compose.env").write_text("previous settings\n")
    (home / "install_metadata.json").write_text('{"installation_id":"preserve"}\n')
    (home / "client-current").symlink_to("old-generation")
    shell = """source "$1"
INSTALL_DIR="$2" VENV_DIR="$2/venv" INSTALL_METADATA_FILE="$2/install_metadata.json"
BIN_DIR="$2/bin"
mn_reset_release_lock() { :; }
mn_stop_runtime_containers_for_reinstall() { :; }
podman() { [ "$1" != image ] || return 0; }
mn_binary_begin_install
rm "$INSTALL_DIR/client-current"
ln -s new-generation "$INSTALL_DIR/client-current"
if [ "$3" = Y ]; then
  mn_binary_activate_install
  mkdir -p "$VENV_DIR"
  echo replacement > "$VENV_DIR/new"
  echo replacement > "$INSTALL_DIR/docker-compose.env"
fi
exit 17
"""
    result = subprocess.run(
        [
            "bash",
            "-c",
            shell,
            "test",
            str(DEPLOY / "install.sh"),
            str(home),
            "Y" if activate else "N",
        ],
        capture_output=True,
        text=True,
    )
    assert result.returncode == (1 if activate == "stop-failure" else 17), (
        result.stdout + result.stderr
    )
    assert (home / "venv/old").read_text() == "previous wheel"
    assert not (home / "venv/new").exists()
    assert (home / "docker-compose.env").read_text() == "previous settings\n"
    assert (home / "client-current").readlink() == Path("old-generation")
    assert not list(home.glob(".release-install.*"))
    assert (log.read_text().splitlines() if log.exists() else []) == (
        ["status", "stop", "start"] if activate else []
    )
