"""Offline package, access-control and installer contracts for hosted blueprints."""

import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import zipfile

import pytest

DEPLOY = Path(__file__).resolve().parents[1]


def module(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


publisher = module(DEPLOY / "scripts/lib/publish-blueprints.py")
service = module(DEPLOY / "services/blueprint-catalog/app.py")


def package(tmp_path):
    source = tmp_path / "sources/vc_assistant"
    source.mkdir(parents=True)
    for relative, data in {
        "manifest.json": '{"id":"vc_assistant","version":"5.1.1"}',
        "payloads/domain/worker.py": "def run(): return 42\n",
        "payloads/wasm/policy.wasm": "compiled",
        "config/default.json": "{}",
        "config/overwrite.json": "private override",
        "payloads/.env": "PRIVATE_TOKEN=private",
        "payloads/__pycache__/worker.pyc": "cached",
        "tests/test_worker.py": "private test",
        "wasm/policy.py": "private authoring source",
        "README.md": "Runtime instructions",
    }.items():
        file = source / relative
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(data)
    for args in [
        ("init", "-q"),
        ("add", "."),
        (
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.test",
            "commit",
            "-qm",
            "fixture",
        ),
    ]:
        subprocess.run(["git", "-C", source, *args], check=True)
    inventory = tmp_path / "inventory.json"
    inventory.write_text('["vc_assistant"]')
    sdk = tmp_path / "sdk"
    sdk.write_text(
        '#!/bin/sh\nprintf \'[{"id":"vc_assistant","name":"VC Assistant","category":"Finance"}]\'\n'
    )
    sdk.chmod(0o755)
    return source, inventory, sdk


def build(tmp_path, output, *extra):
    return subprocess.run(
        [
            sys.executable,
            DEPLOY / "scripts/lib/publish-blueprints.py",
            "--version",
            "5.1.1",
            "--source-dir",
            tmp_path / "sources",
            "--inventory",
            tmp_path / "inventory.json",
            "--sdk-bin",
            tmp_path / "sdk",
            "--output",
            output,
            *extra,
        ],
        capture_output=True,
        text=True,
    )


def test_packages_are_reproducible_and_omit_development_and_private_inputs(tmp_path):
    package(tmp_path)
    for out in (tmp_path / "one", tmp_path / "two"):
        result = build(tmp_path, out)
        assert result.returncode == 0, result.stderr
    first, second = tmp_path / "one", tmp_path / "two"
    assert {p.name: p.read_bytes() for p in first.iterdir()} == {
        p.name: p.read_bytes() for p in second.iterdir()
    }
    with zipfile.ZipFile(first / "vc_assistant.zip") as archive:
        assert archive.namelist() == [
            "README.md",
            "config/default.json",
            "manifest.json",
            "payloads/domain/worker.py",
            "payloads/wasm/policy.wasm",
        ]
    doc = json.loads((first / "catalog.json").read_text())
    assert doc["release"] == "v5.1.1"
    assert [r["id"] for r in doc["items"]] == ["vc_assistant"]
    assert doc["items"][0]["category_slug"] == "finance"
    assert (
        doc["items"][0]["artifact"]["sha256"]
        == hashlib.sha256((first / "vc_assistant.zip").read_bytes()).hexdigest()
    )


def test_dirty_sources_require_an_unpublishable_preview(tmp_path):
    source, _, _ = package(tmp_path)
    (source / "payloads/domain/worker.py").write_text("changed")
    assert "uncommitted changes" in build(tmp_path, tmp_path / "blocked").stderr
    assert not (tmp_path / "blocked").exists()
    assert build(tmp_path, tmp_path / "preview", "--working-tree").returncode == 0
    result = build(tmp_path, tmp_path / "upload", "--working-tree", "--apply")
    assert result.returncode != 0 and "cannot be combined" in result.stderr


def test_release_refuses_runtime_symlinks(tmp_path):
    source, _, _ = package(tmp_path)
    (source / "payloads/credential.json").symlink_to(tmp_path / "outside")
    result = build(tmp_path, tmp_path / "out", "--working-tree")
    assert result.returncode != 0 and "symlink" in result.stderr


class Socket:
    def __init__(self, request):
        self.input = io.BytesIO(request)
        self.output = io.BytesIO()

    def makefile(self, *_):
        return self.input

    def sendall(self, data):
        self.output.write(data)


def request(store, path, token=None):
    headers = f"Authorization: Bearer {token}\r\n" if token else ""
    sock = Socket(f"GET {path} HTTP/1.0\r\n{headers}\r\n".encode())
    service.handler(store)(sock, ("127.0.0.1", 1), object())
    head, body = sock.output.getvalue().split(b"\r\n\r\n", 1)
    return int(head.split()[1]), body


def test_service_serves_metadata_and_authenticates_every_bundle(tmp_path):
    package(tmp_path)
    assert build(tmp_path, tmp_path / "release").returncode == 0
    store = service.Store.__new__(service.Store)
    store.release = "v5.1.1"
    store.download_token = "secret" * 8
    store.temporary_download_token = service.TEMPORARY_DOWNLOAD_TOKEN
    store._catalog = None
    store.read = lambda name, limit: (tmp_path / "release" / name).read_bytes()
    status, body = request(store, "/v1/catalog")
    assert status == 200 and b"worker.py" not in body and b"secret" not in body
    path = "/v1/releases/v5.1.1/bundles/vc_assistant.zip"
    assert request(store, path)[0] == 401
    assert request(store, path, "wrong")[0] == 401
    assert request(store, path, store.temporary_download_token)[0] == 200
    assert request(store, path, store.download_token) == (
        200,
        (tmp_path / "release/vc_assistant.zip").read_bytes(),
    )
    assert (
        request(
            store,
            "/v1/releases/v5.1.1/bundles/../provenance.json",
            store.download_token,
        )[0]
        == 404
    )
    assert (
        request(store, path.replace("v5.1.1", "v5.1.2"), store.download_token)[0] == 404
    )
    (tmp_path / "release/vc_assistant.zip").write_bytes(b"tampered")
    assert request(store, path, store.download_token)[0] == 503


def test_publisher_refuses_a_public_gar_repository(monkeypatch, tmp_path):
    monkeypatch.setattr(
        publisher, "run", lambda *args: '{"bindings":[{"members":["allUsers"]}]}'
    )

    class Args:
        project = "project"
        location = "us-central1"
        repository = "public"

    with pytest.raises(ValueError, match="public IAM"):
        publisher.publish(Args(), tmp_path)


@pytest.mark.parametrize(
    ("mode", "expected"),
    [("binary", "github"), ("local", "local"), ("github", "local")],
)
def test_catalog_defaults_follow_production_and_development(mode, expected, tmp_path):
    shell = 'source "$1"; MN_INSTALL_MODE="$2"; mn_configure_blueprint_catalog; printf "%s" "$MN_BLUEPRINT_SOURCE"'
    env = {k: v for k, v in os.environ.items() if not k.startswith("MN_BLUEPRINT_")}
    result = subprocess.run(
        ["bash", "-c", shell, "test", DEPLOY / "install.sh", mode],
        env={**env, "MN_HOME": str(tmp_path)},
        capture_output=True,
        text=True,
    )
    assert result.returncode == 0 and result.stdout == expected


def test_host_selection_is_production_only_and_validated(tmp_path):
    env = {k: v for k, v in os.environ.items() if not k.startswith("MN_BLUEPRINT_")}
    for installer, args, message in [
        (
            "install_dev.sh",
            ["--catalog", "host", "--help"],
            "production release installer",
        ),
        ("install.sh", ["--catalog", "wrong", "--help"], "github, local, or host"),
    ]:
        result = subprocess.run(
            ["bash", DEPLOY / installer, *args],
            env={**env, "MN_HOME": str(tmp_path)},
            capture_output=True,
            text=True,
        )
        assert result.returncode != 0 and message in result.stdout + result.stderr
    assert not list(tmp_path.iterdir())


def test_host_uses_the_deployed_service_by_default(tmp_path):
    shell = 'source "$1"; MN_BLUEPRINT_SOURCE=host; mn_configure_blueprint_catalog; printf "%s" "$MN_BLUEPRINT_HOST_URL"'
    env = {k: v for k, v in os.environ.items() if not k.startswith("MN_BLUEPRINT_")}
    result = subprocess.run(
        ["bash", "-c", shell, "test", DEPLOY / "install.sh"],
        env={**env, "MN_HOME": str(tmp_path)},
        capture_output=True,
        text=True,
    )
    assert (
        result.returncode == 0
        and result.stdout
        == "https://mn-blueprint-catalog-405629702817.us-central1.run.app"
    )


def test_fresh_host_installs_prepare_the_temporary_token_without_printing_it(tmp_path):
    shell = """source "$1"
MN_BLUEPRINT_SOURCE=host
unset MN_BLUEPRINT_HOST_TOKEN_FILE
mn_configure_blueprint_catalog
mn_prepare_blueprint_host_token "$2"
mn_persist_blueprint_catalog "$2/blueprint-catalog.env"
"""
    result = subprocess.run(
        ["bash", "-c", shell, "test", DEPLOY / "install.sh", tmp_path],
        capture_output=True,
        text=True,
    )
    assert result.returncode == 0, result.stderr
    token = tmp_path / "blueprint-host.token"
    assert token.read_text().strip() == service.TEMPORARY_DOWNLOAD_TOKEN
    assert token.stat().st_mode & 0o777 == 0o600
    assert service.TEMPORARY_DOWNLOAD_TOKEN not in result.stdout + result.stderr
    assert (
        f"MN_BLUEPRINT_HOST_TOKEN_FILE={token}"
        in (tmp_path / "blueprint-catalog.env").read_text()
    )


def test_explicit_host_credentials_and_github_installs_do_not_create_default_tokens(
    tmp_path,
):
    for mode, explicit in [("github", ""), ("host", "/private/custom.token")]:
        shell = 'source "$1"; MN_BLUEPRINT_SOURCE="$3"; MN_BLUEPRINT_HOST_TOKEN_FILE="$4"; mn_prepare_blueprint_host_token "$2"; test "$MN_BLUEPRINT_HOST_TOKEN_FILE" = "$4"'
        result = subprocess.run(
            [
                "bash",
                "-c",
                shell,
                "test",
                DEPLOY / "install.sh",
                tmp_path,
                mode,
                explicit,
            ],
            capture_output=True,
            text=True,
        )
        assert result.returncode == 0
    assert not list(tmp_path.iterdir())
