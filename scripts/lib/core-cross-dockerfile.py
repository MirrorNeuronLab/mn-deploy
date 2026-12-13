#!/usr/bin/env python3
"""Build Core's tagged Rust host with a native ARM compiler for either target."""

import sys
from pathlib import Path

source = Path(sys.argv[1]).read_text()
stage = "FROM docker.io/library/rust:1.100.0-slim-bookworm AS wasmtime-host"
build = 'RUN cargo build --locked --release --jobs "$CARGO_BUILD_JOBS"'
if source.count(stage) != 1 or source.count(build) != 1:
    raise SystemExit(
        "error: Core Dockerfile's Rust build stage changed; cannot safely cross-compile it"
    )
source = source.replace(
    stage, stage.replace("FROM ", "FROM --platform=linux/arm64 ", 1)
)
source = source.replace(
    build,
    """ARG TARGETARCH
RUN apt-get update && apt-get install -y --no-install-recommends gcc-x86-64-linux-gnu libc6-dev-amd64-cross && rm -rf /var/lib/apt/lists/*
RUN set -eu; case "$TARGETARCH" in \\
    amd64) target=x86_64-unknown-linux-gnu; export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER=x86_64-linux-gnu-gcc ;; \\
    arm64) target=aarch64-unknown-linux-gnu ;; \\
    *) echo "Unsupported Core target: $TARGETARCH" >&2; exit 1 ;; \\
    esac; \\
    rustup target add "$target"; \\
    cargo build --locked --release --jobs "$CARGO_BUILD_JOBS" --target "$target"; \\
    mkdir -p /build/target/release; \\
    cp "/build/target/$target/release/mn-wasmtime-runner" /build/target/release/mn-wasmtime-runner""",
)
Path(sys.argv[2]).write_text(source)
