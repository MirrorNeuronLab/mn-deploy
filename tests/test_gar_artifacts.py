"""The GAR artifact contract: what each publisher uploads, and how install.sh finds it."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys

import pytest

from test_release_contract import commit, git, indexer, repository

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
        SCRIPTS / "publish.sh",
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
        result = run(tmp_path, SCRIPTS / "publish.sh", component, "--version", "latest")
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
        SCRIPTS / "publish.sh",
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
        SCRIPTS / "publish.sh",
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
        SCRIPTS / "publish.sh",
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


def test_sdk_wheel_is_never_bumped_alone(tmp_path, capsys):
    repo = repository(tmp_path)
    project = repo / "pyproject.toml"
    project.write_text('[project]\nname = "mn-sdk"\nversion = "0.1.1"\n')
    (repo / "code.py").write_text("old\n")
    commit(repo)
    index = tmp_path / "index.toml"
    index.write_text(
        '[[packages]]\nname = "mn-sdk"\npath = "repo"\nversion = "0.1.1"\nauto_version = false\n'
    )
    indexer.synchronize(index, tmp_path, "9.9.9", independent=True)
    recorded = index.read_text()
    (repo / "code.py").write_text("new\n")
    commit(repo)
    indexer.synchronize(index, tmp_path, "9.9.9", independent=True)
    assert 'version = "0.1.1"' in project.read_text()
    assert index.read_text() == recorded
    assert "bump it to publish" in capsys.readouterr().err
    # A deliberate bump of the project (with its Rust workspace) is published as is.
    project.write_text('[project]\nname = "mn-sdk"\nversion = "0.2.0"\n')
    commit(repo)
    indexer.synchronize(index, tmp_path, "9.9.9", independent=True)
    assert 'version = "0.2.0"' in index.read_text()


def test_sdk_entry_follows_its_project_version():
    data = indexer.tomllib.loads(
        (DEPLOY / "package-index/python-packages.toml").read_text()
    )
    entry = next(p for p in data["packages"] if p["name"] == "mn-sdk")
    assert entry["path"] == "mn-sdk/python" and entry["auto_version"] is False
    pin = next(
        line
        for line in (DEPLOY / "install.sh").read_text().splitlines()
        if line.startswith("MN_DEFAULT_SDK_VERSION=")
    )
    assert (
        pin
        == f'MN_DEFAULT_SDK_VERSION="${{MN_DEFAULT_SDK_VERSION:-v{entry["version"]}}}"'
    )


def test_install_reads_every_artifact_from_public_gar():
    source = (DEPLOY / "install.sh").read_text()
    for pin in ("MN_DEFAULT_MOTIFS_VERSION", "MN_DEFAULT_SKILLS_WASM_VERSION"):
        assert f'{pin}="${{{pin}:-v' in source
    # The web UI proxy and the motif catalog come from GAR generic packages first.
    assert 'mn_gar_generic_file "$command" "$tag" "$asset" "$dest" quiet' in source
    assert "mn_gar_generic_file mn-motifs" in source
    # The authoring wheel comes from the public pip index.
    assert '"mn-sdk==${version#v}"' in source
    assert "MN_SKILLS_WASM_BASE_URL=" in source
