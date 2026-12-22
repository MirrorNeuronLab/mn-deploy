#!/usr/bin/env python3
"""Copy the three verified GAR client components into the local iOS checkout."""

import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
from urllib.parse import quote
from urllib.request import urlopen


CLIENTS = {
    "mn-client-support": "mn-client-support.wasm",
    "mn-cli": "mn.wasm",
    "mn-api": "mn-api.wasm",
}
VERSION = re.compile(r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")
COMPONENT_HEADER = b"\0asm\x0d\0\x01\0"


def app_directory(workspace):
    return Path(
        os.environ.get("MN_IOS_APP_DIR", workspace.parent / "otterdesk-ios-app")
    ).resolve()


def destination(app):
    directory = app.resolve() / "OtterDesk/Resources/Client"
    if not directory.is_dir() or directory.resolve() != directory:
        raise RuntimeError(
            f"Expected the iOS client resources directory at {directory}."
        )
    for name in CLIENTS.values():
        path = directory / name
        if path.is_symlink() or (path.exists() and not path.is_file()):
            raise RuntimeError(f"Expected a regular client component at {path}.")
    return directory


def fetch_artifact(project, location, repository, package, version, filename):
    project, location, repository = (
        quote(segment, safe="") for segment in (project, location, repository)
    )
    identity = quote(f"{package}:{version}:{filename}", safe="")
    url = (
        f"https://artifactregistry.googleapis.com/download/v1/projects/{project}"
        f"/locations/{location}/repositories/{repository}/files/{identity}:download?alt=media"
    )
    with urlopen(url, timeout=120) as response:
        return response.read()


def publish(app, versions, *, project, location, repository):
    directory = destination(app)
    if set(versions) != set(CLIENTS) or any(
        not VERSION.fullmatch(version) for version in versions.values()
    ):
        raise ValueError(
            "The iOS client release requires a version for each of the three Wasm components."
        )

    # Verify the entire release before replacing any app resource.
    with tempfile.TemporaryDirectory(prefix=".mn-ios-clients-", dir=directory) as stage:
        stage = Path(stage)
        backup = stage / "previous"
        backup.mkdir()
        for package, name in CLIENTS.items():
            version = versions[package]
            data = fetch_artifact(project, location, repository, package, version, name)
            checksum = (
                fetch_artifact(
                    project, location, repository, package, version, name + ".sha256"
                )
                .decode("ascii")
                .split()
            )
            if (
                data[:8] != COMPONENT_HEADER
                or not checksum
                or not re.fullmatch(r"[a-fA-F0-9]{64}", checksum[0])
                or hashlib.sha256(data).hexdigest() != checksum[0].lower()
            ):
                raise ValueError(
                    f"Invalid published component or checksum: {package} {version} ({name})."
                )
            staged = stage / name
            staged.write_bytes(data)
            target = directory / name
            if target.exists():
                shutil.copy2(target, backup / name)
                shutil.copymode(target, staged)
        replaced = []
        try:
            for name in CLIENTS.values():
                target = directory / name
                (stage / name).replace(target)
                replaced.append(name)
        except OSError:
            for name in reversed(replaced):
                previous = backup / name
                if previous.exists():
                    previous.replace(directory / name)
                else:
                    (directory / name).unlink()
            raise
    for package, name in CLIENTS.items():
        print(f"✓ iOS {name} ({versions[package]})")
    print(f"✓ Updated iOS client components in {directory}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("check", "publish"))
    parser.add_argument("version")
    parser.add_argument("--project", default="mirrorneuron-public-packages")
    parser.add_argument("--location", default="us-central1")
    parser.add_argument("--repository", default="mirrorneuron-binaries")
    args = parser.parse_args()
    if not VERSION.fullmatch(args.version):
        parser.error("version must be vMAJOR.MINOR.PATCH")
    app = app_directory(Path(__file__).resolve().parents[3])
    if args.action == "check":
        destination(app)
        return
    publish(
        app,
        dict.fromkeys(CLIENTS, args.version),
        project=args.project,
        location=args.location,
        repository=args.repository,
    )


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)
