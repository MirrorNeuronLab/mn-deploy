#!/usr/bin/env python3
"""Build reproducible blueprint ZIPs; publish only to an existing private GAR repo."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import zipfile

DEPLOY = Path(__file__).resolve().parents[2]
IDENTIFIER = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,127}")
VERSION = re.compile(r"v(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)")
# Authoring projects, tests, caches, local overrides and credentials never ship.
ROOT_FILES = {
    "manifest.json",
    "workflow.json",
    "execution.json",
    "contracts.json",
    "dependencies.json",
    "README.md",
    "LICENSE.md",
    "TERM.md",
}
ROOT_DIRS = {"config", "extensions", "payloads", "knowledge", "examples"}
OMIT = {"__pycache__", ".git", ".venv", "node_modules", "target", "tests"}
MAX_BUNDLE = 256 << 20


def run(*args):
    return subprocess.check_output([str(a) for a in args], text=True).strip()


def write_json(path, data):
    path.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def copy_package(source, dest):
    total = count = 0
    manifest = json.loads((source / "manifest.json").read_text())
    if not isinstance(manifest, dict) or not isinstance(
        manifest.get("extensions", {}), dict
    ):
        raise ValueError("Blueprint manifest and extensions must be JSON objects")
    documents = set(ROOT_FILES)
    for role in (
        "workflow",
        "execution",
        "contracts",
        "config",
        "dependencies",
        "license",
        "terms",
    ):
        if isinstance(manifest.get(role), str):
            documents.add(manifest[role])
    for extension in manifest.get("extensions", {}).values():
        if not isinstance(extension, dict):
            raise ValueError("Blueprint extension declarations must be JSON objects")
        if isinstance(extension.get("file"), str):
            documents.add(extension["file"])
    for path in sorted(source.rglob("*")):
        rel = path.relative_to(source)
        if any(p in OMIT or p.startswith(".") for p in rel.parts):
            continue
        if rel.parts[0] not in ROOT_DIRS and rel.as_posix() not in documents:
            continue
        if path.name == "overwrite.json" or path.suffix in {
            ".pyc",
            ".pyo",
            ".pem",
            ".key",
        }:
            continue
        if path.is_symlink():
            raise ValueError(f"Blueprint release contains a symlink: {rel}")
        if path.is_file():
            total += path.stat().st_size
            count += 1
            if total > MAX_BUNDLE or count > 100_000:
                raise ValueError(
                    "Blueprint runtime files exceed the hosted package limits"
                )
            target = dest / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, target)
            target.chmod(0o755 if path.stat().st_mode & 0o111 else 0o644)


def archive(source, target):
    with zipfile.ZipFile(target, "w", compression=zipfile.ZIP_DEFLATED) as out:
        for path in sorted(source.rglob("*")):
            if path.is_file():
                info = zipfile.ZipInfo(
                    path.relative_to(source).as_posix(), (1980, 1, 1, 0, 0, 0)
                )
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = (0o100000 | (path.stat().st_mode & 0o777)) << 16
                out.writestr(info, path.read_bytes())


def build(args, out):
    names = json.loads(args.inventory.read_text())
    if not isinstance(names, list) or not names or len(set(names)) != len(names):
        raise ValueError("Blueprint inventory must be a nonempty list of unique names")
    revisions = {}
    with tempfile.TemporaryDirectory(prefix="mn-blueprints-") as tmp:
        stage = Path(tmp)
        for name in names:
            if not isinstance(name, str) or not IDENTIFIER.fullmatch(name):
                raise ValueError("Invalid blueprint inventory entry")
            source = args.source_dir / name
            revision = run("git", "-C", source, "rev-parse", "HEAD")
            if not args.working_tree and run(
                "git", "-C", source, "status", "--porcelain"
            ):
                raise ValueError(
                    f"{name} has uncommitted changes; commit first, or use --working-tree --output for a preview"
                )
            copy_package(source, stage / name)
            if run("git", "-C", source, "rev-parse", "HEAD") != revision:
                raise ValueError(f"{name} changed revision while packaging")
            revisions[name] = revision
        assemble(
            stage,
            names,
            out,
            args.version,
            args.sdk_bin,
            {"source_revisions": revisions, "working_tree_preview": args.working_tree},
        )


def assemble(stage, names, out, version, sdk_bin, provenance):
    write_json(stage / "index.json", names)
    # The owning SDK validates source roles and generates the catalog projection.
    records = json.loads(run(sdk_bin, "catalog", stage))
    if len(records) != len(names) or len({r["id"] for r in records}) != len(names):
        raise ValueError("SDK returned an inconsistent blueprint catalog")
    rows = []
    for name, row in zip(names, records):
        if row["id"] != name:
            raise ValueError(f"Blueprint folder and identity differ: {name}")
        file = f"{name}.zip"
        archive(stage / name, out / file)
        if (out / file).stat().st_size > MAX_BUNDLE:
            raise ValueError("Blueprint archive exceeds the hosted package limit")
        category = row.get("category") or "General"
        row["category"] = category
        row["category_slug"] = re.sub(r"[^a-z0-9]+", "-", category.lower()).strip("-")
        row.pop("version", None)
        row["artifact"] = {
            "file": file,
            "sha256": digest(out / file),
            "size_bytes": (out / file).stat().st_size,
        }
        rows.append(row)
    write_json(
        out / "catalog.json", {"schema_version": 1, "release": version, "items": rows}
    )
    write_json(out / "provenance.json", provenance)
    for file in sorted(out.iterdir()):
        if file.suffix != ".sha256":
            (out / f"{file.name}.sha256").write_text(digest(file) + "\n")


def publish(args, out):
    gcloud = os.environ.get("MN_GCLOUD_BIN", "gcloud")
    base = [
        f"--project={args.project}",
        f"--location={args.location}",
        f"--repository={args.repository}",
    ]
    policy = json.loads(
        run(
            gcloud,
            "artifacts",
            "repositories",
            "get-iam-policy",
            args.repository,
            f"--project={args.project}",
            f"--location={args.location}",
            "--format=json",
        )
    )
    if any(
        member in {"allUsers", "allAuthenticatedUsers"}
        for binding in policy.get("bindings", [])
        for member in binding.get("members", [])
    ):
        raise ValueError(
            "Blueprint GAR repository has public IAM grants; use a private repository"
        )
    project_policy = json.loads(
        run(
            gcloud,
            "projects",
            "get-iam-policy",
            args.project,
            f"--billing-project={args.project}",
            "--format=json",
        )
    )
    if any(
        member in {"allUsers", "allAuthenticatedUsers"}
        for binding in project_policy.get("bindings", [])
        for member in binding.get("members", [])
    ):
        raise ValueError(
            "Blueprint GAR project has public IAM grants; use a private project"
        )
    subprocess.run(
        [
            gcloud,
            "artifacts",
            "generic",
            "upload",
            *base,
            "--package=mn-blueprints",
            f"--version={args.version}",
            f"--source-directory={out}",
            "--skip-existing",
        ],
        check=True,
    )
    with tempfile.TemporaryDirectory(prefix="mn-blueprints-verify-") as tmp:
        for file in sorted(out.iterdir()):
            subprocess.run(
                [
                    gcloud,
                    "artifacts",
                    "generic",
                    "download",
                    *base,
                    "--package=mn-blueprints",
                    f"--version={args.version}",
                    f"--name={file.name}",
                    f"--destination={tmp}",
                ],
                check=True,
            )
            if (Path(tmp) / file.name).read_bytes() != file.read_bytes():
                raise ValueError(
                    f"Published bytes differ for {file.name}; choose a new release version"
                )


def verify_artifacts(out, version):
    doc = json.loads((out / "catalog.json").read_text())
    if doc["schema_version"] != 1 or doc["release"] != version:
        raise ValueError("Frozen catalog does not match the requested release")
    names = {"catalog.json", "provenance.json"}
    ids = set()
    for row in doc["items"]:
        name = row["id"]
        artifact = row["artifact"]
        if (
            not IDENTIFIER.fullmatch(name)
            or name in ids
            or artifact["file"] != f"{name}.zip"
        ):
            raise ValueError("Invalid frozen blueprint identity")
        ids.add(name)
        file = out / artifact["file"]
        if (
            artifact["sha256"] != digest(file)
            or artifact["size_bytes"] != file.stat().st_size
        ):
            raise ValueError("Frozen bundle checksum mismatch")
        names.add(file.name)
    expected = names | {name + ".sha256" for name in names}
    if {p.name for p in out.iterdir()} != expected or any(
        p.is_symlink() or not p.is_file() for p in out.iterdir()
    ):
        raise ValueError("Frozen release contains unexpected files")
    for name in names:
        if (out / (name + ".sha256")).read_text().strip() != digest(out / name):
            raise ValueError(f"Frozen release checksum mismatch for {name}")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--version", required=True)
    p.add_argument(
        "--source-dir",
        type=Path,
        default=Path(
            os.environ.get(
                "MN_BLUEPRINTS_SOURCE_DIR",
                DEPLOY.parent.parent / "otterdesk-blueprints",
            )
        ),
    )
    p.add_argument(
        "--inventory", type=Path, default=DEPLOY / "package-index/blueprints.json"
    )
    p.add_argument("--sdk-bin", default=os.environ.get("MN_SDK_BIN", "mn-sdk"))
    p.add_argument(
        "--project",
        default=os.environ.get("MN_GAR_PROJECT", "mirrorneuron-public-packages"),
    )
    p.add_argument(
        "--location", default=os.environ.get("MN_GAR_LOCATION", "us-central1")
    )
    p.add_argument("--repository", default="mirrorneuron-blueprints-private")
    p.add_argument("--output", type=Path)
    p.add_argument(
        "--artifacts",
        type=Path,
        help="Publish a reviewed, frozen --output directory without rebuilding source",
    )
    p.add_argument(
        "--working-tree",
        action="store_true",
        help="Snapshot uncommitted sources for review; requires --output and cannot directly publish",
    )
    p.add_argument("--apply", action="store_true")
    args = p.parse_args()
    args.version = "v" + args.version.removeprefix("v")
    if not VERSION.fullmatch(args.version):
        p.error("--version must be MAJOR.MINOR.PATCH")
    if args.working_tree and (not args.output or args.apply):
        p.error("--working-tree requires --output and cannot be combined with --apply")
    if args.output and args.apply:
        p.error("--output and --apply are mutually exclusive")
    if args.artifacts and (args.output or args.working_tree):
        p.error("--artifacts cannot be combined with --output or --working-tree")
    print(
        f"{args.location}/{args.project}/{args.repository}/mn-blueprints@{args.version}/catalog.json"
    )
    if not args.output and not args.apply:
        return
    if args.artifacts:
        verify_artifacts(args.artifacts, args.version)
        publish(args, args.artifacts)
        return
    with tempfile.TemporaryDirectory(prefix="mn-blueprints-release-") as tmp:
        out = Path(tmp)
        build(args, out)
        if args.output:
            shutil.copytree(
                out, args.output
            )  # Never merge/overwrite an earlier release.
        else:
            publish(args, out)


if __name__ == "__main__":
    main()
