#!/usr/bin/env python3
"""Synchronize release-index versions with each indexed Python project."""

from __future__ import annotations

import argparse
import re
import hashlib
import os
import subprocess
import sys
import tomllib
from pathlib import Path

from packaging.requirements import Requirement
from packaging.utils import canonicalize_name
from packaging.version import InvalidVersion, Version


PACKAGE_BLOCK = re.compile(r"(?ms)^\[\[packages\]\]\n.*?(?=^\[\[packages\]\]\n|\Z)")
VERSION_LINE = re.compile(r'(?m)^version = "[^"]+"$')
FINAL_VERSION = re.compile(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")


def project_release_version(pyproject: Path, release_version: str) -> str:
    data = tomllib.loads(pyproject.read_text(encoding="utf-8"))
    project = data.get("project") or {}
    static_version = project.get("version")
    if isinstance(static_version, str) and static_version:
        return static_version
    if "version" in (project.get("dynamic") or []):
        return release_version
    raise SystemExit(
        f"Python project does not declare a static or dynamic version: {pyproject}"
    )


def numeric_version_key(version: str) -> tuple[int, ...]:
    match = re.fullmatch(r"v?(\d+(?:\.\d+)*)", version)
    return tuple(int(part) for part in match.group(1).split(".")) if match else ()


def git(repo: Path, *args: str) -> str:
    return subprocess.check_output(["git", "-C", str(repo), *args], text=True).strip()


def source_fingerprint(
    workspace: Path,
    relative: str,
    ref: str = "HEAD",
    *,
    source_paths: list[str] | tuple[str, ...] = (),
) -> str:
    """Hash tracked package inputs, excluding nested independently built projects.

    Normalize the static version so preparation itself never causes another bump.
    Include repository-level build configuration for nested packages.
    """
    if source_paths:
        digest = hashlib.sha256()
        for path in sorted({relative, *source_paths}):
            digest.update(
                f"{path}\0{source_fingerprint(workspace, path, ref)}\n".encode()
            )
        return "v2:" + digest.hexdigest()
    parts = Path(relative).parts
    if not parts or Path(relative).is_absolute() or ".." in parts:
        raise SystemExit(f"Invalid package source path: {relative}")
    repo = workspace / parts[0]
    scope = Path(*parts[1:]).as_posix() if len(parts) > 1 else "."
    if ref == "WORKTREE":
        names = (
            subprocess.check_output(
                [
                    "git",
                    "-C",
                    str(repo),
                    "ls-files",
                    "-z",
                    "--cached",
                    "--others",
                    "--exclude-standard",
                ],
            )
            .decode()
            .split("\0")
        )
        rows = []
        for name in set(names) - {""}:
            if scope != "." and not name.startswith(scope + "/") and "/" in name:
                continue
            path = repo / name
            if not path.is_file() and not path.is_symlink():
                continue
            content = (
                os.readlink(path).encode() if path.is_symlink() else path.read_bytes()
            )
            mode = (
                "120000"
                if path.is_symlink()
                else "100755"
                if path.stat().st_mode & 0o111
                else "100644"
            )
            oid = hashlib.sha1(
                b"blob " + str(len(content)).encode() + b"\0" + content
            ).hexdigest()
            rows.append(f"{mode} blob {oid}\t{name}")
    else:
        rows = git(repo, "ls-tree", "-r", ref, "--", scope).splitlines()
        if scope != ".":
            rows += git(repo, "ls-tree", ref).splitlines()
    digest = hashlib.sha256()
    # Raw tree rows contain blob IDs; sorting those before normalization makes
    # a version-only edit reorder otherwise identical inputs.
    ordered = sorted(set(rows), key=lambda row: row.split("\t", 1)[1])
    for row in ordered:
        metadata, name = row.split("\t", 1)
        mode, kind, oid = metadata.split()
        if kind != "blob" or (scope == "." and name.startswith("packages/")):
            continue
        if name.endswith("pyproject.toml") or (
            repo.name == "mn-sdk" and name in {"rust/Cargo.toml", "rust/Cargo.lock"}
        ):
            content = (
                (repo / name).read_text().strip()
                if ref == "WORKTREE"
                else git(repo, "show", f"{ref}:{name}")
            )
            if name == "rust/Cargo.lock":
                head, *entries = content.split("\n[[package]]\n")
                content = "\n[[package]]\n".join(
                    [
                        head,
                        *(
                            re.sub(
                                r'(?m)^version = "[^"\n]+"',
                                'version = "<release>"',
                                entry,
                                count=1,
                            )
                            if "\nsource = " not in entry
                            else entry
                            for entry in entries
                        ),
                    ]
                )
            elif name == "rust/Cargo.toml":
                content = re.sub(
                    r'(?ms)(^\[workspace\.package\]\n(?:(?!\[).*\n)*?version\s*=\s*")[^"\n]+"',
                    lambda m: m[1] + '<release>"',
                    content,
                    count=1,
                )
            else:
                content = re.sub(
                    r'(?m)^version\s*=\s*"[^"\n]+"', 'version = "<release>"', content
                )
            oid = hashlib.sha256(content.encode()).hexdigest()
        digest.update(f"{mode} {name} {oid}\n".encode())
    return "v2:" + digest.hexdigest()


def source_matches(workspace: Path, relative: str, expected: str, **kwargs) -> bool:
    return expected == source_fingerprint(workspace, relative, **kwargs)


def sdk_version_files(repo: Path, version: str) -> dict[str, str]:
    """Advance the authoring wheel and all native workspace members together."""
    python = (repo / "python/pyproject.toml").read_text()
    python, count = re.subn(
        r'(?m)^version\s*=\s*"[^"\n]+"', f'version = "{version}"', python, count=1
    )
    rust = (repo / "rust/Cargo.toml").read_text()
    previous = tomllib.loads(rust)["workspace"]["package"]["version"]
    rust, rust_count = re.subn(
        r'(?ms)(^\[workspace\.package\]\n(?:(?!\[).*\n)*?version\s*=\s*")[^"\n]+"',
        lambda m: m[1] + version + '"',
        rust,
        count=1,
    )
    if count != 1 or rust_count != 1:
        raise SystemExit("Cannot set the mn-sdk version in pyproject.toml/Cargo.toml.")
    head, *entries = (repo / "rust/Cargo.lock").read_text().split("\n[[package]]\n")
    lock = "\n[[package]]\n".join(
        [
            head,
            *(
                entry.replace(
                    f'\nversion = "{previous}"\n', f'\nversion = "{version}"\n', 1
                )
                if "\nsource = " not in entry
                else entry
                for entry in entries
            ),
        ]
    )
    return {
        "python/pyproject.toml": python,
        "rust/Cargo.toml": rust,
        "rust/Cargo.lock": lock,
    }


def patch_version(version: str) -> str:
    if not FINAL_VERSION.fullmatch(version):
        raise SystemExit(f"Automatic versioning requires MAJOR.MINOR.PATCH: {version}")
    major, minor, patch = map(int, version.split("."))
    return f"{major}.{minor}.{patch + 1}"


def stable_candidates(
    minimum: str, requirements: list[tuple[str, Requirement]]
) -> list[str]:
    """Stable versions at constraint boundaries, without an unbounded patch search.

    On the MAJOR.MINOR.PATCH lattice, a permitted interval starts at a bound
    or immediately after an excluded version/prefix. Packaging evaluates the
    full specifiers, including prereleases, upper bounds, and exclusions.
    """
    candidates = {minimum}
    for _, requirement in requirements:
        for specifier in requirement.specifier:
            raw = specifier.version.removesuffix(".*")
            try:
                release = Version(raw).release
            except InvalidVersion:
                continue  # Arbitrary equality is checked against candidates below.
            parts = list((release + (0, 0, 0))[:3])
            if any(release[3:]):
                parts[2] += 1
            candidates.add(".".join(map(str, parts)))
            candidates.add(f"{parts[0]}.{parts[1]}.{parts[2] + 1}")
            if specifier.version.endswith(".*") and len(release) <= 3:
                parts[len(release) - 1] += 1
                parts[len(release) :] = [0] * (3 - len(release))
                candidates.add(".".join(map(str, parts)))
    return sorted(
        (v for v in candidates if Version(v) >= Version(minimum)), key=Version
    )


def compatible_versions(
    packages: list[dict],
    projects: dict[str, dict],
    versions: dict[str, str],
    *,
    independent: bool,
) -> dict[str, str]:
    """Plan compatible versions for the whole inventory before changing files."""
    for name, version in versions.items():
        if not FINAL_VERSION.fullmatch(version):
            raise SystemExit(
                f"Release versions must use final MAJOR.MINOR.PATCH, without dev/prerelease suffixes: {name}=={version}"
            )
    incoming: dict[str, list[tuple[str, Requirement]]] = {name: [] for name in versions}
    for name, project in projects.items():
        if {"dependencies", "optional-dependencies"}.intersection(
            project.get("dynamic", [])
        ):
            raise SystemExit(
                f"Cannot plan dynamic dependencies for {name}; declare release requirements in pyproject.toml."
            )
        sections = [(name, project.get("dependencies", []))]
        sections += [
            (f"{name}[{extra}]", requirements)
            for extra, requirements in project.get("optional-dependencies", {}).items()
        ]
        for owner, requirements in sections:
            for raw in requirements:
                requirement = Requirement(raw)
                dependency = canonicalize_name(requirement.name)
                if dependency in incoming:
                    # All platforms and extras must work in the same release set.
                    incoming[dependency].append((owner, requirement))

    groups = {
        canonicalize_name(p["name"]): [canonicalize_name(p["name"])] for p in packages
    }

    selected = dict(versions)
    errors = []
    for names in groups.values():
        minimum = max((versions[name] for name in names), key=Version)
        requirements = [entry for name in names for entry in incoming[name]]
        candidates = (
            stable_candidates(minimum, requirements) if independent else [minimum]
        )
        version = next(
            (
                candidate
                for candidate in candidates
                if all(
                    not requirement.url and Version(candidate) in requirement.specifier
                    for _, requirement in requirements
                )
            ),
            None,
        )
        if version is None:
            detail = "\n".join(
                f"  {owner} requires {requirement}"
                for owner, requirement in requirements
            )
            errors.append(
                f"No compatible stable version for {', '.join(names)} at or above {minimum}:\n{detail}"
            )
        else:
            selected.update(dict.fromkeys(names, version))
    if errors:
        raise SystemExit("Incompatible Python release plan:\n" + "\n".join(errors))
    return selected


def load_projects(packages: list[dict], workspace_root: Path) -> dict[str, dict]:
    projects = {}
    for package in packages:
        name = canonicalize_name(package["name"])
        pyproject = workspace_root / package["path"] / "pyproject.toml"
        if not pyproject.is_file():
            raise SystemExit(f"Indexed package is missing pyproject.toml: {pyproject}")
        project = tomllib.loads(pyproject.read_text(encoding="utf-8")).get(
            "project", {}
        )
        if name in projects or canonicalize_name(project.get("name", "")) != name:
            raise SystemExit(
                f"Duplicate or mismatched indexed package: {package['name']} at {pyproject}"
            )
        projects[name] = project
    return projects


def verify_dependencies(index_file: Path, workspace_root: Path) -> None:
    packages = tomllib.loads(index_file.read_text(encoding="utf-8"))["packages"]
    projects = load_projects(packages, workspace_root)
    versions = {canonicalize_name(p["name"]): str(p["version"]) for p in packages}
    try:
        compatible_versions(packages, projects, versions, independent=False)
    except SystemExit as exc:
        raise SystemExit(
            f"{exc}\nNext: prepare a new release with a new aggregate version; do not resume an incompatible frozen package index."
        ) from exc


def synchronize(
    index_file: Path,
    workspace_root: Path,
    release_version: str,
    *,
    independent: bool = False,
    baseline: str = "",
    dry_run: bool = False,
    write_projects: bool = True,
) -> str:
    source = index_file.read_text(encoding="utf-8")
    data = tomllib.loads(source)
    packages = data.get("packages") or []
    if not packages:
        raise SystemExit(f"No packages found in {index_file}")

    previous_versions = [str(package.get("version") or "") for package in packages]
    blocks = list(PACKAGE_BLOCK.finditer(source))
    if len(blocks) != len(packages):
        raise SystemExit(f"Could not match every package block in {index_file}")

    projects = load_projects(packages, workspace_root)
    versions: dict[str, str] = {}
    fingerprints: dict[str, str] = {}
    for package in packages:
        name = canonicalize_name(package["name"])
        pyproject = workspace_root / str(package["path"]) / "pyproject.toml"
        version = project_release_version(pyproject, release_version)
        project = projects[name]
        if independent:
            source_paths = package.get("source_paths", [])
            fingerprint = source_fingerprint(
                workspace_root, str(package["path"]), source_paths=source_paths
            )
            previous_hash = package.get("source_hash")
            if not previous_hash and baseline:
                try:
                    previous_hash = source_fingerprint(
                        workspace_root,
                        str(package["path"]),
                        baseline,
                        source_paths=source_paths,
                    )
                except subprocess.CalledProcessError:
                    pass  # Newly indexed repositories have no baseline tag.
            previous = str(package["version"])
            changed = fingerprint != previous_hash
            if project.get("version"):
                declared = str(project["version"])
                if numeric_version_key(declared) < numeric_version_key(previous):
                    raise SystemExit(
                        f"Static version regressed for {package['name']}: {declared} < {previous}"
                    )
                version = (
                    patch_version(previous)
                    if changed and declared == previous
                    else declared
                )
            else:
                version = patch_version(previous) if changed else previous
            fingerprints[name] = fingerprint
        versions[name] = version

    versions = compatible_versions(
        packages, projects, versions, independent=independent
    )
    updates: dict[Path, str] = {}
    rendered: list[str] = []
    position = 0
    for package, block_match in zip(packages, blocks, strict=True):
        name = canonicalize_name(package["name"])
        version = versions[name]
        project = projects[name]
        pyproject = workspace_root / str(package["path"]) / "pyproject.toml"
        rendered.append(source[position : block_match.start()])
        block = block_match.group(0)
        if independent:
            fingerprint = fingerprints[name]
            if "source_hash = " in block:
                block = re.sub(
                    r'(?m)^source_hash = "[^"]*"$',
                    f'source_hash = "{fingerprint}"',
                    block,
                )
            else:
                block = block.rstrip() + f'\nsource_hash = "{fingerprint}"\n\n'
            if project.get("version") and version != project["version"]:
                updates[pyproject] = re.sub(
                    r'(?m)^version\s*=\s*"[^"\n]+"',
                    f'version = "{version}"',
                    pyproject.read_text(),
                    count=1,
                )
            repo = workspace_root / Path(package["path"]).parts[0]
            if name == "mn-sdk" and (repo / "rust/Cargo.toml").is_file():
                updates.update(
                    {
                        repo / path: text
                        for path, text in sdk_version_files(repo, version).items()
                    }
                )
        if dry_run:
            state = (
                f"{package['version']} -> {version}"
                if version != package["version"]
                else f"{version} (unchanged)"
            )
            print(f"{package['name']}: {state}", file=sys.stderr)
        updated, count = VERSION_LINE.subn(f'version = "{version}"', block)
        if count != 1:
            raise SystemExit(
                f"Package index entry must contain exactly one version: {package['name']}"
            )
        rendered.append(updated)
        position = block_match.end()
    rendered.append(source[position:])
    if not dry_run:
        if write_projects:
            for path, content in updates.items():
                path.write_text(content, encoding="utf-8")
        index_file.write_text("".join(rendered), encoding="utf-8")

    comparable = [
        version for version in previous_versions if numeric_version_key(version)
    ]
    if not comparable:
        raise SystemExit(
            f"Could not determine the previous release version from {index_file}"
        )
    return max(comparable, key=numeric_version_key).lstrip("vV")


def verify_sources(
    index_file: Path, workspace_root: Path, *, worktree: bool = False
) -> None:
    for package in tomllib.loads(index_file.read_text())["packages"]:
        expected = package.get("source_hash")
        if not expected:
            continue  # Historical release indexes predate source fingerprints.
        scope = package["path"]
        source_paths = package.get("source_paths", [])
        for relative in [scope, *source_paths]:
            repo = workspace_root / Path(relative).parts[0]
            if not worktree and git(repo, "status", "--porcelain"):
                raise SystemExit(
                    f"Uncommitted source changes in {repo}; publishing requires the prepared source."
                )
        if expected != source_fingerprint(
            workspace_root,
            scope,
            "WORKTREE" if worktree else "HEAD",
            source_paths=source_paths,
        ):
            raise SystemExit(
                f"Source changed after version preparation: {package['name']}; prepare a new release."
            )


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("index_file", type=Path)
    parser.add_argument("workspace_root", type=Path)
    parser.add_argument("release_version")
    parser.add_argument("--independent", action="store_true")
    parser.add_argument("--baseline", default="")
    parser.add_argument("--verify-source", action="store_true")
    parser.add_argument(
        "--verify-worktree",
        action="store_true",
        help="Check reviewable working sources; does not authorize publishing dirty sources.",
    )
    parser.add_argument("--verify-dependencies", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    if args.verify_source or args.verify_worktree:
        verify_sources(
            args.index_file, args.workspace_root, worktree=args.verify_worktree
        )
    if args.verify_dependencies:
        try:
            verify_dependencies(args.index_file, args.workspace_root)
        except SystemExit as exc:
            print(exc, file=sys.stderr)
            raise SystemExit(
                65
            ) from exc  # Invalid frozen release data, not a retryable publishing failure.
    if args.verify_source or args.verify_worktree or args.verify_dependencies:
        return
    print(
        synchronize(
            args.index_file.resolve(),
            args.workspace_root.resolve(),
            args.release_version,
            independent=args.independent,
            baseline=args.baseline,
            dry_run=args.dry_run,
        )
    )


if __name__ == "__main__":
    main()
