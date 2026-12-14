#!/usr/bin/env python3
"""Standalone hosted-blueprint administration: list, stage local folders, remove, publish."""

import argparse
from contextlib import contextmanager
import fcntl
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import stat
import subprocess
import tempfile
import time
from urllib.parse import urlparse
from urllib.request import Request, build_opener, HTTPRedirectHandler
import zipfile

LIB = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location(
    "blueprint_publisher", LIB / "publish-blueprints.py"
)
publisher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publisher)
DEFAULT_URL = "https://mn-blueprint-catalog-405629702817.us-central1.run.app"
MAX_BUNDLE = 256 << 20
TEMPORARY_DOWNLOAD_TOKEN = json.loads(
    (publisher.DEPLOY / "services/blueprint-catalog/access.json").read_text()
)["temporary_download_token"]


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *_):
        return None


def fetch(url, limit, token=None):
    parsed = urlparse(url)
    if (
        parsed.scheme != "https"
        or not parsed.hostname
        or parsed.username
        or parsed.password
        or parsed.query
        or parsed.fragment
    ):
        raise ValueError(
            "The hosted service URL must use HTTPS without credentials, query or fragment"
        )
    if token is not None and (not token or "\r" in token or "\n" in token):
        raise ValueError("Invalid hosted download token file")
    headers = {"Authorization": "Bearer " + token} if token else {}
    with build_opener(NoRedirect()).open(
        Request(url, headers=headers), timeout=120
    ) as response:
        data = response.read(limit + 1)
    if len(data) > limit:
        raise ValueError("Hosted response exceeds its size limit")
    return data


def catalog(args):
    doc = json.loads(fetch(args.url.rstrip("/") + "/v1/catalog", 4 << 20))
    if (
        doc["schema_version"] != 1
        or not publisher.VERSION.fullmatch(doc["release"])
        or not isinstance(doc["items"], list)
    ):
        raise ValueError("Invalid hosted catalog")
    names = set()
    for row in doc["items"]:
        name, artifact = row["id"], row["artifact"]
        if (
            not publisher.IDENTIFIER.fullmatch(name)
            or name in names
            or artifact["file"] != f"{name}.zip"
            or not 0 < artifact["size_bytes"] <= MAX_BUNDLE
        ):
            raise ValueError("Invalid hosted catalog identity or bundle size")
        names.add(name)
    return doc


def extract(data, target):
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        names = set()
        total = 0
        if len(archive.infolist()) > 100_000:
            raise ValueError("Too many blueprint archive entries")
        for entry in archive.infolist():
            relative = PurePosixPath(entry.filename)
            mode = entry.external_attr >> 16
            key = entry.filename.rstrip("/").lower()
            if (
                relative.is_absolute()
                or ".." in relative.parts
                or "\\" in entry.filename
                or not relative.parts
                or key in names
                or stat.S_IFMT(mode) not in (0, stat.S_IFREG, stat.S_IFDIR)
            ):
                raise ValueError("Unsafe or duplicate blueprint archive path")
            names.add(key)
            total += entry.file_size
            if total > MAX_BUNDLE:
                raise ValueError("Expanded blueprint exceeds limit")
            dest = target.joinpath(*relative.parts)
            if entry.is_dir():
                dest.mkdir(parents=True, exist_ok=True)
            else:
                dest.parent.mkdir(parents=True, exist_ok=True)
                with archive.open(entry) as source, dest.open("xb") as output:
                    shutil.copyfileobj(source, output)
                dest.chmod(0o755 if mode & 0o111 else 0o644)


@contextmanager
def lock(args):
    root = args.work_dir.resolve()
    if root == Path(root.anchor) or (
        root.exists()
        and any(root.iterdir())
        and not (root / ".managed-blueprints").is_file()
    ):
        raise ValueError(
            "Use an empty work directory or an existing managed blueprint workspace"
        )
    root.mkdir(parents=True, exist_ok=True, mode=0o700)
    (root / ".managed-blueprints").touch(mode=0o600)
    with (root / ".lock").open("a") as file:
        fcntl.flock(file, fcntl.LOCK_EX)
        yield root


def initialize(args, root):
    current = root / "current"
    if current.is_dir():
        return current
    doc = catalog(args)
    token = None
    if doc["items"]:
        token = (
            args.token_file.read_text().strip()
            if args.token_file
            else TEMPORARY_DOWNLOAD_TOKEN
        )
    with tempfile.TemporaryDirectory(dir=root, prefix=".init-") as temp:
        stage = Path(temp)
        source = stage / "source"
        source.mkdir()
        names = []
        for row in doc["items"]:
            name, artifact = row["id"], row["artifact"]
            data = fetch(
                f"{args.url.rstrip('/')}/v1/releases/{doc['release']}/bundles/{name}.zip",
                artifact["size_bytes"],
                token,
            )
            if (
                len(data) != artifact["size_bytes"]
                or hashlib.sha256(data).hexdigest() != artifact["sha256"]
            ):
                raise ValueError("Hosted bundle checksum mismatch")
            extract(data, source / name)
            names.append(name)
        publisher.write_json(source / "index.json", names)
        publisher.write_json(
            stage / "state.json",
            {"base_release": doc["release"], "base_url": args.url.rstrip("/")},
        )
        stage.rename(current)
    return current


def state(args, current):
    doc = json.loads((current / "state.json").read_text())
    if doc["base_url"] != args.url.rstrip("/"):
        raise ValueError(
            "Workspace belongs to another hosted service; use a different --work-dir"
        )
    return doc


def swap(root, candidate):
    current, backup = root / "current", root / ".previous"
    if backup.exists():
        raise ValueError(
            "A previous interrupted workspace update needs recovery from .previous"
        )
    current.rename(backup)
    try:
        candidate.rename(current)
    except BaseException:
        backup.rename(current)
        raise
    shutil.rmtree(backup)


def edit(args):
    if args.command == "add":
        folder = args.folder.expanduser().resolve()
        manifest = json.loads((folder / "manifest.json").read_text())
        name = manifest.get("id") if isinstance(manifest, dict) else None
        if args.work_dir.resolve().is_relative_to(folder):
            raise ValueError(
                "The local blueprint folder cannot contain the release workspace"
            )
    else:
        name = args.blueprint_id
    if not isinstance(name, str) or not publisher.IDENTIFIER.fullmatch(name):
        raise ValueError("Invalid blueprint identity")
    with lock(args) as root:
        current = initialize(args, root)
        state(args, current)
        names = json.loads((current / "source/index.json").read_text())
        if args.command == "add" and name in names and not args.replace:
            raise ValueError(
                "Blueprint already exists; use add --replace to stage a new snapshot"
            )
        if args.command == "remove" and name not in names:
            raise ValueError("Blueprint is absent from the staged catalog")
        with tempfile.TemporaryDirectory(dir=root, prefix=".edit-") as temp:
            candidate = Path(temp) / "candidate"
            shutil.copytree(current, candidate)
            target = candidate / "source" / name
            if target.exists():
                shutil.rmtree(target)
            names = [n for n in names if n != name]
            if args.command == "add":
                publisher.copy_package(folder, target)
                names.append(name)
            names.sort()
            publisher.write_json(candidate / "source/index.json", names)
            publisher.run(args.sdk_bin, "catalog", candidate / "source")
            swap(root, candidate)
        print(
            f"Staged {args.command}: {name}. Live release unchanged. Next: publish --version vX.Y.Z"
        )


def publish(args):
    version = "v" + args.version.removeprefix("v")
    if not publisher.VERSION.fullmatch(version):
        raise ValueError("--version must be MAJOR.MINOR.PATCH")
    with lock(args) as root:
        current = initialize(args, root)
        previous = state(args, current)
        live = catalog(args)
        existing = root / "releases" / version
        if (
            args.apply
            and live["release"] == version
            and previous["base_release"] != version
            and existing.is_dir()
            and json.loads((existing / "catalog.json").read_text()) == live
        ):
            publisher.verify_artifacts(existing, version)
            previous["base_release"] = version
            publisher.write_json(current / "state.json", previous)
            print(f"Recovered and verified already-active release {version}")
            return
        if live["release"] != previous["base_release"]:
            raise ValueError(
                "The hosted release changed since staging; use a new --work-dir to start from the latest release"
            )
        if tuple(map(int, version[1:].split("."))) <= tuple(
            map(int, live["release"][1:].split("."))
        ):
            raise ValueError("Choose a new immutable release version")
        names = json.loads((current / "source/index.json").read_text())
        releases = root / "releases"
        releases.mkdir(exist_ok=True)
        out = releases / version
        with tempfile.TemporaryDirectory(dir=releases, prefix=".build-") as temp:
            candidate = Path(temp)
            publisher.assemble(
                current / "source", names, candidate, version, args.sdk_bin, previous
            )
            if out.exists():
                if {p.name: p.read_bytes() for p in out.iterdir()} != {
                    p.name: p.read_bytes() for p in candidate.iterdir()
                }:
                    raise ValueError(
                        "This version already has different local artifacts; choose a new version"
                    )
            else:
                candidate.rename(out)
        publisher.verify_artifacts(out, version)
        print(
            f"Release {version}: {', '.join(names) or '(empty catalog)'}; artifacts: {out}"
        )
        if not args.apply:
            print(
                "Plan only. Add --apply to upload to private GAR and switch the hosted service."
            )
            return
        args.version = version
        publisher.publish(args, out)
        if catalog(args)["release"] != previous["base_release"]:
            raise ValueError(
                "The hosted release changed during upload; artifacts were retained but service was not changed"
            )
        subprocess.run(
            [
                os.environ.get("MN_GCLOUD_BIN", "gcloud"),
                "run",
                "services",
                "update",
                args.service,
                f"--project={args.project}",
                f"--region={args.location}",
                f"--update-env-vars=MN_CATALOG_RELEASE={version}",
                "--quiet",
            ],
            check=True,
        )
        deadline = time.monotonic() + 120
        expected = json.loads((out / "catalog.json").read_text())
        while True:
            if catalog(args) == expected:
                break
            if time.monotonic() >= deadline:
                raise ValueError(
                    "Service deployment completed but the new catalog has not been verified"
                )
            time.sleep(2)
        previous["base_release"] = version
        publisher.write_json(current / "state.json", previous)
        print(f"Published and verified {version}: {args.url}/v1/catalog")


def main():
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument(
        "--url", default=os.environ.get("MN_BLUEPRINT_HOST_URL", DEFAULT_URL)
    )
    common.add_argument(
        "--work-dir", type=Path, default=publisher.DEPLOY / "dist/host-blueprints"
    )
    common.add_argument(
        "--token-file",
        type=Path,
        default=os.environ.get("MN_BLUEPRINT_HOST_TOKEN_FILE") or None,
    )
    common.add_argument("--sdk-bin", default=os.environ.get("MN_SDK_BIN", "mn-sdk"))
    common.add_argument(
        "--project",
        default=os.environ.get("MN_GAR_PROJECT", "mirrorneuron-public-packages"),
    )
    common.add_argument(
        "--location", default=os.environ.get("MN_GAR_LOCATION", "us-central1")
    )
    common.add_argument("--repository", default="mirrorneuron-blueprints-private")
    common.add_argument("--service", default="mn-blueprint-catalog")
    parser = argparse.ArgumentParser(
        prog="scripts/release/blueprints-host.sh", description=__doc__
    )
    commands = parser.add_subparsers(dest="command", required=True)
    listing = commands.add_parser(
        "list",
        parents=[common],
        help="List the live catalog, or --staged local inventory",
    )
    listing.add_argument("--staged", action="store_true")
    add = commands.add_parser(
        "add", parents=[common], help="Stage a snapshot of a local blueprint folder"
    )
    add.add_argument("folder", type=Path)
    add.add_argument("--replace", action="store_true")
    remove = commands.add_parser(
        "remove", parents=[common], help="Stage removal from the next catalog release"
    )
    remove.add_argument("blueprint_id")
    release = commands.add_parser(
        "publish",
        parents=[common],
        help="Build a release; --apply uploads and switches the hosted API",
    )
    release.add_argument("--version", required=True)
    release.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    if args.command == "list":
        if args.staged:
            current = args.work_dir / "current"
            if not current.is_dir():
                print(
                    "No staged catalog. Use add or remove to start from the live release."
                )
                return
            previous = state(args, current)
            print("Staged catalog, based on " + previous["base_release"])
            for name in json.loads((current / "source/index.json").read_text()):
                print(name)
        else:
            doc = catalog(args)
            print("Hosted release " + doc["release"])
            for row in doc["items"]:
                print(row["id"] + "\t" + row.get("name", ""))
    elif args.command in {"add", "remove"}:
        edit(args)
    else:
        publish(args)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
        raise SystemExit("error: " + str(error)) from None
