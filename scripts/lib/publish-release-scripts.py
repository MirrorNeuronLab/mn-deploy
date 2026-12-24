#!/usr/bin/env python3
"""Publish the aggregate release's tagged installers with a resumable snapshot."""

import argparse
import importlib.util
import json
from pathlib import Path
import sys


spec = importlib.util.spec_from_file_location(
    "release_changed_components",
    Path(__file__).with_name("release-changed-components.py"),
)
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


def snapshot_path(deploy, tag):
    return deploy / "dist/aggregate-releases" / tag / "website.json"


def saved_snapshot(path):
    state = json.loads(path.read_text())
    if state["website"] != str(release.WEBSITE.resolve()):
        raise RuntimeError("Resume with the original MN_WEBSITE_DIR checkout.")
    return state["previous"]


def prepare(deploy, tag):
    path = snapshot_path(deploy, tag)
    previous = release.website_snapshot()
    if path.exists():
        saved = saved_snapshot(path)
        # A snapshot from before a script was added has no entry for it, which
        # is the same as the website not having the script yet.
        if any(saved.get(name) != previous.get(name) for name in saved | previous):
            raise RuntimeError("Website installers changed since release preparation.")
    else:
        release.write_json(
            path, {"website": str(release.WEBSITE.resolve()), "previous": previous}
        )
    return previous


def publish(deploy, tag):
    release.check_release_repo(deploy)
    ref = f"refs/tags/{tag}"
    local_tag = release.git(deploy, "rev-parse", "--verify", ref)
    remote_tag = release.git(deploy, "ls-remote", "--refs", "origin", ref)
    if remote_tag != f"{local_tag}\t{ref}":
        raise RuntimeError(
            f"Release tag {tag} must be pushed to mn-deploy before publishing its installers."
        )
    commit = release.git(deploy, "rev-parse", f"{ref}^{{commit}}")

    release.check_release_repo(release.WEBSITE)
    path = snapshot_path(deploy, tag)
    previous = saved_snapshot(path) if path.exists() else prepare(deploy, tag)
    release.publish_scripts(deploy, commit, previous, tag)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("prepare", "publish"))
    parser.add_argument("tag")
    args = parser.parse_args()
    if not args.tag.startswith("v") or not release.VERSION.fullmatch(args.tag[1:]):
        parser.error("tag must be vMAJOR.MINOR.PATCH")
    action = prepare if args.action == "prepare" else publish
    action(Path(__file__).resolve().parents[2], args.tag)


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, ValueError, KeyError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        sys.exit(1)
