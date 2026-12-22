"""Offline tests for copying a released client triplet into the iOS bundle."""

import hashlib
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import sys
from types import SimpleNamespace

import pytest


SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"


def load(name):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / "lib" / name)
    loaded = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(loaded)
    return loaded


publisher = load("publish-clients-to-ios.py")
release = load("release-changed-components.py")
REGISTRY = dict(
    project="test-project", location="test-location", repository="test-repo"
)


@pytest.fixture
def app(tmp_path, monkeypatch):
    monkeypatch.delenv("MN_IOS_APP_DIR", raising=False)
    root = tmp_path / "otterdesk-ios-app"
    dest = root / "OtterDesk/Resources/Client"
    dest.mkdir(parents=True)
    for name in publisher.CLIENTS.values():
        (dest / name).write_bytes(b"previous release")
    (dest / "LICENSE").write_text("retain this file")
    return root


def release_bytes(package, version):
    return publisher.COMPONENT_HEADER + f"{package}:{version}".encode()


@pytest.mark.parametrize("invalid", [None, "checksum", "header", "download"])
def test_copy_verifies_all_three_before_replacing(app, monkeypatch, invalid):
    called = []
    versions = dict.fromkeys(publisher.CLIENTS, "v2.0.4")

    def fetch(project, location, repository, package, version, name):
        assert (project, location, repository) == tuple(REGISTRY.values())
        assert version == versions[package]
        called.append((package, name))
        data = release_bytes(package, version)
        if package == "mn-api":
            if invalid == "download":
                raise OSError("download failed")
            if invalid == "header":
                data = b"invalid component header"
            if invalid == "checksum" and name.endswith(".sha256"):
                return b"0" * 64
        return (
            hashlib.sha256(data).hexdigest().encode()
            if name.endswith(".sha256")
            else data
        )

    monkeypatch.setattr(publisher, "fetch_artifact", fetch)
    dest = publisher.destination(app)
    if invalid:
        with pytest.raises((OSError, ValueError)):
            publisher.publish(app, versions, **REGISTRY)
        assert all(
            (dest / name).read_bytes() == b"previous release"
            for name in publisher.CLIENTS.values()
        )
    else:
        publisher.publish(app, versions, **REGISTRY)
        for package, name in publisher.CLIENTS.items():
            assert (dest / name).read_bytes() == release_bytes(
                package, versions[package]
            )
        assert len(called) == 6
    assert sorted(p.name for p in dest.iterdir()) == sorted(
        [*publisher.CLIENTS.values(), "LICENSE"]
    )


def test_changed_release_uses_final_installer_client_pins(app, monkeypatch):
    workspace = app.parent / "mirror-neuron-set"
    installer = "\n".join(
        f'{setting}="${{{setting}:-v2.0.{index}}}"'
        for index, setting in enumerate(release.CLIENT_SETTINGS, 1)
    )
    seen = []

    def publish(root, versions, **registry):
        seen.append((root, versions, registry))

    monkeypatch.setattr(publisher, "publish", publish)
    monkeypatch.setattr(release, "module", lambda name: publisher)
    args = SimpleNamespace(
        project=REGISTRY["project"],
        location=REGISTRY["location"],
        client_repository=REGISTRY["repository"],
    )
    release.publish_clients_to_ios(args, workspace, installer)
    assert seen == [
        (app, dict(zip(release.CLIENT_REPOS, ("v2.0.1", "v2.0.2", "v2.0.3"))), REGISTRY)
    ]


def test_aggregate_ios_resume_runs_only_local_publication(tmp_path, app):
    scripts = tmp_path / "mn-deploy/scripts"
    (scripts / "lib").mkdir(parents=True)
    (scripts / "release").mkdir()
    (scripts.parent / "install.sh").write_text(
        'MN_DEFAULT_INSTALL_VERSION="${MN_DEFAULT_INSTALL_VERSION:-v2.0.4}"\n'
    )
    shutil.copy2(SCRIPTS / "release.sh", scripts / "release.sh")
    shutil.copy2(SCRIPTS / "release/common.sh", scripts / "release/common.sh")
    (scripts / "lib/publish-clients-to-ios.py").write_text(
        "import sys\nprint('IOS:', ' '.join(sys.argv[1:3]))\n"
    )
    # Any accidental website, artifact, or runtime phase fails in this fixture.
    env = {
        **os.environ,
        "MN_PUBLISH_PYTHON": sys.executable,
        "MN_IOS_APP_DIR": str(app),
        "PYTHONDONTWRITEBYTECODE": "1",
    }
    result = subprocess.run(
        [
            "bash",
            scripts / "release.sh",
            "all",
            "-v",
            "2.0.4",
            "--apply",
            "--publish-scripts",
            "--publish-clients-to-ios",
            "--resume-from",
            "publish-clients-to-ios",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert result.returncode == 0, result.stderr
    assert "IOS: check v2.0.4" in result.stdout
    assert "IOS: publish v2.0.4" in result.stdout
    assert "completed successfully" in result.stdout


@pytest.mark.parametrize("command", ["all", "changed"])
def test_ios_copy_requires_apply(command):
    result = subprocess.run(
        ["bash", SCRIPTS / "release.sh", command, "--plan", "--publish-clients-to-ios"],
        env={**os.environ, "MN_PUBLISH_PYTHON": sys.executable},
        capture_output=True,
        text=True,
        check=False,
    )
    assert result.returncode != 0
    assert "--publish-clients-to-ios requires --apply" in result.stderr


def test_changed_release_can_refresh_existing_pins(app, tmp_path, monkeypatch):
    workspace = tmp_path / "mirror-neuron-set"
    planned = dict(
        core="v2.0.3",
        runtime="v2.0.3",
        original_index="packages = []",
        packages=[],
        components=[],
        dirty=[],
        installer="current pinned installer",
    )
    calls = []
    monkeypatch.setattr(release, "plan", lambda *args, **kwargs: planned)
    monkeypatch.setattr(release, "ensure_sources", lambda *args: None)
    monkeypatch.setattr(
        release,
        "publish_clients_to_ios",
        lambda args, workspace, installer: calls.append((workspace, installer)),
    )
    args = SimpleNamespace(
        apply=True,
        only=["clients"],
        no_web_ui_server=False,
        publish_clients_to_ios=True,
    )
    release.update(args, workspace, tmp_path / "cache")
    assert calls == [(workspace, planned["installer"])]


def test_failed_changed_ios_copy_retains_pending_release(tmp_path, monkeypatch):
    calls = []
    pending = tmp_path / "pending-release.json"
    pending.write_text("{}")
    planned = {"support": "v2.0.4", "installer": "new client pins", "metadata": {}}
    state = {"plan": planned, "previous_projects": {}}
    args = SimpleNamespace(
        publish_scripts=False,
        publish_clients_to_ios=True,
        remove_old_versions=False,
    )
    monkeypatch.setattr(release, "check_release_repo", lambda *args: None)
    monkeypatch.setattr(release, "deploy_changes", lambda planned: {})
    monkeypatch.setattr(release, "finish", lambda *args: calls.append("finish"))
    monkeypatch.setattr(release, "commit_and_push", lambda *args: calls.append("push"))

    def fail(*args):
        calls.append("copy")
        raise OSError("download failed")

    monkeypatch.setattr(release, "publish_clients_to_ios", fail)
    with pytest.raises(OSError, match="download failed"):
        release.complete_release(args, tmp_path, pending, state)
    assert pending.exists()
    assert calls == ["finish", "push", "copy"]
    monkeypatch.setattr(
        release, "publish_clients_to_ios", lambda *args: calls.append("copy")
    )
    release.complete_release(args, tmp_path, pending, state)
    assert not pending.exists()
    assert calls == ["finish", "push", "copy", "finish", "push", "copy"]
