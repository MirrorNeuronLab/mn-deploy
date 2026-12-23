"""A frozen release is published only if every byte is still the reviewed one."""

import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
from types import SimpleNamespace
import zipfile

import pytest

LIB = Path(__file__).resolve().parents[1] / "scripts/lib"


def module(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), LIB / name)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


publisher = module("publish-blueprints.py")
generic = module("verify-generic-release.py")


@pytest.fixture
def release(tmp_path):
    stage, out = tmp_path / "stage", tmp_path / "out"
    out.mkdir()
    for name in ("alpha", "beta"):
        (stage / name / "payloads").mkdir(parents=True)
        (stage / name / "manifest.json").write_text("{}")
        (stage / name / "payloads/run.sh").write_text("#!/bin/sh\n")
        (stage / name / "payloads/run.sh").chmod(0o755)
    sdk = tmp_path / "sdk"
    sdk.write_text(
        """#!/bin/sh\nprintf '[{"id":"alpha","category":"R&D / Labs"},{"id":"beta"}]'\n"""
    )
    sdk.chmod(0o755)
    publisher.assemble(stage, ["alpha", "beta"], out, "v1.2.3", sdk, {"by": "test"})
    return out


def test_an_untouched_release_verifies(release):
    publisher.verify_artifacts(release, "v1.2.3")
    items = json.loads((release / "catalog.json").read_text())["items"]
    assert [row["category_slug"] for row in items] == ["r-d-labs", "general"]
    with zipfile.ZipFile(release / "alpha.zip") as bundle:
        mode = bundle.getinfo("payloads/run.sh").external_attr >> 16
    assert mode & 0o777 == 0o755


def edit_catalog(release, change):
    path = release / "catalog.json"
    data = json.loads(path.read_text())
    change(data)
    path.write_text(json.dumps(data))
    (release / "catalog.json.sha256").write_text(publisher.digest(path) + "\n")


@pytest.mark.parametrize(
    "tamper",
    [
        lambda out: (out / "alpha.zip").write_bytes(b"other"),
        lambda out: (out / "provenance.json").write_text("{}"),
        lambda out: (out / "beta.zip.sha256").write_text("0" * 64),
        lambda out: (out / "beta.zip.sha256").unlink(),
        lambda out: (out / "extra.txt").write_text("x"),
        lambda out: edit_catalog(out, lambda d: d.update(release="v9.9.9")),
        lambda out: edit_catalog(out, lambda d: d["items"].pop()),
        lambda out: edit_catalog(out, lambda d: d["items"].append(d["items"][0])),
        lambda out: edit_catalog(out, lambda d: d["items"][0].update(id="../alpha")),
        lambda out: edit_catalog(
            out, lambda d: d["items"][0]["artifact"].update(size_bytes=1)
        ),
    ],
)
def test_any_change_after_review_blocks_publication(release, tamper):
    tamper(release)
    with pytest.raises(ValueError):
        publisher.verify_artifacts(release, "v1.2.3")


ARGS = SimpleNamespace(
    project="p", location="l", repository="private", version="v1.2.3"
)


def gcloud(monkeypatch, release, *, corrupt=None):
    calls = []
    monkeypatch.setattr(publisher, "run", lambda *args: '{"bindings":[]}')

    def execute(command, check):
        assert check
        calls.append(command[3])
        options = dict(item[2:].split("=", 1) for item in command if "=" in item)
        if command[3] == "download":
            target = Path(options["destination"]) / options["name"]
            shutil.copyfile(release / options["name"], target)
            if options["name"] == corrupt:
                target.write_bytes(b"an earlier release")

    monkeypatch.setattr(publisher, "subprocess", SimpleNamespace(run=execute))
    return calls


def test_every_published_file_is_read_back(monkeypatch, release):
    calls = gcloud(monkeypatch, release)
    publisher.publish(ARGS, release)
    assert calls == ["upload"] + ["download"] * len(list(release.iterdir()))


def test_a_version_that_already_holds_other_bytes_is_refused(monkeypatch, release):
    gcloud(monkeypatch, release, corrupt="beta.zip")
    with pytest.raises(ValueError, match="beta.zip; choose a new release version"):
        publisher.publish(ARGS, release)


def test_a_public_project_is_refused_before_uploading(monkeypatch, release):
    calls = gcloud(monkeypatch, release)
    public = '{"bindings":[{"members":["user:a","allAuthenticatedUsers"]}]}'
    monkeypatch.setattr(
        publisher, "run", lambda *args: public if "projects" in args else "{}"
    )
    with pytest.raises(ValueError, match="project has public IAM"):
        publisher.publish(ARGS, release)
    assert calls == []


COMPONENT = b"\0asm\x0d\0\x01\0body"


def registry(**changes):
    """An in-memory release; the checker only ever sees fetched bytes."""
    entry = {"name": "a", "sha256": hashlib.sha256(COMPONENT).hexdigest()}
    files = {
        "components.json": json.dumps([entry]).encode(),
        "a.wasm": COMPONENT,
        "mn-motifs.tar.gz": b"x",
        **changes,
    }

    def fetch(name):
        if name.endswith(".sha256") and name not in files:
            digest = hashlib.sha256(files[name.removesuffix(".sha256")]).hexdigest()
            return digest.encode() + b"  file\n"
        return files[name]

    return fetch


def entries(*items):
    return json.dumps(list(items)).encode()


def test_complete_generic_releases_verify():
    generic.verify("skills-wasm", registry())
    generic.verify("motifs", registry())


@pytest.mark.parametrize(
    "kind,changes",
    [
        ("motifs", {"mn-motifs.tar.gz": b""}),
        ("motifs", {"mn-motifs.tar.gz.sha256": b""}),
        ("motifs", {"mn-motifs.tar.gz.sha256": b"0" * 64}),
        ("skills-wasm", {"components.json": b"[]"}),
        ("skills-wasm", {"components.json": b"{}"}),
        ("skills-wasm", {"components.json": entries({"name": "../a", "sha256": ""})}),
        ("skills-wasm", {"components.json": entries({"name": "a", "sha256": "0"})}),
        ("skills-wasm", {"a.wasm": b"\0asm\x01\0\0\0core"}),
    ],
)
def test_incomplete_generic_releases_are_refused(kind, changes):
    with pytest.raises(ValueError):
        generic.verify(kind, registry(**changes))


def test_every_platform_binary_is_required():
    seen = []

    def fetch(name):
        seen.append(name)
        if name == "mn-runtime-x86_64-unknown-linux-gnu":
            raise OSError("404")
        body = b"bin"
        return (
            hashlib.sha256(body).hexdigest().encode()
            if name.endswith(".sha256")
            else body
        )

    with pytest.raises(OSError):
        generic.verify("sdk", fetch)
    assert "mn-sdk-aarch64-apple-darwin" in seen
