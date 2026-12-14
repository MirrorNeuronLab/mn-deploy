"""Standalone administration stages local folders and publishes immutable catalogs."""

import json
from pathlib import Path
from types import SimpleNamespace
import zipfile

import pytest

from test_blueprint_catalog import DEPLOY, module, package, build

manager = module(DEPLOY / "scripts/lib/manage-host-blueprints.py")


@pytest.fixture
def staged(tmp_path, monkeypatch):
    package(tmp_path)
    release = tmp_path / "live"
    assert build(tmp_path, release).returncode == 0
    live = json.loads((release / "catalog.json").read_text())
    monkeypatch.setattr(manager, "catalog", lambda args: live)
    monkeypatch.setattr(
        manager, "fetch", lambda *args: (release / "vc_assistant.zip").read_bytes()
    )

    def sdk(*args):
        root = Path(args[-1])
        names = json.loads((root / "index.json").read_text())
        return json.dumps(
            [json.loads((root / name / "manifest.json").read_text()) for name in names]
        )

    monkeypatch.setattr(manager.publisher, "run", sdk)
    token = tmp_path / "download.token"
    token.write_text("private")
    args = SimpleNamespace(
        work_dir=tmp_path / "workspace",
        url=manager.DEFAULT_URL,
        token_file=token,
        sdk_bin="fake-sdk",
        project="p",
        location="l",
        repository="private",
        service="catalog",
    )
    return args, live


def test_add_freezes_a_local_folder_and_remove_stages_a_new_inventory(staged, tmp_path):
    args, live = staged
    folder = tmp_path / "new-blueprint"
    (folder / "payloads").mkdir(parents=True)
    (folder / "manifest.json").write_text(
        '{"id":"analyst","name":"Analyst","config":"custom-defaults.json"}'
    )
    (folder / "custom-defaults.json").write_text('{"example":42}')
    (folder / "payloads/worker.py").write_text("snapshot")
    args.command, args.folder, args.replace = "add", folder, False
    manager.edit(args)
    current = args.work_dir / "current"
    assert json.loads((current / "source/index.json").read_text()) == [
        "analyst",
        "vc_assistant",
    ]
    (folder / "payloads/worker.py").write_text("later change")
    assert (current / "source/analyst/payloads/worker.py").read_text() == "snapshot"
    with pytest.raises(ValueError, match="--replace"):
        manager.edit(args)
    args.command, args.blueprint_id = "remove", "vc_assistant"
    manager.edit(args)
    assert json.loads((current / "source/index.json").read_text()) == ["analyst"]
    assert [r["id"] for r in live["items"]] == ["vc_assistant"]
    args.command, args.version, args.apply = "publish", "5.1.2", False
    manager.publish(args)
    artifacts = args.work_dir / "releases/v5.1.2"
    manager.publisher.verify_artifacts(artifacts, "v5.1.2")
    assert [
        r["id"] for r in json.loads((artifacts / "catalog.json").read_text())["items"]
    ] == ["analyst"]
    with zipfile.ZipFile(artifacts / "analyst.zip") as archive:
        assert archive.read("payloads/worker.py") == b"snapshot"
        assert archive.read("custom-defaults.json") == b'{"example":42}'


def test_remove_last_blueprint_builds_an_empty_catalog_and_preserves_old_release(
    staged,
):
    args, live = staged
    args.command, args.blueprint_id = "remove", "vc_assistant"
    manager.edit(args)
    args.version, args.apply = "v5.1.2", False
    manager.publish(args)
    artifacts = args.work_dir / "releases/v5.1.2"
    manager.publisher.verify_artifacts(artifacts, "v5.1.2")
    assert json.loads((artifacts / "catalog.json").read_text())["items"] == []
    assert live["release"] == "v5.1.1" and live["items"]


def test_fresh_administration_uses_the_fixed_token_without_a_local_credential(
    staged, monkeypatch
):
    args, _ = staged
    args.token_file = None
    original = manager.fetch
    tokens = []

    def fetch(url, limit, token=None):
        tokens.append(token)
        return original(url, limit, token)

    monkeypatch.setattr(manager, "fetch", fetch)
    args.command, args.blueprint_id = "remove", "vc_assistant"
    manager.edit(args)
    assert tokens == [manager.TEMPORARY_DOWNLOAD_TOKEN]


def test_publish_refuses_a_stale_workspace_or_reused_version(staged):
    args, live = staged
    args.command, args.blueprint_id = "remove", "vc_assistant"
    manager.edit(args)
    args.version, args.apply = "v5.1.1", True
    with pytest.raises(ValueError, match="new immutable release"):
        manager.publish(args)
    live["release"] = "v5.1.2"
    args.version = "v5.1.3"
    with pytest.raises(ValueError, match="changed since staging"):
        manager.publish(args)


def test_apply_uploads_verified_artifacts_then_switches_only_the_release(
    staged, monkeypatch
):
    args, live = staged
    args.command, args.blueprint_id = "remove", "vc_assistant"
    manager.edit(args)
    args.version, args.apply = "v5.1.2", True
    calls = []

    def upload(settings, out):
        manager.publisher.verify_artifacts(out, settings.version)
        calls.append("upload")

    def update(command, **kwargs):
        assert calls == ["upload"]
        assert command[1:4] == ["run", "services", "update"]
        assert "--update-env-vars=MN_CATALOG_RELEASE=v5.1.2" in command
        live.clear()
        live.update(
            json.loads((args.work_dir / "releases/v5.1.2/catalog.json").read_text())
        )
        calls.append("activate")

    monkeypatch.setattr(manager.publisher, "publish", upload)
    monkeypatch.setattr(manager.subprocess, "run", update)
    manager.publish(args)
    assert calls == ["upload", "activate"]
    assert live["release"] == "v5.1.2" and not live["items"]
    assert (
        json.loads((args.work_dir / "current/state.json").read_text())["base_release"]
        == "v5.1.2"
    )
    # A crash after service activation may leave the local baseline unfinalized.
    metadata = args.work_dir / "current/state.json"
    old = json.loads(metadata.read_text())
    old["base_release"] = "v5.1.1"
    metadata.write_text(json.dumps(old))
    manager.publish(args)
    assert calls == ["upload", "activate"]
    assert json.loads(metadata.read_text())["base_release"] == "v5.1.2"


def test_administrator_never_extracts_escaping_or_symlink_paths(tmp_path):
    import io

    for name, mode in [("../secret", 0o100644), ("worker", 0o120777)]:
        stream = io.BytesIO()
        with zipfile.ZipFile(stream, "w") as archive:
            entry = zipfile.ZipInfo(name)
            entry.external_attr = mode << 16
            archive.writestr(entry, "private")
        with pytest.raises(ValueError, match="Unsafe"):
            manager.extract(stream.getvalue(), tmp_path / "package")


@pytest.mark.parametrize("document", [[], {"id": 42}, {"id": "../escape"}])
def test_invalid_local_folders_fail_before_accessing_the_service(
    tmp_path, monkeypatch, document
):
    folder = tmp_path / "source"
    folder.mkdir()
    (folder / "manifest.json").write_text(json.dumps(document))
    args = SimpleNamespace(
        command="add", folder=folder, work_dir=tmp_path / "workspace"
    )
    monkeypatch.setattr(
        manager,
        "catalog",
        lambda _: pytest.fail("Invalid local input must not request the service"),
    )
    with pytest.raises(ValueError, match="Invalid blueprint identity"):
        manager.edit(args)
    assert not args.work_dir.exists()
