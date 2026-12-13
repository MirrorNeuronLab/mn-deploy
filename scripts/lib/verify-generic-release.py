#!/usr/bin/env python3
"""Verify every installer-required file of a public GAR generic release."""

import argparse
import hashlib
import json
import re
from urllib.parse import quote
from urllib.request import urlopen


TARGETS = (
    "aarch64-apple-darwin",
    "x86_64-apple-darwin",
    "aarch64-unknown-linux-gnu",
    "x86_64-unknown-linux-gnu",
)
PACKAGES = {
    "sdk": "mn-sdk",
    "motifs": "mn-motifs",
    "skills-wasm": "mn-skills-wasm",
    "web-ui-server": "mn-web-ui-server",
}


def verify(kind, fetch):
    def checked(name):
        data = fetch(name)
        checksum = fetch(name + ".sha256").decode("ascii").split()
        if (
            not checksum
            or not re.fullmatch(r"[0-9a-fA-F]{64}", checksum[0])
            or hashlib.sha256(data).hexdigest() != checksum[0].lower()
        ):
            raise ValueError(f"Invalid published checksum: {name}")
        return data

    if kind == "sdk":
        files = [
            f"{command}-{target}"
            for target in TARGETS
            for command in ("mn-sdk", "mn-runtime", "mn-native-sdk-grpc")
        ]
    elif kind == "web-ui-server":
        files = [f"mn-web-ui-server-{target}" for target in TARGETS]
    elif kind == "motifs":
        files = ["mn-motifs.tar.gz"]
    else:
        entries = json.loads(checked("components.json"))
        if not isinstance(entries, list) or not entries:
            raise ValueError("components.json must contain skill components")
        names = set()
        for entry in entries:
            name = entry["name"]
            if (
                not isinstance(name, str)
                or not re.fullmatch(r"[A-Za-z0-9_-]+", name)
                or name in names
            ):
                raise ValueError(f"Invalid or duplicate skill name: {name!r}")
            names.add(name)
            data = checked(name + ".wasm")
            if (
                data[:8] != b"\0asm\x0d\0\x01\0"
                or hashlib.sha256(data).hexdigest() != entry["sha256"]
            ):
                raise ValueError(f"Invalid skill component: {name}")
        return
    for name in files:
        if not checked(name):
            raise ValueError(f"Empty published artifact: {name}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kind", choices=PACKAGES)
    parser.add_argument("version")
    parser.add_argument("--project", default="mirrorneuron-public-packages")
    parser.add_argument("--location", default="us-central1")
    parser.add_argument("--repository", default="mirrorneuron-binaries")
    args = parser.parse_args()
    base = f"https://artifactregistry.googleapis.com/download/v1/projects/{args.project}/locations/{args.location}/repositories/{args.repository}/files/"

    def fetch(name):
        identity = quote(f"{PACKAGES[args.kind]}:{args.version}:{name}", safe="")
        with urlopen(base + identity + ":download?alt=media", timeout=60) as response:
            return response.read()

    try:
        verify(args.kind, fetch)
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(
            1,
            f"warning: incomplete or invalid {PACKAGES[args.kind]} {args.version}: {error}\n",
        )


if __name__ == "__main__":
    main()
