#!/usr/bin/env python3
"""Publish changed packages and repair images while keeping Core/installer versions."""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import tomllib
from urllib.parse import unquote

SCRIPTS = Path(__file__).resolve().parents[1]
LIB = SCRIPTS / "lib"
# The public website checkout sits beside the workspace unless MN_WEBSITE_DIR says otherwise.
WEBSITE = Path(
    os.environ.get("MN_WEBSITE_DIR", SCRIPTS.parent.parent.parent / "mn-website")
)
INSTALL_SCRIPTS = ("install.sh", "uninstall.sh", "install.ps1", "uninstall.ps1")
DOCKER_PACKAGES = {
    "core": "mirror-neuron-core",
    "membrane": "membrane-context-engine",
}
VERSION = re.compile(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")


def module(filename):
    spec = importlib.util.spec_from_file_location(filename, LIB / filename)
    loaded = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = loaded
    spec.loader.exec_module(loaded)
    return loaded


def run(*args, capture=False, env=None):
    result = subprocess.run(
        [str(arg) for arg in args],
        env=env,
        check=False,
        stdout=subprocess.PIPE if capture else None,
        text=True,
    )
    if result.returncode:
        raise RuntimeError(
            f"{' '.join(str(arg) for arg in args[:3])} failed (exit {result.returncode})."
        )
    return result.stdout.strip() if capture else None


def git(repo, *args):
    return run("git", "-C", repo, *args, capture=True)


def default(source, setting):
    match = re.search(
        r"^" + setting + r'="\$\{' + setting + r':-(v[0-9.]+)\}"$', source, re.M
    )
    if not match or not VERSION.fullmatch(match[1][1:]):
        raise RuntimeError(f"Cannot read {setting} from install.sh.")
    return match[1]


def pin(source, setting, tag):
    pattern = r"(^" + setting + r'="\$\{' + setting + r':-)[^}]+(\}")'
    updated, count = re.subn(pattern, lambda m: m[1] + tag + m[2], source, flags=re.M)
    if count != 1:
        raise RuntimeError(f"Cannot update {setting} in install.sh.")
    return updated


def component_changed(repo, tag, recorded):
    tree = git(repo, "rev-parse", "HEAD^{tree}")
    if recorded:
        return tree != recorded["tree"], tree
    baseline = git(repo, "rev-parse", "--verify", f"refs/tags/{tag}^{{tree}}")
    return tree != baseline, tree


def first_or_changed(repo, tag, recorded):
    """Like component_changed, for artifacts that may never have been published.

    Returns (changed, tree, first). With no recorded tree and no tag for the
    current pin, the pin itself is the first release of the artifact.
    """
    if (
        not recorded
        and subprocess.run(
            [
                "git",
                "-C",
                repo,
                "rev-parse",
                "--verify",
                "--quiet",
                f"refs/tags/{tag}^{{tree}}",
            ],
            stdout=subprocess.DEVNULL,
        ).returncode
    ):
        return True, git(repo, "rev-parse", "HEAD^{tree}"), True
    changed, tree = component_changed(repo, tag, recorded)
    return changed, tree, False


# Generic packages that advance by a patch release whenever their repository changes.
VERSIONED_GENERIC = {
    "motifs": ("mn-motifs", "MN_DEFAULT_MOTIFS_VERSION"),
    "skills-wasm": ("mn-skills", "MN_DEFAULT_SKILLS_WASM_VERSION"),
}
GENERIC_KINDS = ("clients", "sdk", *VERSIONED_GENERIC)


SDK_PACKAGE = "mn-sdk"


def restore_package(prepared, original, name):
    """Return the prepared index with one package entry reset to the original."""

    def blocks(text):
        head, *rest = text.split("[[packages]]\n")
        return head, rest

    def named(block):
        return tomllib.loads("[[packages]]\n" + block)["packages"][0]["name"] == name

    head, entries = blocks(prepared)
    replacement = next(b for b in blocks(original)[1] if named(b))
    return "[[packages]]\n".join(
        [head, *(replacement if named(b) else b for b in entries)]
    )


def sdk_version_files(repo, version):
    return module("python-package-index.py").sdk_version_files(repo, version)


CLIENT_REPOS = ("mn-client-support", "mn-cli", "mn-api")
CLIENT_SETTINGS = (
    "MN_DEFAULT_CLIENT_VERSION",
    "MN_DEFAULT_CLI_VERSION",
    "MN_DEFAULT_API_VERSION",
)


def plan(workspace, only, *, include_web_ui_server=True, python_packages=None):
    deploy = workspace / "mn-deploy"
    source = (deploy / "install.sh").read_text()
    index = deploy / "package-index/python-packages.toml"
    index_source = index.read_text()
    previous = tomllib.loads(index_source)["packages"]
    if python_packages:
        unknown = set(python_packages) - {p["name"] for p in previous}
        if unknown or "python" not in only:
            raise RuntimeError(
                "--python-packages requires --only python and indexed package names."
            )
    inventory = module("python-package-index.py")
    # Compute the next package set in a disposable index. Source metadata stays
    # untouched until all selected GAR uploads have succeeded.
    with tempfile.TemporaryDirectory(prefix="mn-component-plan-") as directory:
        prepared = Path(directory) / "index.toml"
        prepared.write_text(index_source)
        if "python" in only:
            inventory.synchronize(
                prepared,
                workspace,
                "unused",
                independent=True,
                baseline=default(source, "MN_DEFAULT_INSTALL_VERSION"),
                write_projects=False,
            )
            avoid_cached_python_versions(prepared, previous, workspace, inventory)
            if python_packages:
                filtered = prepared.read_text()
                for package in previous:
                    if package["name"] not in python_packages:
                        filtered = restore_package(
                            filtered, index_source, package["name"]
                        )
                prepared.write_text(filtered)
                inventory.verify_dependencies(prepared, workspace)
        prepared_source = prepared.read_text()
    packages = tomllib.loads(prepared_source)["packages"]
    selected = [
        new
        for old, new in zip(previous, packages, strict=True)
        if new["version"] != old["version"]
    ]
    manifest_path = deploy / "package-index/component-sources.json"
    manifest_source = manifest_path.read_text() if manifest_path.exists() else None
    manifest = json.loads(manifest_source) if manifest_source is not None else {}
    components = []
    definitions = [
        ("web-ui", "mn-web-ui", "MN_DEFAULT_WEB_UI_VERSION"),
        ("core", "MirrorNeuron", "MN_DEFAULT_CORE_VERSION"),
        ("membrane", "Membrane", "MN_DEFAULT_MEMBRANE_CONTEXT_ENGINE_VERSION"),
    ]
    for kind, name, setting in definitions:
        if kind not in only:
            continue
        tag = default(source, setting)
        changed, tree = component_changed(
            workspace / name, tag, manifest.get(f"{kind}:{tag}")
        )
        if changed:
            target = "v" + inventory.patch_version(tag[1:]) if kind == "web-ui" else tag
            components.append(
                dict(kind=kind, repo=name, version=target, previous=tag, tree=tree)
            )
            manifest[f"{kind}:{target}"] = {"tree": tree}
    for kind, (name, setting) in VERSIONED_GENERIC.items():
        if kind not in only:
            continue
        tag = default(source, setting)
        changed, tree, first = first_or_changed(
            workspace / name, tag, manifest.get(f"{kind}:{tag}")
        )
        if changed:
            target = tag if first else "v" + inventory.patch_version(tag[1:])
            target = available_generic_version(workspace, kind, target, tree, inventory)
            components.append(
                dict(kind=kind, repo=name, version=target, previous=tag, tree=tree)
            )
            manifest[f"{kind}:{target}"] = {"tree": tree}
    sdk_repos = set()
    # mn-sdk is one versioned set: the wheel (Python index) and the native
    # binaries (generic mn-sdk). The Python inventory detects the change and picks
    # the next patch version; the binaries take the same version.
    sdk_wheel = next((p for p in selected if p["name"] == SDK_PACKAGE), None)
    if "sdk" in only and "python" not in only:
        raise RuntimeError(
            "mn-sdk publishes its wheel with its binaries; include python in --only."
        )
    if sdk_wheel and "sdk" not in only:
        # Never publish the wheel without its binaries: leave mn-sdk for a run with sdk.
        selected.remove(sdk_wheel)
        prepared_source = restore_package(prepared_source, index_source, SDK_PACKAGE)
        packages = tomllib.loads(prepared_source)["packages"]
        print("warning: mn-sdk changed; include sdk in --only to publish it.")
        sdk_wheel = None
    if sdk_wheel:
        sdk_repos.add("mn-sdk")
        dependencies = {
            Path(path).parts[0] for path in sdk_wheel.get("source_paths", [])
        } - {"mn-sdk"}
        sdk_repos.update(dependencies)
        version = "v" + sdk_wheel["version"]
        components.append(
            dict(
                kind="sdk",
                repo="mn-sdk",
                version=version,
                previous=default(source, "MN_DEFAULT_SDK_VERSION"),
                tree=git(workspace / "mn-sdk", "rev-parse", "HEAD^{tree}"),
                files=sdk_version_files(workspace / "mn-sdk", sdk_wheel["version"]),
                dependencies={
                    name: git(workspace / name, "rev-parse", "HEAD")
                    for name in sorted(dependencies)
                },
            )
        )
        manifest[f"sdk:{version}"] = {"tree": components[-1]["tree"]}
    client_repos = set()
    if "clients" in only:
        client_repos.update(CLIENT_REPOS)
        trees = {
            repo: git(workspace / repo, "rev-parse", "HEAD^{tree}")
            for repo in CLIENT_REPOS
        }
        previous_tag = default(source, CLIENT_SETTINGS[0])
        previous_source = manifest.get(f"clients:{previous_tag}")
        if previous_source is None:
            # Aggregate releases tag each source repository. Older tags predate
            # the Wasm artifacts and cannot serve as their baseline.
            tagged_builder = subprocess.run(
                [
                    "git",
                    "-C",
                    workspace / "mn-client-support",
                    "cat-file",
                    "-e",
                    f"refs/tags/{previous_tag}:scripts/build-wasm.sh",
                ],
                stderr=subprocess.DEVNULL,
            )
            if tagged_builder.returncode == 0:
                previous_source = {
                    repo: git(
                        workspace / repo,
                        "rev-parse",
                        "--verify",
                        f"refs/tags/{previous_tag}^{{tree}}",
                    )
                    for repo in CLIENT_REPOS
                }
        if previous_source != trees:
            # The first Wasm release uses the published installer pin. Subsequent
            # changes to the shared WIT implementation rebuild all three consumers.
            target = (
                ("v" + inventory.patch_version(previous_tag[1:]))
                if previous_source
                else previous_tag
            )
            components.append(
                dict(
                    kind="clients",
                    repo=CLIENT_REPOS[0],
                    version=target,
                    previous=previous_tag,
                    trees=trees,
                )
            )
            manifest[f"clients:{target}"] = trees
    repos = sorted(
        ({Path(p["path"]).parts[0] for p in packages} if "python" in only else set())
        | {name for kind, name, _ in definitions if kind in only}
        | {name for kind, (name, _) in VERSIONED_GENERIC.items() if kind in only}
        | sdk_repos
        | client_repos
    )
    heads = {name: git(workspace / name, "rev-parse", "HEAD") for name in repos}
    dirty = [name for name in repos if git(workspace / name, "status", "--porcelain")]
    metadata = {}
    for package in selected:
        relative = Path(package["path"])
        if relative.is_absolute() or ".." in relative.parts:
            raise RuntimeError(f"Invalid indexed package path: {relative}")
        project_path = workspace / relative / "pyproject.toml"
        project_source = project_path.read_text()
        project = tomllib.loads(project_source)["project"]
        if project.get("version") and project["version"] != package["version"]:
            updated, count = re.subn(
                r'(?m)^version\s*=\s*"[^"\n]+"',
                f'version = "{package["version"]}"',
                project_source,
                count=1,
            )
            if count != 1:
                raise RuntimeError(f"Cannot pin static Python version: {project_path}")
            metadata[str(relative / "pyproject.toml")] = updated
    for component in components:
        if component["kind"] == "sdk":
            # Written back to the mn-sdk checkout once the release is published.
            metadata.update(
                {f"mn-sdk/{path}": text for path, text in component["files"].items()}
            )
    installer = source
    compose_source = (deploy / "docker-compose.yml").read_text()
    compose = compose_source
    for component in components:
        if component["kind"] == "clients":
            for setting in CLIENT_SETTINGS:
                installer = pin(installer, setting, component["version"])
            if include_web_ui_server:
                installer = pin(
                    installer, "MN_DEFAULT_WEB_UI_SERVER_VERSION", component["version"]
                )
        if component["kind"] in VERSIONED_GENERIC:
            installer = pin(
                installer, VERSIONED_GENERIC[component["kind"]][1], component["version"]
            )
        if component["kind"] == "sdk":
            installer = pin(installer, "MN_DEFAULT_SDK_VERSION", component["version"])
        if component["kind"] == "web-ui":
            installer = pin(
                installer, "MN_DEFAULT_WEB_UI_VERSION", component["version"]
            )
            compose = module("release-contract.py").pin_compose_web_ui(
                compose, component["version"][1:]
            )
    support_versions = [
        default(source, "MN_DEFAULT_INSTALL_SUPPORT_VERSION")[1:],
        default(source, "MN_DEFAULT_AGENT_PACKAGE_INDEX_VERSION")[1:],
    ]
    support_versions += [
        p.name[1:]
        for p in (deploy / "install_support").glob("v*")
        if VERSION.fullmatch(p.name[1:])
    ]
    support_tag = "v" + inventory.patch_version(
        max(support_versions, key=inventory.numeric_version_key)
    )
    if selected or components:
        installer = pin(installer, "MN_DEFAULT_INSTALL_SUPPORT_VERSION", support_tag)
        installer = pin(
            installer, "MN_DEFAULT_AGENT_PACKAGE_INDEX_VERSION", support_tag
        )
    return dict(
        packages=selected,
        components=components,
        heads=heads,
        metadata=metadata,
        index=prepared_source,
        installer=installer,
        compose=compose,
        original_index=index_source,
        original_installer=source,
        original_compose=compose_source,
        manifest=manifest,
        original_manifest=manifest_source,
        support=support_tag,
        dirty=dirty,
        core=default(source, "MN_DEFAULT_CORE_VERSION"),
        runtime=default(source, "MN_DEFAULT_INSTALL_VERSION"),
    )


def ensure_sources(workspace, planned):
    for repo, head in planned["heads"].items():
        path = workspace / repo
        if git(path, "status", "--porcelain"):
            raise RuntimeError(
                f"Uncommitted changes in {repo}. Commit or stash them, then rerun."
            )
        if git(path, "rev-parse", "HEAD") != head:
            raise RuntimeError(f"{repo} changed during preparation. Rerun the preview.")


def stage_repository(repo, target):
    rows = target.parent / (target.name + ".tar")
    run("git", "-C", repo, "archive", "HEAD", "-o", rows)
    import tarfile

    target.mkdir()
    with tarfile.open(rows) as archive:
        archive.extractall(target, filter="data")
    rows.unlink()


def python_artifact_identity(path):
    from packaging.utils import (
        canonicalize_name,
        parse_sdist_filename,
        parse_wheel_filename,
    )

    name, version, *_ = (
        parse_wheel_filename(path.name)
        if path.suffix == ".whl"
        else parse_sdist_filename(path.name)
    )
    return canonicalize_name(name), str(version)


def python_build_inputs(package):
    return (
        package["name"],
        package["path"],
        package["version"],
        package.get("source_hash"),
        tuple(sorted(package.get("build_formats") or ["sdist", "wheel"])),
    )


def avoid_cached_python_versions(index, previous, workspace, inventory):
    """Keep different build inputs off versions used by interrupted attempts."""
    from packaging.utils import canonicalize_name

    reservations = {}
    root = workspace / "mn-deploy/dist/component-updates"
    for ready in root.glob("*/python-ready.json"):
        try:
            expected = json.loads(ready.read_text())
            if not isinstance(expected, dict):
                continue
            built = {python_artifact_identity(Path(p)) for p in expected}
            packages = tomllib.loads((ready.parent / "index.toml").read_text())[
                "packages"
            ]
            for package in packages:
                identity = canonicalize_name(package["name"]), package["version"]
                if identity in built and package.get("source_hash", "").startswith(
                    "v2:"
                ):
                    reservations.setdefault(identity, set()).add(
                        python_build_inputs(package)
                    )
        except (OSError, ValueError, KeyError):
            continue
    if not reservations:
        return
    source = index.read_text()
    packages = tomllib.loads(source)["packages"]
    versions = {canonicalize_name(p["name"]): p["version"] for p in packages}
    original = {canonicalize_name(p["name"]): p["version"] for p in previous}
    projects = inventory.load_projects(packages, workspace)
    while True:
        minimums = dict(versions)
        for package in packages:
            name = canonicalize_name(package["name"])
            version = versions[name]
            if version == original[name]:
                continue
            inputs = python_build_inputs({**package, "version": version})
            if reservations.get((name, version), set()) - {inputs}:
                minimums[name] = inventory.patch_version(version)
        if minimums == versions:
            break
        versions = inventory.compatible_versions(
            packages, projects, minimums, independent=True
        )
    rows = iter(packages)

    def replace_version(match):
        version = versions[canonicalize_name(next(rows)["name"])]
        return inventory.VERSION_LINE.sub(f'version = "{version}"', match[0])

    index.write_text(inventory.PACKAGE_BLOCK.sub(replace_version, source))


def python_artifacts(package, directory):
    from packaging.utils import canonicalize_name
    from packaging.version import Version

    identity = canonicalize_name(package["name"]), str(Version(package["version"]))
    return [
        path
        for path in sorted((directory / "python").iterdir())
        if python_artifact_identity(path) == identity
    ]


def cached_python_builds(package, directory):
    """Find complete, checksum-validated builds of the same package inputs."""
    if not package.get("source_hash", "").startswith("v2:"):
        return
    # Prefer the first build: it may already have been partially published.
    for ready in sorted(
        directory.parent.glob("*/python-ready.json"), key=lambda p: p.stat().st_mtime
    ):
        candidate = ready.parent
        if candidate == directory:
            continue
        try:
            packages = tomllib.loads((candidate / "index.toml").read_text())["packages"]
            if not any(
                python_build_inputs(p) == python_build_inputs(package) for p in packages
            ):
                continue
            expected = json.loads(ready.read_text())
            files = python_artifacts(package, candidate)
            formats = {"wheel" if p.suffix == ".whl" else "sdist" for p in files}
            if formats != set(package.get("build_formats") or ["sdist", "wheel"]):
                continue
            if isinstance(expected, dict) and all(
                not p.is_symlink()
                and p.is_file()
                and expected.get(str(p.relative_to(candidate)))
                == hashlib.sha256(p.read_bytes()).hexdigest()
                for p in files
            ):
                yield files
        except (OSError, ValueError, KeyError):
            continue  # An incomplete or damaged sibling cache is not reusable.


def reuse_python_build(files, directory):
    for source in files:
        shutil.copyfile(source, directory / "python" / source.name)
    # Existing retry caches must record the restored bytes as well.
    ready = directory / "python-ready.json"
    if ready.exists():
        expected = json.loads(ready.read_text())
        for source in files:
            target = directory / "python" / source.name
            expected[str(target.relative_to(directory))] = hashlib.sha256(
                target.read_bytes()
            ).hexdigest()
        pending = ready.with_suffix(".tmp")
        pending.write_text(json.dumps(expected, indent=2) + "\n")
        pending.replace(ready)


def build_python(workspace, planned, directory):
    if not planned["packages"]:
        return
    inventory = module("python-package-index.py")
    index = directory / "index.toml"
    index.write_text(planned["index"])
    inventory.verify_dependencies(index, workspace)
    ready = directory / "python-ready.json"
    if ready.exists():
        expected = json.loads(ready.read_text())
        if all(
            (directory / path).is_file()
            and hashlib.sha256((directory / path).read_bytes()).hexdigest() == digest
            for path, digest in expected.items()
        ):
            return  # Keep identical artifacts across interrupted-upload retries.
        raise RuntimeError(
            f"Cached build artifacts changed: {directory}. Move this directory aside and retry."
        )
    artifacts = directory / "python"
    artifacts.mkdir(exist_ok=True)
    pending = []
    for package in planned["packages"]:
        cached = next(cached_python_builds(package, directory), None)
        if cached:
            reuse_python_build(cached, directory)
            print(
                f"==> Reusing Python build {package['name']}=={package['version']}",
                flush=True,
            )
        else:
            pending.append(package)
    with tempfile.TemporaryDirectory(prefix="mn-component-build-") as staging:
        rows = Path(staging) / "packages.tsv"
        rows.write_text(
            "".join(
                f"{p['name']}\t{workspace / p['path']}\t{','.join(p.get('build_formats') or ['sdist', 'wheel'])}\t{p['version']}\n"
                for p in pending
            )
        )
        if pending:
            module("stage-python-sources.py").stage_sources(
                rows, Path(staging) / "sources"
            )
        for line in rows.read_text().splitlines():
            name, path, formats, version = line.split("\t")
            staged = Path(path)
            relative = next(p["path"] for p in planned["packages"] if p["name"] == name)
            metadata = planned["metadata"].get(str(Path(relative) / "pyproject.toml"))
            if metadata:
                (staged / "pyproject.toml").write_text(metadata)
            env = {
                **os.environ,
                "SETUPTOOLS_SCM_PRETEND_VERSION": version,
            }
            run(
                sys.executable,
                "-m",
                "build",
                staged,
                "--outdir",
                artifacts,
                *["--" + fmt for fmt in formats.split(",")],
                env=env,
            )
    files = sorted(artifacts.iterdir())
    run(sys.executable, "-m", "twine", "check", *files)
    module("validate-python-dists.py").validate(
        index, artifacts, required_names={p["name"] for p in planned["packages"]}
    )
    from packaging.utils import (
        canonicalize_name,
        parse_sdist_filename,
        parse_wheel_filename,
    )
    from packaging.version import Version

    versions = {
        canonicalize_name(p["name"]): Version(p["version"]) for p in planned["packages"]
    }
    for artifact in files:
        name, version, *_ = (
            parse_wheel_filename(artifact.name)
            if artifact.suffix == ".whl"
            else parse_sdist_filename(artifact.name)
        )
        if (
            canonicalize_name(name) not in versions
            or versions[canonicalize_name(name)] != version
        ):
            raise RuntimeError(f"Unexpected build artifact/version: {artifact.name}")
    ready.write_text(
        json.dumps(
            {
                str(p.relative_to(directory)): hashlib.sha256(
                    p.read_bytes()
                ).hexdigest()
                for p in files
            },
            indent=2,
        )
        + "\n"
    )


def verify_python_artifact(package, artifact, remote):
    item = remote.get(artifact.name)
    if item is None:
        raise RuntimeError(
            f"GAR content verification failed: {package}/{artifact.name} (file missing)."
        )
    # gcloud's artifacts files surface formats hash bytes as hexadecimal,
    # unlike the base64 encoding in the raw Artifact Registry REST response.
    expected = hashlib.sha256(artifact.read_bytes()).hexdigest()
    actual = [
        h.get("value") for h in item.get("hashes", []) if h.get("type") == "SHA256"
    ]
    if expected not in actual:
        reported = (
            ", ".join(str(value) for value in actual) if actual else "unavailable"
        )
        raise RuntimeError(
            f"GAR content verification failed: {package}/{artifact.name} "
            f"(SHA-256 expected {expected}, reported {reported})."
        )


def publish_python(args, planned, directory):
    from packaging.utils import canonicalize_name

    scope = [
        f"--project={args.project}",
        f"--location={args.location}",
        f"--repository={args.python_repository}",
    ]
    url = f"https://{args.location}-python.pkg.dev/{args.project}/{args.python_repository}/"
    for package in planned["packages"]:
        name = canonicalize_name(package["name"])
        artifacts = python_artifacts(package, directory)

        def remote_files():
            data = json.loads(
                run(
                    args.gcloud,
                    "artifacts",
                    "files",
                    "list",
                    *scope,
                    f"--package={name}",
                    f"--version={package['version']}",
                    "--format=json",
                    capture=True,
                )
            )
            return {
                unquote(row["name"].rsplit("/", 1)[-1]).rsplit("/", 1)[-1]: row
                for row in data
            }

        remote = remote_files()
        try:
            for path in artifacts:
                if path.name in remote:
                    verify_python_artifact(name, path, remote)
        except RuntimeError:
            # A changed release plan used to rebuild every package, including
            # already-uploaded versions whose archive timestamps then differed.
            # Restore only a complete build with matching source provenance AND
            # exact GAR hashes; never accept a different published payload.
            for cached in cached_python_builds(package, directory):
                if {p.name for p in cached} != {p.name for p in artifacts}:
                    continue
                try:
                    for path in cached:
                        if path.name in remote:
                            verify_python_artifact(name, path, remote)
                except RuntimeError:
                    continue
                reuse_python_build(cached, directory)
                print(
                    f"==> Reusing published Python build {name}=={package['version']}",
                    flush=True,
                )
                break
            else:
                raise
        missing = [path for path in artifacts if path.name not in remote]
        if missing:
            run(
                sys.executable,
                "-m",
                "twine",
                "upload",
                "--non-interactive",
                "--repository-url",
                url,
                *missing,
                env={**os.environ, "GOOGLE_CLOUD_PROJECT": args.project},
            )
        remote = remote_files()
        for path in artifacts:
            verify_python_artifact(name, path, remote)
        print(f"✓ Published {name}=={package['version']}", flush=True)


def docker_image(args, kind):
    return (
        f"{args.location}-docker.pkg.dev/{args.project}/{args.docker_repository}/"
        + DOCKER_PACKAGES[kind]
    )


def docker_tags(args, component):
    tags = [component["version"], component["version"][1:]]
    if args.update_latest:
        tags.append("latest")
    return tags


def available_generic_version(workspace, kind, version, tree, inventory):
    """Reserve versions built or published before release metadata was finalized."""
    root = workspace / "mn-deploy/dist/component-updates"
    reservations = {}
    for suffix in ("ready", "published"):
        for path in root.glob(f"*/{kind}-{suffix}.json"):
            try:
                record = json.loads(path.read_text())
                if not isinstance(record, dict):
                    continue
                source = record.get("component", record)
                reservations.setdefault(source["version"], set()).add(source["tree"])
            except (OSError, ValueError, KeyError, TypeError):
                continue
    while reservations.get(version, set()) - {tree}:
        version = "v" + inventory.patch_version(version[1:])
    return version


def generic_registry(args):
    return dict(
        project=args.project, location=args.location, repository=args.client_repository
    )


def generic_inputs(component):
    return {key: value for key, value in component.items() if key != "previous"}


def reuse_published_generic(args, component, directory):
    for path in sorted(directory.parent.glob(f"*/{component['kind']}-published.json")):
        record = json.loads(path.read_text())
        if record.get("registry") != generic_registry(args):
            continue
        recorded = {key: value for key, value in record.items() if key != "registry"}
        if generic_inputs(recorded) != generic_inputs(component):
            continue
        # A completion receipt binds source to destination; still verify every
        # remote payload and checksum before trusting it in another plan.
        run(
            sys.executable,
            LIB / "verify-generic-release.py",
            component["kind"],
            component["version"],
            "--project",
            args.project,
            "--location",
            args.location,
            "--repository",
            args.client_repository,
        )
        print(
            f"==> Reusing published {component['kind']} {component['version']}",
            flush=True,
        )
        return True
    return False


def generic_build(args, component, directory, command, env):
    kind = component["kind"]
    registry = generic_registry(args)
    for ready in sorted(directory.parent.glob(f"*/{kind}-ready.json")):
        record = json.loads(ready.read_text())
        if record.get("registry") != registry or generic_inputs(
            record["component"]
        ) != generic_inputs(component):
            continue
        artifacts = ready.parent / f"{kind}-artifacts"
        files = {
            p.name: file_hash(p)
            for p in artifacts.iterdir()
            if p.is_file() and not p.is_symlink()
        }
        if not files or files != record["files"]:
            raise RuntimeError(
                f"Cached generic artifacts changed: {artifacts}. Restore the original build before retrying."
            )
        print(f"==> Reusing {kind} build {component['version']}", flush=True)
        return artifacts
    artifacts = directory / f"{kind}-artifacts"
    # Promote only complete builds; a failed build cannot become retry input.
    with tempfile.TemporaryDirectory(prefix=f".{kind}-build-", dir=directory) as temp:
        output = Path(temp) / "artifacts"
        run(*command, "--output", output, env=env)
        verifier = module("verify-generic-release.py")
        verifier.verify(kind, lambda name: (output / name).read_bytes())
        if artifacts.exists():
            shutil.rmtree(artifacts)
        output.replace(artifacts)
    write_json(
        directory / f"{kind}-ready.json",
        dict(
            component=component,
            registry=registry,
            files={p.name: file_hash(p) for p in artifacts.iterdir()},
        ),
    )
    return artifacts


def publish_component(args, workspace, component, directory):
    kind = component["kind"]
    if kind in VERSIONED_GENERIC or kind == "sdk":
        if reuse_published_generic(args, component, directory):
            return
    with tempfile.TemporaryDirectory(prefix=f"mn-{kind}-repair-") as staging:
        if kind == "clients":
            for repo in CLIENT_REPOS:
                stage_repository(workspace / repo, Path(staging) / repo)
            run(
                "bash",
                SCRIPTS / "publish/publish-component.sh",
                "clients",
                "--version",
                component["version"],
                "--project",
                args.project,
                "--location",
                args.location,
                "--repository",
                args.client_repository,
                "--apply",
                env={
                    **os.environ,
                    "MN_GCLOUD_BIN": args.gcloud,
                    "MN_CLIENT_SOURCE_ROOT": staging,
                    "MN_WASM_ARTIFACT_CACHE": str(directory / "wasm-client-artifacts"),
                },
            )
            # The native web UI proxy is built from mn-api, so it shares the API version.
            # Client-only (--no-runtime) installs never use it.
            if getattr(args, "no_web_ui_server", False):
                return
            run(
                "bash",
                SCRIPTS / "publish/publish-component.sh",
                "web-ui-server",
                "--version",
                component["version"],
                "--project",
                args.project,
                "--location",
                args.location,
                "--repository",
                args.client_repository,
                "--source-root",
                staging,
                "--apply",
                env={**os.environ, "MN_GCLOUD_BIN": args.gcloud},
            )
            return
        if kind in VERSIONED_GENERIC or kind == "sdk":
            env = {
                **os.environ,
                "MN_GCLOUD_BIN": args.gcloud,
                "MN_MOTIFS_SOURCE_ROOT": str(workspace),
                "MN_SKILLS_SOURCE_ROOT": str(workspace),
                "MN_SDK_SOURCE_ROOT": str(workspace),
            }
            command = [
                "bash",
                SCRIPTS / "publish/publish-component.sh",
                kind,
                "--version",
                component["version"],
                "--project",
                args.project,
                "--location",
                args.location,
                "--repository",
                args.client_repository,
            ]
            upload = command.copy()
            if kind == "sdk":
                # Build the planned commit with the release version written in.
                sdk = Path(staging) / "mn-sdk"
                stage_repository(workspace / "mn-sdk", sdk)
                for name in component.get("dependencies", {}):
                    stage_repository(workspace / name, Path(staging) / name)
                for path, text in component["files"].items():
                    (sdk / path).write_text(text)
                env["MN_SDK_SOURCE_ROOT"] = staging
            else:
                # Build exactly the commit that was planned, never a same-named aggregate tag.
                command += [
                    "--ref",
                    git(workspace / component["repo"], "rev-parse", "HEAD"),
                ]
            artifacts = generic_build(args, component, directory, command, env)
            run(*upload, "--artifacts", artifacts, "--apply", env=env)
            return
        target = Path(staging) / "source"
        stage_repository(workspace / component["repo"], target)
        if kind == "web-ui":
            run(
                "bash",
                SCRIPTS / "publish/publish-component.sh",
                "web-ui",
                "--apply",
                "--version",
                component["version"],
                "--web-ui-dir",
                target,
                "--dist-dir",
                directory / "web-ui",
                "--project",
                args.project,
                "--location",
                args.location,
                "--repository",
                args.npm_repository,
                env={**os.environ, "MN_GCLOUD_BIN": args.gcloud},
            )
            return
        image = docker_image(args, kind)
        tags = docker_tags(args, component)
        if container_engine(args) == "podman":
            publish_image_with_podman(args, workspace, component, target, directory)
            return
        run(
            args.gcloud,
            "auth",
            "configure-docker",
            f"{args.location}-docker.pkg.dev",
            "--quiet",
        )
        if args.qemu == "always" or (
            args.qemu == "auto"
            and os.uname().machine in ("arm64", "aarch64")
            and "linux/amd64" in args.platforms.split(",")
        ):
            run(
                args.docker,
                "run",
                "--privileged",
                "--rm",
                "tonistiigi/binfmt@sha256:400a4873b838d1b89194d982c45e5fb3cda4593fbfd7e08a02e76b03b21166f0",
                "--install",
                "amd64",
            )
        metadata = directory / f"{kind}-image.json"
        command = [
            args.docker,
            "buildx",
            "build",
            "--push",
            "--platform",
            args.platforms,
            "--file",
            str(target / "Dockerfile"),
            "--metadata-file",
            str(metadata),
            "--label",
            f"org.opencontainers.image.version={component['version']}",
            "--label",
            f"org.opencontainers.image.revision={git(workspace / component['repo'], 'rev-parse', 'HEAD')}",
        ]
        for tag in tags:
            command += ["--tag", f"{image}:{tag}"]
        if kind == "membrane":
            command += ["--target", "runtime"]
        else:
            command += [
                "--build-arg",
                "CORE_RELEASE_TAG=" + component["version"],
                "--build-arg",
                "CORE_REVISION="
                + git(workspace / component["repo"], "rev-parse", "HEAD"),
                "--build-arg",
                "ERL_AFLAGS=+JMsingle true",
            ]
        command += [str(target)]
        run(*command)
        digest = json.loads(metadata.read_text())["containerimage.digest"]
        for tag in tags:
            manifest = json.loads(
                run(
                    args.docker,
                    "buildx",
                    "imagetools",
                    "inspect",
                    image + ":" + tag,
                    "--format",
                    "{{json .Manifest}}",
                    capture=True,
                )
            )
            if manifest["digest"] != digest:
                raise RuntimeError(f"GAR image verification failed: {image}:{tag}")


def container_engine(args):
    engine = getattr(args, "engine", "auto")
    if engine != "auto":
        return engine
    return "docker" if shutil.which(args.docker) else "podman"


def registry_manifest_digest(args, kind, tag):
    """Read a tag's manifest digest anonymously, as an installer would."""
    import urllib.request

    request = urllib.request.Request(
        f"https://{args.location}-docker.pkg.dev/v2/{args.project}/"
        f"{args.docker_repository}/{DOCKER_PACKAGES[kind]}/manifests/{tag}",
        method="HEAD",
        headers={
            "Accept": ", ".join(
                (
                    "application/vnd.oci.image.index.v1+json",
                    "application/vnd.docker.distribution.manifest.list.v2+json",
                )
            )
        },
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        return response.headers["Docker-Content-Digest"]


def publish_image_with_podman(args, workspace, component, target, directory):
    """Build a multi-arch manifest list with Podman and push it to every tag.

    Membrane uses its cross-compiling Containerfile. On ARM, Core's Rust host
    is cross-compiled for amd64 while its runtime stages use QEMU. The pushed
    digest is recorded in the same metadata file the buildx path writes.
    """
    kind = component["kind"]
    image = docker_image(args, kind)
    tags = docker_tags(args, component)
    revision = git(workspace / component["repo"], "rev-parse", "HEAD")
    local = f"localhost/mn-release-{kind}:{component['version']}"
    if subprocess.run(["podman", "manifest", "exists", local]).returncode == 0:
        run("podman", "manifest", "rm", local, capture=True)
    command = [
        "podman",
        "build",
        "--platform",
        args.platforms,
        "--manifest",
        local,
        "--label",
        f"org.opencontainers.image.version={component['version']}",
        "--label",
        f"org.opencontainers.image.revision={revision}",
    ]
    if kind == "membrane":
        command += [
            "--target",
            "runtime",
            "--file",
            str(SCRIPTS / "release/membrane.Containerfile"),
        ]
    else:
        command += [
            "--build-arg",
            "CORE_RELEASE_TAG=" + component["version"],
            "--build-arg",
            "CORE_REVISION=" + revision,
            "--build-arg",
            "ERL_AFLAGS=+JMsingle true",
        ]
    with tempfile.TemporaryDirectory(prefix="mn-core-build-") as build_dir:
        if kind == "core":
            dockerfile = target / "Dockerfile"
            if (
                os.uname().machine in ("arm64", "aarch64")
                and args.qemu != "never"
                and "linux/amd64" in (p.strip() for p in args.platforms.split(","))
            ):
                dockerfile = Path(build_dir) / "Dockerfile"
                run(
                    sys.executable,
                    LIB / "core-cross-dockerfile.py",
                    target / "Dockerfile",
                    dockerfile,
                )
            command += ["--file", str(dockerfile)]
        run(*command, str(target))
    with tempfile.TemporaryDirectory(prefix="mn-podman-auth-") as private:
        # A private auth file keeps the token out of the user's Podman config.
        authfile = Path(private) / "auth.json"
        authfile.write_text('{"auths":{}}\n')
        token = run(args.gcloud, "auth", "print-access-token", capture=True)
        login = subprocess.run(
            [
                "podman",
                "login",
                "--authfile",
                str(authfile),
                "--username",
                "oauth2accesstoken",
                "--password-stdin",
                f"{args.location}-docker.pkg.dev",
            ],
            input=token,
            text=True,
            capture_output=True,
        )
        if login.returncode:
            raise RuntimeError("podman login to GAR failed.")
        digest = None
        for tag in tags:
            digestfile = Path(private) / "digest"
            run(
                "podman",
                "manifest",
                "push",
                "--authfile",
                str(authfile),
                "--all",
                "--digestfile",
                str(digestfile),
                local,
                f"docker://{image}:{tag}",
            )
            pushed = digestfile.read_text().strip()
            if digest not in (None, pushed):
                raise RuntimeError(f"Podman pushed different manifests for {image}.")
            digest = pushed
    for tag in tags:
        if registry_manifest_digest(args, kind, tag) != digest:
            raise RuntimeError(f"GAR image verification failed: {image}:{tag}")
    write_json(directory / f"{kind}-image.json", {"containerimage.digest": digest})


def deploy_changes(planned):
    support = f"install_support/{planned['support']}"
    return {
        f"{support}/package-index/python-packages.toml": (None, planned["index"]),
        f"{support}/docker-compose.yml": (None, planned["compose"]),
        "package-index/python-packages.toml": (
            planned["original_index"],
            planned["index"],
        ),
        "package-index/component-sources.json": (
            planned["original_manifest"],
            json.dumps(planned["manifest"], indent=2) + "\n",
        ),
        "docker-compose.yml": (planned["original_compose"], planned["compose"]),
        "install.sh": (planned["original_installer"], planned["installer"]),
    }


def write_file(path, content, *, mode=None):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".mn-release-", dir=path.parent) as staging:
        staged = Path(staging) / path.name
        staged.write_bytes(content)
        if mode is not None:
            staged.chmod(mode)
        elif path.exists():
            shutil.copymode(path, staged)
        staged.replace(path)


def write_json(path, value):
    write_file(path, (json.dumps(value, indent=2) + "\n").encode())


def finish(workspace, planned, previous_projects=None):
    deploy = workspace / "mn-deploy"
    support = deploy / "install_support" / planned["support"]
    if previous_projects is None and support.exists():
        raise RuntimeError(f"Immutable support snapshot already exists: {support}")
    changes = {
        deploy / path: content for path, content in deploy_changes(planned).items()
    }
    for relative, content in planned["metadata"].items():
        path = workspace / relative
        previous = (
            path.read_text()
            if previous_projects is None
            else previous_projects[relative]
        )
        changes[path] = (previous, content)
    # A retry can encounter a mix of original and already finalized files.
    # Check every input before replacing any file.
    pending = {}
    for path, (previous, content) in changes.items():
        current = path.read_text() if path.exists() else None
        if current != previous and (previous_projects is None or current != content):
            raise RuntimeError(
                f"{path.name} changed during publishing. Reconcile {path} and rerun."
            )
        if current != content:
            pending[path] = content
    for path, content in pending.items():
        write_file(path, content.encode())


def check_release_repo(repo, *clean_paths):
    if not repo.is_dir() or git(repo, "rev-parse", "--show-toplevel") != str(
        repo.resolve()
    ):
        raise RuntimeError(f"Expected a Git checkout at {repo}.")
    if (
        git(repo, "branch", "--show-current") != "main"
        or "origin" not in git(repo, "remote").splitlines()
    ):
        raise RuntimeError(
            f"Use the main branch with an origin remote in {repo} before applying."
        )
    if clean_paths and git(repo, "status", "--porcelain", "--", *clean_paths):
        raise RuntimeError(
            f"Commit or stash local changes to the release files in {repo} before applying."
        )


def commit_and_push(repo, paths, message):
    # A path-limited commit keeps unrelated staged changes in the index.
    if git(repo, "status", "--porcelain", "--", *paths):
        staged = git(repo, "diff", "--cached", "--name-only", "--", *paths).splitlines()
        if staged and git(repo, "diff", "--name-only", "--", *staged):
            raise RuntimeError(
                f"Reconcile staged and unstaged release changes in {repo}, then rerun."
            )
        git(repo, "add", "--", *paths)
        run("git", "-C", repo, "commit", "-m", message, "--only", "--", *paths)
    commit = git(repo, "rev-parse", "refs/heads/main")
    if git(repo, "diff", "--name-only", commit, "--", *paths):
        raise RuntimeError(
            f"Release files in {repo} differ from main. Reconcile them and rerun."
        )
    print(f"==> Pushing {repo.name} to origin/main", flush=True)
    run(
        "git",
        "-C",
        repo,
        "push",
        "--no-follow-tags",
        "origin",
        f"{commit}:refs/heads/main",
        env={**os.environ, "GIT_TERMINAL_PROMPT": "0"},
    )
    return commit


def file_hash(path):
    return hashlib.sha256(path.read_bytes()).hexdigest() if path.exists() else None


def website_scripts():
    public = WEBSITE / "public"
    if not public.is_dir() or public.is_symlink():
        raise RuntimeError(f"Expected a public directory at {public}.")
    paths = [f"public/{name}" for name in INSTALL_SCRIPTS]
    if any((WEBSITE / path).is_symlink() for path in paths):
        raise RuntimeError(f"Expected regular installer scripts in {public}.")
    return paths


def website_snapshot(planned=None):
    paths = website_scripts()
    entry = WEBSITE / paths[0]
    if (
        planned is not None
        and not planned["packages"]
        and [c["kind"] for c in planned["components"]] == ["clients"]
        and re.search(rb"^mn_public_client_version=", entry.read_bytes(), re.M)
    ):
        version = planned["components"][0]["version"]
        if not version.startswith("v") or not VERSION.fullmatch(version[1:]):
            raise RuntimeError(f"Invalid client installer version {version!r}.")
        asset = f"public/install-client-{version}.sh"
        check_release_repo(WEBSITE, paths[0], asset)
        return {
            paths[0]: file_hash(entry),
            "client_entry_blob": git(WEBSITE, "rev-parse", f"HEAD:{paths[0]}"),
            "client_version": version,
        }
    check_release_repo(WEBSITE, *paths)
    return {path: file_hash(WEBSITE / path) for path in paths}


def released_script(deploy, commit, name):
    entry = git(deploy, "ls-tree", commit, "--", name).partition(" ")[0]
    if entry not in {"100644", "100755"}:
        raise RuntimeError(f"Expected a regular {name} in the pushed mn-deploy commit.")
    data = subprocess.check_output(
        ["git", "-C", str(deploy), "cat-file", "blob", f"{commit}:{name}"]
    )
    return data, int(entry, 8) & 0o777


def publish_client_installer(deploy, commit, previous):
    entry = "public/install.sh"
    version = previous["client_version"]
    asset = f"public/install-client-{version}.sh"
    installer, mode = released_script(deploy, commit, "install.sh")
    digest = hashlib.sha256(installer).hexdigest()
    base = subprocess.check_output(
        ["git", "-C", str(WEBSITE), "cat-file", "blob", previous["client_entry_blob"]]
    )
    updated = base.decode()
    for name, pattern, value in (
        ("version", r"v[0-9]+\.[0-9]+\.[0-9]+", version),
        ("sha256", r"[a-f0-9]{64}", digest),
    ):
        setting = f"mn_public_client_{name}"
        updated, matches = re.subn(
            rf"^{setting}='{pattern}'$", f"{setting}='{value}'", updated, flags=re.M
        )
        if matches != 1:
            raise RuntimeError(f"Expected one {setting} in the website installer.")
    updated = updated.encode()
    if file_hash(WEBSITE / entry) not in (
        previous[entry],
        hashlib.sha256(updated).hexdigest(),
    ):
        raise RuntimeError("The website installer changed during publishing.")
    target = WEBSITE / asset
    if target.is_symlink() or file_hash(target) not in (None, digest):
        raise RuntimeError(f"The versioned client installer {asset} already differs.")
    write_file(target, installer, mode=mode)
    write_file(WEBSITE / entry, updated)
    commit_and_push(WEBSITE, [entry, asset], f"Publish Wasm client installer {version}")


def publish_scripts(deploy, commit, previous, support):
    paths = website_scripts()
    if "client_entry_blob" in previous:
        publish_client_installer(deploy, commit, previous)
        return
    copies = []
    for name, relative in zip(INSTALL_SCRIPTS, paths, strict=True):
        target = WEBSITE / relative
        current = file_hash(target)
        data, mode = released_script(deploy, commit, name)
        digest = hashlib.sha256(data).hexdigest()
        # A snapshot from before a script was added has no entry for it.
        if current not in (previous.get(relative), digest):
            raise RuntimeError(
                f"{target} changed during publishing. Reconcile it and rerun."
            )
        if current != digest or stat.S_IMODE(target.stat().st_mode) != mode:
            copies.append((target, data, mode))
    for target, data, mode in copies:
        write_file(target, data, mode=mode)
    commit_and_push(WEBSITE, paths, f"Publish installer scripts for {support}")


def registry_images(args, kind, gar):
    image = docker_image(args, kind)
    rows = gar.run_gcloud(
        args.gcloud, "docker", "images", "list", image, "--include-tags"
    )
    return {
        unquote(row["version"]): row["tags"] for row in rows if row["package"] == image
    }


def record_old_images(args, planned, directory):
    # Record the old tag targets before any repair can move them. Keep this
    # snapshot across retries, including failures after a buildx push.
    snapshot = directory / "old-images.json"
    if snapshot.exists():
        return json.loads(snapshot.read_text())
    gar = module("clean-artifact-registry.py")
    images = {}
    for component in planned["components"]:
        kind = component["kind"]
        if kind not in DOCKER_PACKAGES:
            continue
        if (directory / f"{kind}-image.json").exists():
            print(
                f"warning: No pre-repair digest recorded for {kind}; retaining its older images.",
                flush=True,
            )
            continue
        tags = set(docker_tags(args, component))
        images[kind] = [
            digest
            for digest, aliases in registry_images(args, kind, gar).items()
            if DIGEST.fullmatch(digest) and tags.intersection(aliases)
        ]
    write_json(snapshot, images)
    return images


def remove_old_versions(args, planned, old_images, directory):
    from packaging.utils import canonicalize_name
    from packaging.version import Version

    gar = module("clean-artifact-registry.py")
    root = f"projects/{args.project}/locations/{args.location}/repositories"
    old = {
        p["name"]: p["version"]
        for p in tomllib.loads(planned["original_index"])["packages"]
    }
    packages = [
        (
            args.python_repository,
            canonicalize_name(p["name"]),
            str(Version(old[p["name"]])),
            str(Version(p["version"])),
        )
        for p in planned["packages"]
    ]
    packages.extend(
        (
            args.npm_repository,
            "mirrorneuron-web-ui",
            c["previous"][1:],
            c["version"][1:],
        )
        for c in planned["components"]
        if c["kind"] == "web-ui"
    )
    deletions = []
    for repo, name, previous, replacement in packages:
        versions = f"{root}/{repo}/packages/{name}/versions/"
        rows = gar.run_gcloud(
            args.gcloud,
            "versions",
            "list",
            f"--project={args.project}",
            f"--location={args.location}",
            f"--repository={repo}",
            f"--package={name}",
        )
        available = {
            unquote(gar.resource_name(row, versions)[len(versions) :]) for row in rows
        }
        if replacement not in available:
            raise RuntimeError(
                f"Replacement GAR version is missing: {name}@{replacement}."
            )
        if previous != replacement and previous in available:
            print(
                f"==> Retaining {name}@{previous}: installed nodes and immutable snapshots may still pin it.",
                flush=True,
            )
    for component in planned["components"]:
        kind = component["kind"]
        if not old_images.get(kind):
            continue
        live = registry_images(args, kind, gar)
        metadata = json.loads((directory / f"{kind}-image.json").read_text())
        replacement = metadata["containerimage.digest"]
        if not set(docker_tags(args, component)).issubset(live.get(replacement, [])):
            raise RuntimeError(f"Replacement GAR tags changed for {kind}.")
        versions = f"{root}/{args.docker_repository}/packages/{DOCKER_PACKAGES[kind]}/versions/"
        for digest in old_images[kind]:
            if DIGEST.fullmatch(digest) and digest != replacement and digest in live:
                if live[digest]:
                    print(
                        f"==> Retaining {kind}@{digest} with tags {', '.join(live[digest])}",
                        flush=True,
                    )
                else:
                    deletions.append((versions + digest, False))
    for version, delete_tags in deletions:
        print(f"==> Deleting {version}", flush=True)
        gar.delete_version(
            args.gcloud,
            gar.Deletion(version, ()),
            args.project,
            delete_tags=delete_tags,
        )
    print(f"✓ Removed {len(deletions)} superseded GAR version(s).", flush=True)


def publish_clients_to_ios(args, workspace, installer):
    publisher = module("publish-clients-to-ios.py")
    app = publisher.app_directory(workspace)
    versions = {
        package: default(installer, setting)
        for package, setting in zip(CLIENT_REPOS, CLIENT_SETTINGS, strict=True)
    }
    publisher.publish(app, versions, **generic_registry(args))


def release_options(args):
    options = {
        option: getattr(args, option)
        for option in (
            "project",
            "location",
            "python_repository",
            "npm_repository",
            "client_repository",
            "docker_repository",
            "update_latest",
            "publish_scripts",
            "remove_old_versions",
        )
    }
    if getattr(args, "python_packages", None):
        options["python_packages"] = sorted(args.python_packages)
    if args.publish_clients_to_ios:
        options["ios_app_dir"] = str(
            module("publish-clients-to-ios.py").app_directory(
                args.workspace_root.resolve()
            )
        )
    return options


def complete_release(args, workspace, pending, state):
    planned = state["plan"]
    support = planned["support"]
    deploy = workspace / "mn-deploy"
    check_release_repo(deploy)
    if args.publish_scripts:
        check_release_repo(WEBSITE)
        for name, digest in state["website_sources"].items():
            if (
                git(deploy, "status", "--porcelain", "--", name)
                or file_hash(deploy / name) != digest
            ):
                raise RuntimeError(
                    f"{name} changed during publishing. Reconcile it and rerun."
                )
    finish(workspace, planned, state["previous_projects"])
    commit = commit_and_push(
        deploy, list(deploy_changes(planned)), f"Update component support to {support}"
    )
    if args.publish_scripts:
        publish_scripts(deploy, commit, state["website"], support)
    if args.publish_clients_to_ios:
        publish_clients_to_ios(args, workspace, planned["installer"])
    if args.remove_old_versions:
        remove_old_versions(
            args, planned, state["old_images"], pending.parent / state["identity"]
        )
    pending.unlink()
    print(f"✓ Published component updates and pushed support {support}.")
    if planned["metadata"]:
        print(
            "Next: commit the updated pyproject.toml versions in the affected source repositories."
        )


def main():
    parser = argparse.ArgumentParser(
        prog="scripts/release.sh changed",
        description=__doc__,
        epilog=(
            "Default is a local preview; no builds, Git fetches, version edits or uploads. "
            "Requires Python 3.12+ with packaging (plus build/twine for --apply), clean committed "
            "component repositories, gcloud, npm/Node for Web UI, and Podman (or Docker Buildx) for images. "
            "Apply commits generated mn-deploy support files and pushes origin/main."
        ),
    )
    parser.add_argument(
        "--apply",
        action="store_true",
        help="Build and verify GAR releases, then commit and push updated pins and support.",
    )
    parser.add_argument(
        "--plan", "--dry-run", action="store_true", help="Preview only (the default)."
    )
    parser.add_argument(
        "--publish-scripts",
        action="store_true",
        help=f"With --apply, copy {', '.join(INSTALL_SCRIPTS)} to {WEBSITE}/public, then commit and push them.",
    )
    parser.add_argument(
        "--publish-clients-to-ios",
        action="store_true",
        help="With --apply, copy the verified client Wasms from GAR into the local iOS app.",
    )
    parser.add_argument(
        "--remove-old-versions",
        action="store_true",
        help="With --apply --publish-scripts, delete replaced untagged Docker digests after both pushes; retain Python/npm pins for installed nodes.",
    )
    parser.add_argument(
        "--only",
        nargs="+",
        choices=[
            "python",
            "clients",
            "web-ui",
            "core",
            "membrane",
            *VERSIONED_GENERIC,
            "sdk",
        ],
        default=[
            "python",
            "clients",
            "web-ui",
            "core",
            "membrane",
            *VERSIONED_GENERIC,
            "sdk",
        ],
        help="Limit changed component types.",
    )
    parser.add_argument("--workspace-root", type=Path, default=SCRIPTS.parent.parent)
    parser.add_argument(
        "--project",
        default=os.environ.get("MN_GAR_PROJECT", "mirrorneuron-public-packages"),
    )
    parser.add_argument(
        "--location", default=os.environ.get("MN_GAR_LOCATION", "us-central1")
    )
    parser.add_argument(
        "--python-repository",
        default=os.environ.get("MN_GAR_REPOSITORY", "agent-skills"),
    )
    parser.add_argument(
        "--npm-repository",
        default=os.environ.get("MN_GAR_NPM_REPOSITORY", "mirrorneuron-npm"),
    )
    parser.add_argument("--client-repository", default="mirrorneuron-binaries")
    parser.add_argument("--docker-repository", default="mirrorneuron-runtime")
    parser.add_argument("--platforms", default="linux/amd64,linux/arm64")
    parser.add_argument("--qemu", choices=["auto", "always", "never"], default="auto")
    parser.add_argument(
        "--update-latest",
        action="store_true",
        help="Also move Docker latest tags to repaired images.",
    )
    parser.add_argument("--gcloud", default=os.environ.get("MN_GCLOUD_BIN", "gcloud"))
    parser.add_argument(
        "--python-packages",
        nargs="+",
        help="Publish only these indexed Python packages; preserve all other package pins.",
    )
    parser.add_argument("--docker", default=os.environ.get("MN_DOCKER_BIN", "docker"))
    parser.add_argument(
        "--no-web-ui-server",
        action="store_true",
        help="Publish the client Wasm components without the native web UI proxy.",
    )
    parser.add_argument(
        "--engine",
        choices=["auto", "docker", "podman"],
        default=os.environ.get("MN_CONTAINER_ENGINE", "podman"),
        help="Image builder: Podman manifest lists (default) or Docker Buildx. auto uses Docker when installed.",
    )
    args = parser.parse_args()
    if args.apply and args.plan:
        parser.error("--apply and --plan/--dry-run are mutually exclusive")
    if (args.publish_scripts or args.remove_old_versions) and not args.apply:
        parser.error(
            "--publish-scripts and --remove-old-versions are apply-only options"
        )
    if args.publish_clients_to_ios and not args.apply:
        parser.error("--publish-clients-to-ios requires --apply")
    if args.remove_old_versions and not args.publish_scripts:
        parser.error("--remove-old-versions requires --publish-scripts")
    workspace = args.workspace_root.resolve()
    cache = workspace / "mn-deploy/dist/component-updates"
    if not args.apply:
        update(args, workspace, cache)
        return
    if not (workspace / "mn-deploy").is_dir():
        raise RuntimeError(f"Cannot find mn-deploy in {workspace}.")
    if args.publish_clients_to_ios:
        publisher = module("publish-clients-to-ios.py")
        publisher.destination(publisher.app_directory(workspace))
    cache.mkdir(parents=True, exist_ok=True)
    with (cache / ".apply.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise RuntimeError(
                "Another component apply is running in this checkout."
            ) from exc
        update(args, workspace, cache)


def update(args, workspace, cache):
    pending = cache / "pending-release.json"
    if pending.exists():
        state = json.loads(pending.read_text())
        print(
            f"==> Pending release finalization for {state['plan']['support']}",
            flush=True,
        )
        if not args.apply:
            print("Next: rerun the original --apply command to finish publishing.")
            return
        options = release_options(args)
        if not any(c["kind"] == "clients" for c in state["plan"]["components"]):
            state["options"].setdefault(
                "client_repository", options["client_repository"]
            )
        if state["options"] != options:
            raise RuntimeError(
                "Rerun with the original registry and publication options to finish the pending release."
            )
        complete_release(args, workspace, pending, state)
        return
    planned = plan(
        workspace,
        set(args.only),
        include_web_ui_server=not args.no_web_ui_server,
        python_packages=getattr(args, "python_packages", None),
    )
    print(
        f"Core stays {planned['core']}; installer stays {planned['runtime']}.",
        flush=True,
    )
    old = {
        p["name"]: p["version"]
        for p in tomllib.loads(planned["original_index"])["packages"]
    }
    for package in planned["packages"]:
        print(
            f"==> Python {package['name']}: {old[package['name']]} -> {package['version']}",
            flush=True,
        )
    native_app = any(
        p["name"] == "mirrorneuron-computer-use-skill" for p in planned["packages"]
    )
    if native_app:
        print(
            "==> Native mirrorneuron-pc-use: verify/publish notarized GAR artifacts before the skill wheel.",
            flush=True,
        )
    for component in planned["components"]:
        if component["kind"] in DOCKER_PACKAGES:
            action = f"repair {component['version']} from HEAD"
        elif component["previous"] == component["version"]:
            action = f"first release {component['version']}"
        else:
            action = f"{component['previous']} -> {component['version']}"
        print(f"==> {component['kind']}: {action}", flush=True)
    for repo in planned["dirty"]:
        print(
            f"warning: {repo} has uncommitted work; preview uses committed source. Commit or stash before --apply.",
            flush=True,
        )
    if args.apply:
        ensure_sources(workspace, planned)
    if not planned["packages"] and not planned["components"]:
        print("✓ No changed components to publish.")
        if args.apply and args.publish_clients_to_ios:
            publish_clients_to_ios(args, workspace, planned["installer"])
        return
    print(f"==> New support/package index: {planned['support']}", flush=True)
    if not args.apply:
        print("Next: rerun with --apply to publish this component set.")
        return
    deploy = workspace / "mn-deploy"
    deploy_paths = list(deploy_changes(planned))
    website = website_snapshot(planned) if args.publish_scripts else None
    website_sources = {}
    if website is not None and "client_entry_blob" not in website:
        # The release itself updates install.sh, and deploy_changes covers it.
        for name in INSTALL_SCRIPTS:
            if name == "install.sh":
                continue
            source = deploy / name
            if not source.is_file() or source.is_symlink():
                raise RuntimeError(f"Expected a regular script at {source}.")
            website_sources[name] = file_hash(source)
        deploy_paths.extend(website_sources)
    check_release_repo(deploy, *deploy_paths)
    deploy_head = git(deploy, "rev-parse", "HEAD")
    required = ["PYTHON"] if planned["packages"] else []
    if any(c["kind"] == "web-ui" for c in planned["components"]):
        required.append("NPM")
    if any(c["kind"] in GENERIC_KINDS for c in planned["components"]):
        required.append("GENERIC")
    if any(c["kind"] in DOCKER_PACKAGES for c in planned["components"]):
        required.append("DOCKER")
        if container_engine(args) == "podman":
            run("podman", "info", capture=True)
        else:
            run(args.docker, "info", capture=True)
            run(args.docker, "buildx", "version", capture=True)
    for kind in required:
        repo = {
            "PYTHON": args.python_repository,
            "NPM": args.npm_repository,
            "DOCKER": args.docker_repository,
            "GENERIC": args.client_repository,
        }[kind]
        data = json.loads(
            run(
                args.gcloud,
                "artifacts",
                "repositories",
                "describe",
                repo,
                f"--project={args.project}",
                f"--location={args.location}",
                "--format=json",
                capture=True,
            )
        )
        if (
            data["format"] != kind
            or data.get("mode", "STANDARD_REPOSITORY") != "STANDARD_REPOSITORY"
        ):
            raise RuntimeError(f"{repo} must be a standard {kind} repository.")
        if kind == "DOCKER" and data.get("dockerConfig", {}).get("immutableTags"):
            raise RuntimeError(
                "Docker repository has immutable tags; same-tag repair is unavailable."
            )
    run(args.gcloud, "auth", "print-access-token", capture=True)
    identity = hashlib.sha256(
        json.dumps(
            [
                planned,
                args.project,
                args.location,
                args.python_repository,
                args.npm_repository,
                args.client_repository,
                args.docker_repository,
                args.platforms,
                args.update_latest,
            ],
            sort_keys=True,
        ).encode()
    ).hexdigest()[:20]
    directory = cache / identity
    directory.mkdir(parents=True, exist_ok=True)
    old_images = (
        record_old_images(args, planned, directory) if args.remove_old_versions else {}
    )
    build_python(workspace, planned, directory)
    ensure_sources(workspace, planned)
    if native_app:
        run(
            sys.executable,
            SCRIPTS / "lib/publish-computer-use-app.py",
            "--skills-dir",
            workspace / "mn-skills",
            "--project",
            args.project,
            "--location",
            args.location,
            "--gcloud",
            args.gcloud,
            "--apply",
        )
    publish_python(args, planned, directory)
    for component in planned["components"]:
        marker = directory / (component["kind"] + "-published.json")
        generic = component["kind"] in VERSIONED_GENERIC or component["kind"] == "sdk"
        if generic or not marker.exists():
            publish_component(args, workspace, component, directory)
            write_json(
                marker,
                {
                    **component,
                    **({"registry": generic_registry(args)} if generic else {}),
                },
            )
    ensure_sources(workspace, planned)
    check_release_repo(deploy, *deploy_paths)
    if git(deploy, "diff", "--name-only", deploy_head, "--", *deploy_paths):
        raise RuntimeError(
            "mn-deploy release files changed during publishing. Rerun the preview."
        )
    state = dict(
        plan=planned,
        identity=identity,
        options=release_options(args),
        previous_projects={
            path: (workspace / path).read_text() for path in planned["metadata"]
        },
        website=website,
        website_sources=website_sources,
        old_images=old_images,
    )
    write_json(pending, state)
    complete_release(args, workspace, pending, state)


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, ValueError, KeyError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        print(
            "Next: resolve the failure and rerun the same command; completed builds/uploads are reused.",
            file=sys.stderr,
        )
        sys.exit(1)
