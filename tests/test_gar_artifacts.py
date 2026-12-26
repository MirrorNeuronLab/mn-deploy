"""The GAR artifact contract: what each publisher uploads, and how install.sh finds it."""

import hashlib
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys

import pytest

from test_release_contract import commit, git, indexer, repository
from test_update_changed_components import repair as updater

DEPLOY = Path(__file__).resolve().parents[1]
SCRIPTS = DEPLOY / "scripts"
COMPONENT = b"\0asm\x0d\x00\x01\x00payload"


def run(cwd, *args, **env):
    return subprocess.run(
        [str(arg) for arg in args],
        cwd=cwd,
        env={**os.environ, "MN_SKILLS_PYTHON": sys.executable, **env},
        capture_output=True,
        text=True,
        timeout=30,
    )


@pytest.mark.parametrize(
    ("component", "expected"),
    [
        (
            "motifs",
            [
                "us-central1/mirrorneuron-public-packages/mirrorneuron-binaries/mn-motifs@v1.2.3/mn-motifs.tar.gz"
            ],
        ),
        (
            "skills-wasm",
            [
                "us-central1/mirrorneuron-public-packages/mirrorneuron-binaries/mn-skills-wasm@v1.2.3/components.json"
            ],
        ),
        (
            "web-ui-server",
            [
                f"us-central1/mirrorneuron-public-packages/mirrorneuron-binaries/mn-web-ui-server@v1.2.3/mn-web-ui-server-{target}"
                for target in (
                    "aarch64-apple-darwin",
                    "x86_64-apple-darwin",
                    "aarch64-unknown-linux-gnu",
                    "x86_64-unknown-linux-gnu",
                )
            ],
        ),
    ],
)
def test_generic_publishers_only_plan_without_apply(component, expected, tmp_path):
    # A failing gcloud proves the plan never reaches the registry.
    gcloud = tmp_path / "gcloud"
    gcloud.write_text("#!/bin/sh\nexit 99\n")
    gcloud.chmod(0o755)
    result = run(
        tmp_path,
        SCRIPTS / "publish/publish-component.sh",
        component,
        "--version",
        "1.2.3",
        MN_GCLOUD_BIN=str(gcloud),
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.splitlines() == expected
    assert [p.name for p in tmp_path.iterdir()] == ["gcloud"]


def test_generic_publishers_reject_an_invalid_version(tmp_path):
    for component in ("motifs", "skills-wasm", "web-ui-server"):
        result = run(
            tmp_path,
            SCRIPTS / "publish/publish-component.sh",
            component,
            "--version",
            "latest",
        )
        assert result.returncode != 0


def skill_build(directory, entries):
    directory.mkdir()
    pins = []
    for name, data in entries.items():
        (directory / f"{name}.wasm").write_bytes(data)
        pins.append(
            dict(
                name=name,
                type="wit",
                source="skill",
                version="1.0.0",
                sha256=hashlib.sha256(data).hexdigest(),
            )
        )
    (directory / "components.json").write_text(json.dumps(pins))
    return pins


def test_skill_components_stage_with_their_manifest_and_checksums(tmp_path):
    build = tmp_path / "build"
    skill_build(build, {"one_skill": COMPONENT, "two_skill": COMPONENT + b"2"})
    out = tmp_path / "out"
    result = run(
        tmp_path,
        SCRIPTS / "publish/publish-component.sh",
        "skills-wasm",
        "--version",
        "v1.2.3",
        "--artifacts",
        build,
        "--output",
        out,
    )
    assert result.returncode == 0, result.stderr
    assert sorted(p.name for p in out.iterdir()) == [
        "components.json",
        "components.json.sha256",
        "one_skill.wasm",
        "one_skill.wasm.sha256",
        "two_skill.wasm",
        "two_skill.wasm.sha256",
    ]
    for wasm in out.glob("*.wasm"):
        assert (out / f"{wasm.name}.sha256").read_text().split()[0] == hashlib.sha256(
            wasm.read_bytes()
        ).hexdigest()


@pytest.mark.parametrize("defect", ["digest", "core-module"])
def test_skill_components_reject_a_manifest_mismatch(defect, tmp_path):
    build = tmp_path / "build"
    pins = skill_build(build, {"one_skill": COMPONENT})
    if defect == "digest":
        (build / "one_skill.wasm").write_bytes(COMPONENT + b"changed")
    else:
        module = b"\0asm\x01\x00\x00\x00"
        (build / "one_skill.wasm").write_bytes(module)
        pins[0]["sha256"] = hashlib.sha256(module).hexdigest()
        (build / "components.json").write_text(json.dumps(pins))
    result = run(
        tmp_path,
        SCRIPTS / "publish/publish-component.sh",
        "skills-wasm",
        "--version",
        "v1.2.3",
        "--artifacts",
        build,
        "--output",
        tmp_path / "out",
    )
    assert result.returncode != 0
    assert "one_skill.wasm" in result.stderr


def test_motifs_archive_a_pinned_commit(tmp_path):
    motifs = tmp_path / "mn-motifs"
    motifs.mkdir()
    git(motifs, "init", "-q")
    (motifs / "index.json").write_text("{}\n")
    commit(motifs)
    pinned = git(motifs, "rev-parse", "HEAD")
    (motifs / "index.json").write_text('{"later": true}\n')
    commit(motifs)
    out = tmp_path / "out"
    result = run(
        tmp_path,
        SCRIPTS / "publish/publish-component.sh",
        "motifs",
        "--version",
        "v1.0.0",
        "--ref",
        pinned,
        "--output",
        out,
        MN_MOTIFS_SOURCE_ROOT=str(tmp_path),
    )
    assert result.returncode == 0, result.stderr
    listing = subprocess.run(
        ["tar", "-xzOf", out / "mn-motifs.tar.gz", "index.json"],
        capture_output=True,
        text=True,
        check=True,
    )
    assert listing.stdout == "{}\n"
    digest = hashlib.sha256((out / "mn-motifs.tar.gz").read_bytes()).hexdigest()
    assert (out / "mn-motifs.tar.gz.sha256").read_text().split()[0] == digest


def generic_args():
    return argparse.Namespace(
        project="project",
        location="us-central1",
        client_repository="binaries",
        gcloud="gcloud",
    )


def test_changed_skills_retry_reuses_original_bytes_across_plans(tmp_path, monkeypatch):
    repo = repository(tmp_path)
    (repo / "source.py").write_text("original")
    commit(repo)
    component = dict(
        kind="skills-wasm",
        repo=repo.name,
        version="v1.0.1",
        previous="v1.0.0",
        tree=git(repo, "rev-parse", "HEAD^{tree}"),
    )
    first, second = tmp_path / "cache/first", tmp_path / "cache/second"
    first.mkdir(parents=True)
    second.mkdir()
    original_run = updater.run
    calls = []

    def fake_run(*command, **kwargs):
        if command[0] == "git":
            return original_run(*command, **kwargs)
        calls.append(command)
        if "--output" in command:
            assert "--apply" not in command
            out = Path(command[command.index("--output") + 1])
            skill_build(out, {"one_skill": COMPONENT})
            for path in list(out.iterdir()):
                path.with_name(path.name + ".sha256").write_text(
                    hashlib.sha256(path.read_bytes()).hexdigest()
                )
        else:
            assert "--apply" in command and "--ref" not in command
            artifacts = Path(command[command.index("--artifacts") + 1])
            assert (artifacts / "one_skill.wasm").read_bytes() == COMPONENT
            if len(calls) == 2:
                raise RuntimeError("upload interrupted")

    monkeypatch.setattr(updater, "run", fake_run)
    with pytest.raises(RuntimeError, match="upload interrupted"):
        updater.publish_component(generic_args(), tmp_path, component, first)
    updater.publish_component(generic_args(), tmp_path, component, second)
    assert ["--output" in call for call in calls] == [True, False, False]
    (first / "skills-wasm-artifacts/one_skill.wasm").write_bytes(b"damaged")
    with pytest.raises(RuntimeError, match="Cached generic artifacts changed"):
        updater.publish_component(generic_args(), tmp_path, component, second)
    assert len(calls) == 3


@pytest.mark.parametrize("mismatch", [None, "source", "registry", "legacy"])
def test_changed_release_reuses_only_matching_verified_publication(
    tmp_path, monkeypatch, mismatch
):
    args = generic_args()
    component = dict(
        kind="skills-wasm", repo="mn-skills", version="v1.0.1", tree="source"
    )
    record = {**component, "registry": updater.generic_registry(args)}
    if mismatch == "source":
        record["tree"] = "different"
    elif mismatch == "registry":
        record["registry"] = {**record["registry"], "project": "different"}
    elif mismatch == "legacy":
        del record["registry"]
    first, second = tmp_path / "first", tmp_path / "second"
    first.mkdir()
    second.mkdir()
    updater.write_json(first / "skills-wasm-published.json", record)
    calls = []
    monkeypatch.setattr(
        updater, "run", lambda *command, **kwargs: calls.append(command)
    )
    assert updater.reuse_published_generic(args, component, second) == (
        mismatch is None
    )
    assert len(calls) == (1 if mismatch is None else 0)
    if mismatch is None:
        assert calls[0][1] == SCRIPTS / "lib/verify-generic-release.py"

        def fail(*command, **kwargs):
            raise RuntimeError("invalid remote checksum")

        monkeypatch.setattr(updater, "run", fail)
        with pytest.raises(RuntimeError, match="invalid remote checksum"):
            updater.reuse_published_generic(args, component, second)


@pytest.mark.parametrize("suffix", ["ready", "published"])
def test_changed_generic_sources_advance_past_reserved_versions(tmp_path, suffix):
    ready = (
        tmp_path
        / "mn-deploy/dist/component-updates/previous"
        / f"skills-wasm-{suffix}.json"
    )
    ready.parent.mkdir(parents=True)
    component = dict(version="v1.0.1", tree="original")
    updater.write_json(
        ready, dict(component=component) if suffix == "ready" else component
    )
    assert (
        updater.available_generic_version(
            tmp_path, "skills-wasm", "v1.0.1", "original", indexer
        )
        == "v1.0.1"
    )
    assert (
        updater.available_generic_version(
            tmp_path, "skills-wasm", "v1.0.1", "changed", indexer
        )
        == "v1.0.2"
    )


def test_sdk_wheel_gets_the_next_patch_version_when_changed(tmp_path):
    repo = repository(tmp_path)
    project = repo / "pyproject.toml"
    project.write_text('[project]\nname = "mn-sdk"\nversion = "0.1.1"\n')
    (repo / "code.py").write_text("old\n")
    commit(repo)
    index = tmp_path / "index.toml"
    fingerprint = indexer.source_fingerprint(tmp_path, "repo")
    index.write_text(
        '[[packages]]\nname = "mn-sdk"\npath = "repo"\nversion = "0.1.1"\n'
        f'source_hash = "{fingerprint}"\n'
    )
    indexer.synchronize(index, tmp_path, "9.9.9", independent=True)
    assert 'version = "0.1.1"' in index.read_text()
    (repo / "code.py").write_text("new\n")
    commit(repo)
    indexer.synchronize(
        index, tmp_path, "9.9.9", independent=True, write_projects=False
    )
    assert 'version = "0.1.2"' in index.read_text()
    assert 'version = "0.1.1"' in project.read_text()  # written only after publishing


def test_sdk_release_sets_one_version_in_python_and_rust(tmp_path):
    sdk = tmp_path / "mn-sdk"
    (sdk / "python").mkdir(parents=True)
    (sdk / "rust").mkdir()
    (sdk / "python/pyproject.toml").write_text(
        '[project]\nname = "mn-sdk"\nversion = "0.1.1"\n'
        'dependencies = ["mn-sdk-ext-local-tracing>=0.1.1"]\n'
    )
    (sdk / "rust/Cargo.toml").write_text(
        '[package]\nname = "mn-sdk"\nversion.workspace = true\n\n'
        "[workspace]\nmembers = []\n\n"
        '[workspace.package]\nversion = "0.1.1"\nedition = "2024"\n'
    )
    (sdk / "rust/Cargo.lock").write_text(
        'version = 4\n\n[[package]]\nname = "mn-sdk"\nversion = "0.1.1"\n'
        '\n[[package]]\nname = "thirdparty"\nversion = "0.1.1"\n'
        'source = "registry+https://github.com/rust-lang/crates.io-index"\n'
    )
    files = updater.sdk_version_files(sdk, "0.1.2")
    assert set(files) == {"python/pyproject.toml", "rust/Cargo.toml", "rust/Cargo.lock"}
    assert 'version = "0.1.2"' in files["python/pyproject.toml"]
    assert ">=0.1.1" in files["python/pyproject.toml"]
    rust = updater.tomllib.loads(files["rust/Cargo.toml"])
    assert rust["workspace"]["package"]["version"] == "0.1.2"
    locked = {
        p["name"]: p["version"]
        for p in updater.tomllib.loads(files["rust/Cargo.lock"])["package"]
    }
    assert locked == {"mn-sdk": "0.1.2", "thirdparty": "0.1.1"}


def test_restore_package_keeps_other_planned_bumps():
    original = (
        '# header\n[[packages]]\nname = "a"\nversion = "1.0.0"\n\n'
        '[[packages]]\nname = "mn-sdk"\nversion = "0.1.1"\n'
    )
    prepared = original.replace("1.0.0", "1.0.1").replace("0.1.1", "0.1.2")
    restored = updater.restore_package(prepared, original, "mn-sdk")
    packages = updater.tomllib.loads(restored)["packages"]
    assert [p["version"] for p in packages] == ["1.0.1", "0.1.1"]
    assert restored.startswith("# header\n")


def test_sdk_entry_follows_its_project_version():
    data = indexer.tomllib.loads(
        (DEPLOY / "package-index/python-packages.toml").read_text()
    )
    entry = next(p for p in data["packages"] if p["name"] == "mn-sdk")
    assert entry["path"] == "mn-sdk/python" and "auto_version" not in entry
    pin = next(
        line
        for line in (DEPLOY / "install.sh").read_text().splitlines()
        if line.startswith("MN_DEFAULT_SDK_VERSION=")
    )
    assert (
        pin
        == f'MN_DEFAULT_SDK_VERSION="${{MN_DEFAULT_SDK_VERSION:-v{entry["version"]}}}"'
    )


def test_synapse_is_published_but_no_installer_installs_it():
    data = indexer.tomllib.loads(
        (DEPLOY / "package-index/python-packages.toml").read_text()
    )
    entry = next(p for p in data["packages"] if p["name"] == "synapsy")
    assert entry["installer_groups"] == [] and entry["binary_default"] is False
    for name in ("install.sh", "install_dev.sh", "install.ps1"):
        assert "synaps" not in (DEPLOY / name).read_text().lower(), name


def test_install_reads_every_artifact_from_public_gar():
    source = (DEPLOY / "install.sh").read_text()
    for pin in ("MN_DEFAULT_MOTIFS_VERSION", "MN_DEFAULT_SKILLS_WASM_VERSION"):
        assert f'{pin}="${{{pin}:-v' in source
    # The web UI proxy and the motif catalog come from GAR generic packages, and
    # MirrorNeuron artifacts are never downloaded from GitHub Releases.
    assert (
        'mn_gar_generic_file "$command" "$tag" "$asset" "$dest" || return 1' in source
    )
    assert "github.com/MirrorNeuronLab/$repo/releases" not in source
    assert "mn_gar_generic_file mn-motifs" in source
    # The authoring wheel comes from the public pip index.
    assert '"mn-sdk==${version#v}"' in source
    assert "MN_SKILLS_WASM_BASE_URL=" in source


def install_function(source, name):
    start = source.index(f"function {name}() {{")
    return source[start : source.index("\n}\n", start) + 3]


@pytest.mark.parametrize(
    ("served", "status", "fallback"),
    [("good", 0, False), ("missing", 0, True), ("corrupt", 1, False)],
)
def test_motifs_fall_back_only_when_the_package_is_missing(
    tmp_path, served, status, fallback
):
    source = (DEPLOY / "install.sh").read_text()
    payload = tmp_path / "payload"
    payload.write_text("catalog\n")
    digest = hashlib.sha256(payload.read_bytes()).hexdigest()
    (tmp_path / "bin").mkdir()
    curl = tmp_path / "bin/curl"
    curl.write_text(f"""#!/usr/bin/env bash
for arg; do case "$arg" in https://*) url=$arg ;; esac; prev=$arg; done
out=${{@: -1}}
[ {served!r} = missing ] && exit 22
case "$url" in
*.sha256:download*) echo "{"0" * 64 if served == "corrupt" else digest}  f" >"$out" ;;
*) cp {str(payload)!r} "$out" ;;
esac
""")
    curl.chmod(0o755)
    script = (
        'print_error() { echo "error: $*" >&2; }\n'
        'mn_sdk_release_file() { echo fallback >"$2"; }\n'
        + install_function(source, "mn_gar_generic_file")
        + install_function(source, "mn_fetch_motifs")
        + f"mn_fetch_motifs v1.0.0 v0.1.1 {str(tmp_path / 'out')!r}\n"
    )
    result = run(
        tmp_path, "bash", "-c", script, PATH=f"{tmp_path / 'bin'}:{os.environ['PATH']}"
    )
    assert result.returncode == status, result.stderr
    if status == 0:
        expected = "fallback\n" if fallback else "catalog\n"
        assert (tmp_path / "out").read_text() == expected
    else:
        assert "Invalid checksum for mn-motifs" in result.stderr
