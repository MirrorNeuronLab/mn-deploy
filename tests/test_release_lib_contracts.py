"""Direct unit and security contract tests for mn-deploy/scripts/lib helpers."""

from __future__ import annotations

import hashlib
import importlib.util
import io
import json
from pathlib import Path
import runpy
import subprocess
import sys
from types import SimpleNamespace
from urllib.error import HTTPError

import pytest

LIB_DIR = Path(__file__).resolve().parents[1] / "scripts" / "lib"


def _load_lib_module(module_name: str, filename: str):
    path = LIB_DIR / filename
    spec = importlib.util.spec_from_file_location(module_name, path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    spec.loader.exec_module(module)
    return module


def test_core_cross_dockerfile_rewrites_single_stage_and_rejects_drift(
    tmp_path, monkeypatch
):
    script = LIB_DIR / "core-cross-dockerfile.py"
    valid = (
        "FROM debian:bookworm-slim AS base\n"
        "FROM docker.io/library/rust:1.100.0-slim-bookworm AS wasmtime-host\n"
        "WORKDIR /build\n"
        'RUN cargo build --locked --release --jobs "$CARGO_BUILD_JOBS"\n'
    )
    src = tmp_path / "Dockerfile.in"
    dst = tmp_path / "Dockerfile.out"
    src.write_text(valid)

    monkeypatch.setattr(sys, "argv", [str(script), str(src), str(dst)])
    runpy.run_path(str(script), run_name="__main__")
    rewritten = dst.read_text()
    assert (
        "FROM --platform=linux/arm64 docker.io/library/rust:1.100.0-slim-bookworm AS wasmtime-host"
        in rewritten
    )
    assert "x86_64-unknown-linux-gnu" in rewritten
    assert "aarch64-unknown-linux-gnu" in rewritten
    assert "/build/target/release/mn-wasmtime-runner" in rewritten

    for broken in [
        valid.replace("1.100.0", "1.99.0"),
        valid + valid,
        valid.replace(' --jobs "$CARGO_BUILD_JOBS"', ""),
    ]:
        src.write_text(broken)
        monkeypatch.setattr(sys, "argv", [str(script), str(src), str(dst)])
        with pytest.raises(SystemExit, match="cannot safely cross-compile"):
            runpy.run_path(str(script), run_name="__main__")


def test_publish_release_scripts_resumable_snapshot_and_remote_tag_fencing(
    tmp_path, monkeypatch
):
    mod = _load_lib_module(
        "mn_test_publish_release_scripts", "publish-release-scripts.py"
    )
    website_a = tmp_path / "website-a"
    website_b = tmp_path / "website-b"
    website_a.mkdir()
    website_b.mkdir()
    deploy = tmp_path / "mn-deploy"
    deploy.mkdir()

    monkeypatch.setattr(mod.release, "WEBSITE", website_a)
    current_site = {"install.sh": "sha-1", "uninstall.sh": None}
    monkeypatch.setattr(mod.release, "website_snapshot", lambda: dict(current_site))

    first = mod.prepare(deploy, "v2.1.0")
    assert first == current_site
    snap_file = mod.snapshot_path(deploy, "v2.1.0")
    assert snap_file.is_file()

    # Idempotent resume when website installers are unchanged (including absent keys).
    assert mod.prepare(deploy, "v2.1.0") == current_site

    # Drift on the live website since preparation is rejected.
    current_site["install.sh"] = "sha-mutated"
    with pytest.raises(RuntimeError, match="Website installers changed"):
        mod.prepare(deploy, "v2.1.0")
    current_site["install.sh"] = "sha-1"

    # Resuming against a different MN_WEBSITE_DIR checkout is rejected.
    monkeypatch.setattr(mod.release, "WEBSITE", website_b)
    with pytest.raises(RuntimeError, match="original MN_WEBSITE_DIR"):
        mod.saved_snapshot(snap_file)
    monkeypatch.setattr(mod.release, "WEBSITE", website_a)

    # Publish refuses when remote tag does not match local tag ref.
    checked_repos: list[Path] = []
    monkeypatch.setattr(mod.release, "check_release_repo", checked_repos.append)

    def fake_git_unpushed(_repo, *args):
        if args == ("rev-parse", "--verify", "refs/tags/v2.1.0"):
            return "deadbeef"
        if args == ("ls-remote", "--refs", "origin", "refs/tags/v2.1.0"):
            return ""
        raise AssertionError(f"unexpected git args: {args}")

    monkeypatch.setattr(mod.release, "git", fake_git_unpushed)
    with pytest.raises(RuntimeError, match="must be pushed to mn-deploy"):
        mod.publish(deploy, "v2.1.0")

    # Matching pushed tag publishes with the saved snapshot.
    published: list[tuple] = []

    def fake_git_pushed(_repo, *args):
        if args == ("rev-parse", "--verify", "refs/tags/v2.1.0"):
            return "deadbeef"
        if args == ("ls-remote", "--refs", "origin", "refs/tags/v2.1.0"):
            return "deadbeef\trefs/tags/v2.1.0"
        if args == ("rev-parse", "refs/tags/v2.1.0^{commit}"):
            return "cafebabe"
        raise AssertionError(f"unexpected git args: {args}")

    monkeypatch.setattr(mod.release, "git", fake_git_pushed)
    monkeypatch.setattr(
        mod.release,
        "publish_scripts",
        lambda d, c, prev, tag: published.append((d, c, prev, tag)),
    )
    mod.publish(deploy, "v2.1.0")
    assert published == [(deploy, "cafebabe", current_site, "v2.1.0")]

    # CLI rejects malformed release tags.
    monkeypatch.setattr(sys, "argv", ["publish-release-scripts.py", "prepare", "2.1.0"])
    with pytest.raises(SystemExit):
        mod.main()


def test_clean_artifact_registry_oci_parent_ordering_and_validation_guards(monkeypatch):
    mod = _load_lib_module("mn_test_clean_gar", "clean-artifact-registry.py")

    # SemVer / PEP 440 ordering: dev < alpha < beta < rc < final.
    ordered = [
        "1.2.0dev1",
        "1.2.0a1",
        "1.2.0-beta.1",
        "1.2.0rc1",
        "1.2.0",
        "v1.2.0+build7",
    ]
    keys = [mod.version_key(v) for v in ordered]
    assert all(k is not None for k in keys)
    assert keys[:-1] == sorted(keys[:-1])
    assert keys[-2] == keys[-1]
    assert mod.version_key("latest") is None

    # Control characters and out-of-scope prefixes are rejected.
    with pytest.raises(ValueError, match="outside"):
        mod.resource_name({"name": "projects/other/locations/us"}, "projects/mine/")
    with pytest.raises(ValueError, match="outside"):
        mod.resource_name({"name": "projects/mine/bad\nname"}, "projects/mine/")
    with pytest.raises(ValueError, match="Invalid GAR package"):
        mod.package_resource({"name": ""}, "projects/p/locations/us/repositories/r")

    repo_root = "projects/p/locations/us/repositories/r"
    full_pkg, short_pkg = mod.package_resource({"name": "team/core+ext^1"}, repo_root)
    assert full_pkg == f"{repo_root}/packages/team%2Fcore%2Bext%5E1"
    assert short_pkg == "team/core+ext^1"

    # Inventory handles virtual repositories, Docker tag cutoffs, and non-Docker version IDs.
    responses = {
        ("repositories", "list"): [
            {
                "name": "projects/p/locations/us/repositories/virt",
                "mode": "VIRTUAL_REPOSITORY",
            },
            {"name": repo_root, "mode": "STANDARD_REPOSITORY", "format": "DOCKER"},
        ],
        ("packages", "list"): [{"name": "core"}],
        ("versions", "list"): [
            {"name": f"{repo_root}/packages/core/versions/sha256:old"},
            {"name": f"{repo_root}/packages/core/versions/sha256:untagged"},
        ],
        ("tags", "list"): [
            {
                "name": f"{repo_root}/packages/core/tags/v1.0.0",
                "version": f"{repo_root}/packages/core/versions/sha256:old",
            }
        ],
    }
    monkeypatch.setattr(
        mod.subprocess,
        "run",
        lambda cmd, **_kw: SimpleNamespace(
            returncode=0, stdout=json.dumps(responses[(cmd[2], cmd[3])]), stderr=""
        ),
    )
    inv_plan, inv_skipped = mod.inventory(
        "gcloud", "p", mod.version_key("2.0.0"), False
    )
    assert [d.name for d in inv_plan] == [
        f"{repo_root}/packages/core/versions/sha256:old"
    ]
    assert len(inv_skipped) == 2

    pkg_prefix = "projects/p/locations/us/repositories/r/packages/team%2Fcore"
    child_digest = "sha256:" + "1" * 64
    parent_digest = "sha256:" + "2" * 64
    child = mod.Deletion(f"{pkg_prefix}/versions/{child_digest}", ())
    parent = mod.Deletion(f"{pkg_prefix}/versions/{parent_digest}", ("v1.0.0",))

    # Exact-resource 404 after OCI index deletion is treated as idempotent success,
    # whereas a 404 for another resource still raises.
    def fake_404_run(cmd, **_kwargs):
        target = cmd[4]
        if target == child.name:
            return SimpleNamespace(
                returncode=1,
                stdout="",
                stderr=f'{{"code": 5, "message": "{child.name} was not found"}}',
            )
        return SimpleNamespace(
            returncode=1,
            stdout="",
            stderr='{"code": 5, "message": "other resource was not found"}',
        )

    monkeypatch.setattr(mod.subprocess, "run", fake_404_run)
    mod.delete_version("gcloud", child, "p")
    with pytest.raises(mod.GcloudDeleteError):
        mod.delete_version("gcloud", parent, "p")

    # Cross-package parent manifest hints in stderr are never trusted.
    monkeypatch.setattr(
        mod.subprocess,
        "run",
        lambda *_a, **_kw: SimpleNamespace(
            returncode=1,
            stdout="",
            stderr=f"manifest has referenced parents: evil/pkg/manifests/{parent_digest}",
        ),
    )
    with pytest.raises(mod.GcloudDeleteError) as cross_exc:
        mod.delete_version("gcloud", child, "p")
    assert cross_exc.value.parent is None

    # Same-package parent hint IS extracted accurately.
    monkeypatch.setattr(
        mod.subprocess,
        "run",
        lambda *_a, **_kw: SimpleNamespace(
            returncode=1,
            stdout="",
            stderr=f"manifest has referenced parents: team/core/manifests/{parent_digest}",
        ),
    )
    with pytest.raises(mod.GcloudDeleteError) as same_exc:
        mod.delete_version("gcloud", child, "p")
    assert same_exc.value.parent == parent.name

    # Same-package OCI parent in confirmed plan is automatically promoted ahead of child.
    deleted_order: list[str] = []

    def fake_oci_delete(_bin, item, _proj, *, delete_tags=True):
        assert delete_tags is True
        if item.name == child.name and parent.name not in deleted_order:
            raise mod.GcloudDeleteError(
                "blocked by parent",
                parent=parent.name,
            )
        deleted_order.append(item.name)

    monkeypatch.setattr(
        mod,
        "inventory",
        lambda *_a, **_kw: (
            [child, parent],
            ["projects/p/locations/us/repositories/virt: virtual"],
        ),
    )
    monkeypatch.setattr(mod, "delete_version", fake_oci_delete)
    monkeypatch.setattr("builtins.input", lambda _prompt="": "YES")
    assert mod.main(["-v", "2.0.0", "--project", "p-1"]) == 0
    assert deleted_order == [parent.name, child.name]

    # Unconfirmed parent outside the plan aborts immediately without deleting the parent.
    unconfirmed_parent = f"{pkg_prefix}/versions/sha256:" + "9" * 64
    monkeypatch.setattr(mod, "inventory", lambda *_a, **_kw: ([child], []))
    monkeypatch.setattr(
        mod,
        "delete_version",
        lambda *_a, **_kw: (_ for _ in ()).throw(
            mod.GcloudDeleteError("blocked", parent=unconfirmed_parent)
        ),
    )
    with pytest.raises(RuntimeError, match="outside the confirmed deletion plan"):
        mod.main(["-v", "2.0.0", "--project", "p-1"])


def test_clean_artifact_registry_recognizes_canonical_pep440_dot_dev_releases():
    """PEP 440 canonicalizes dev releases as `X.Y.Z.devN` in GAR Python repositories."""
    mod = _load_lib_module("mn_test_clean_gar_pep440", "clean-artifact-registry.py")
    dev_key = mod.version_key("1.2.0.dev1")
    final_key = mod.version_key("1.2.0")
    assert dev_key is not None and dev_key < final_key
    assert dev_key == mod.version_key("1.2.0dev1")
    assert dev_key < mod.version_key("1.2.0.dev10") < mod.version_key("1.2.0a1")
    for unknown in ("1.2.0.dev", "1.2.0.dev.1", "1.2.0.development1", "1.2.0.1"):
        assert mod.version_key(unknown) is None


def test_verify_generic_release_validates_checksums_magic_bytes_and_skill_names():
    mod = _load_lib_module(
        "mn_test_verify_generic_release", "verify-generic-release.py"
    )

    def make_store(files: dict[str, bytes]):
        with_hashes = dict(files)
        for name, payload in files.items():
            with_hashes[f"{name}.sha256"] = (
                f"{hashlib.sha256(payload).hexdigest()}  {name}\n".encode("ascii")
            )
        return with_hashes

    # SDK and web-ui-server verify every target architecture artifact.
    sdk_store = make_store(
        {
            f"{cmd}-{target}": f"bin-{cmd}-{target}".encode()
            for target in mod.TARGETS
            for cmd in ("mn-sdk", "mn-runtime", "mn-native-sdk-grpc")
        }
    )
    mod.verify("sdk", sdk_store.__getitem__)

    web_store = make_store(
        {f"mn-web-ui-server-{target}": b"server" for target in mod.TARGETS}
    )
    mod.verify("web-ui-server", web_store.__getitem__)

    # Motifs verification succeeds with matching sha256 and fails on empty or tampered payload.
    motifs_store = make_store({"mn-motifs.tar.gz": b"tar-bytes"})
    mod.verify("motifs", motifs_store.__getitem__)

    empty_store = make_store({"mn-motifs.tar.gz": b""})
    with pytest.raises(ValueError, match="Empty published artifact"):
        mod.verify("motifs", empty_store.__getitem__)

    tampered = dict(motifs_store)
    tampered["mn-motifs.tar.gz"] = b"corrupted"
    with pytest.raises(ValueError, match="Invalid published checksum"):
        mod.verify("motifs", tampered.__getitem__)

    # Skills-wasm requires valid component header, unique safe names, and matching manifest sha256.
    valid_component = b"\0asm\x0d\0\x01\0payload"
    digest = hashlib.sha256(valid_component).hexdigest()
    skills_store = make_store(
        {
            "components.json": json.dumps(
                [{"name": "doc_reader", "sha256": digest}]
            ).encode(),
            "doc_reader.wasm": valid_component,
        }
    )
    mod.verify("skills-wasm", skills_store.__getitem__)

    # Core Wasm module (version 1 instead of component version 0x0d) is rejected.
    core_module = b"\0asm\x01\0\0\0payload"
    bad_wasm_store = make_store(
        {
            "components.json": json.dumps(
                [
                    {
                        "name": "doc_reader",
                        "sha256": hashlib.sha256(core_module).hexdigest(),
                    }
                ]
            ).encode(),
            "doc_reader.wasm": core_module,
        }
    )
    with pytest.raises(ValueError, match="Invalid skill component"):
        mod.verify("skills-wasm", bad_wasm_store.__getitem__)

    # Path-traversal or duplicate skill names are rejected.
    for bad_entries in [
        [{"name": "../escape", "sha256": digest}],
        [{"name": "dup", "sha256": digest}, {"name": "dup", "sha256": digest}],
        [],
    ]:
        store = make_store(
            {
                "components.json": json.dumps(bad_entries).encode(),
                "dup.wasm": valid_component,
            }
        )
        with pytest.raises(ValueError):
            mod.verify("skills-wasm", store.__getitem__)


def test_publish_computer_use_app_redacts_subprocess_errors_and_guards_immutability(
    tmp_path, monkeypatch
):
    mod = _load_lib_module("mn_test_publish_pc_use", "publish-computer-use-app.py")

    # Notarization auth precedence and partial-credential rejection.
    assert mod.notarization_auth(
        {"MN_NOTARY_KEYCHAIN_PROFILE": "corp-profile", "KEY": "ignored"}
    ) == ["--keychain-profile", "corp-profile"]
    key_file = tmp_path / "AuthKey.p8"
    key_file.write_text("dummy")
    assert mod.notarization_auth(
        {"KEY": str(key_file), "KEY_ID": "KID1", "ISSUER": "ISS1"}
    ) == ["--key", str(key_file.resolve()), "--key-id", "KID1", "--issuer", "ISS1"]
    assert mod.notarization_auth(
        {
            "APPLE_ID": "dev@example.com",
            "APPLE_APP_SPECIFIC_PASSWORD": "app-pw",
            "APPLE_TEAM_ID": "TEAM123456",
        }
    ) == [
        "--apple-id",
        "dev@example.com",
        "--password",
        "app-pw",
        "--team-id",
        "TEAM123456",
    ]
    with pytest.raises(ValueError, match="KEY, KEY_ID and ISSUER"):
        mod.notarization_auth({"KEY": str(key_file), "KEY_ID": "KID1"})
    with pytest.raises(ValueError, match="notarization credentials"):
        mod.notarization_auth({})

    # Subprocess failures and timeouts must never echo secret arguments or stderr tokens.
    monkeypatch.setattr(
        mod.subprocess,
        "run",
        lambda *_a, **_kw: SimpleNamespace(
            returncode=2, stdout="secret-stdout", stderr="super-secret-password"
        ),
    )
    with pytest.raises(RuntimeError) as exc_info:
        mod.run(
            ["xcrun", "notarytool", "--password", "super-secret-password"],
            label="Notary",
        )
    assert "super-secret-password" not in str(exc_info.value)
    assert "Notary failed (exit 2)" in str(exc_info.value)

    monkeypatch.setattr(
        mod.subprocess,
        "run",
        lambda *_a, **_kw: (_ for _ in ()).throw(
            subprocess.TimeoutExpired(cmd=["notarytool", "secret-token"], timeout=10)
        ),
    )
    with pytest.raises(RuntimeError) as timeout_exc:
        mod.run(["notarytool", "secret-token"], label="Notary wait")
    assert "secret-token" not in str(timeout_exc.value)
    assert "timed out" in str(timeout_exc.value)

    # Signing identity matches only the exact team ID.
    monkeypatch.setattr(
        mod,
        "run",
        lambda *_a, **_kw: (
            '  1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Developer ID Application: Other (WRONGT1234)"\n'
            '  2) BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB "Developer ID Application: Otter (TEAM123456)"\n'
        ),
    )
    assert mod.signing_identity({}, "TEAM123456") == "B" * 40
    assert (
        mod.signing_identity(
            {"MN_COMPUTER_USE_SIGNING_IDENTITY": "Explicit"}, "TEAM123456"
        )
        == "Explicit"
    )
    with pytest.raises(RuntimeError, match="No Developer ID Application"):
        mod.signing_identity({}, "MISSING999")

    # Immutable GAR upload detects byte conflicts when an existing artifact differs.
    archive = tmp_path / "mirrorneuron-pc-use-arm64.zip"
    archive.write_bytes(b"local-signed-archive")

    class FakeDist:
        TEAM_ID = "TEAM123456"
        BUNDLE_ID = "ai.mirrorneuron.pcuse"
        APP_NAME = "MirrorNeuronPCUse.app"
        PACKAGE = "mirrorneuron-pc-use"
        MAX_ARCHIVE = 1024 * 1024

        @staticmethod
        def asset_name(arch):
            return f"mirrorneuron-pc-use-{arch}.zip"

        @staticmethod
        def release_version():
            return "1.0.0"

        @staticmethod
        def download_url(filename, **_scope):
            return f"https://gar.invalid/{filename}"

        @staticmethod
        def download(url, dest, _limit):
            if url.endswith(".json"):
                raise HTTPError(url, 404, "Not Found", hdrs=None, fp=io.BytesIO())
            # Remote zip already exists with different bytes!
            Path(dest).write_bytes(b"conflicting-remote-bytes")

    monkeypatch.setattr(mod, "verify_zip", lambda *_a, **_kw: {"sha256": "ok"})
    args = SimpleNamespace(
        output_dir=tmp_path,
        project="p",
        location="us-central1",
        repository="r",
        gcloud="gcloud",
    )
    with pytest.raises(RuntimeError, match="Immutable GAR artifact differs"):
        mod.publish(args, FakeDist, "arm64")
