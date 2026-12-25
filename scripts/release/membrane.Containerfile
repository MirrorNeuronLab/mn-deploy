# Membrane's Dockerfile, with a cross-compiling builder. rustc segfaults under
# QEMU on Apple Silicon, so the builder always runs on the host architecture.
# Keep the Rust image and the runtime stage in step with Membrane/Dockerfile.
ARG DEBIAN_MIRROR=http://deb.debian.org

FROM --platform=$BUILDPLATFORM docker.io/library/rust:1.91-bookworm AS builder

ARG DEBIAN_MIRROR
ARG TARGETARCH

WORKDIR /workspace/membrane

RUN case "$TARGETARCH" in \
      amd64) echo "x86_64-unknown-linux-gnu x86-64-linux-gnu x86_64-linux-gnu" ;; \
      arm64) echo "aarch64-unknown-linux-gnu aarch64-linux-gnu aarch64-linux-gnu" ;; \
      *) echo "Unsupported architecture: $TARGETARCH" >&2; exit 1 ;; \
    esac > /tmp/target \
    && read -r triple package gnu < /tmp/target \
    && sed -i "s|http://deb.debian.org|${DEBIAN_MIRROR}|g" /etc/apt/sources.list.d/debian.sources \
    && apt-get update \
    && apt-get install -y --no-install-recommends protobuf-compiler ca-certificates cmake "g++-$package" \
    && rm -rf /var/lib/apt/lists/* \
    && rustup target add "$triple"

# Cargo resolves the whole workspace, so every member's sources are copied;
# only the engine is built. Cache mounts keep downloads and compiled dependencies
# between releases. Cargo trusts file dates, so touch makes it rebuild our crates.
# Each target has its own folder: the linker settings differ, and in a shared one
# every build would invalidate the other.
COPY membrane ./

RUN --mount=type=cache,id=mn-membrane-registry,target=/usr/local/cargo/registry \
    --mount=type=cache,id=mn-membrane-build-rust-1.91,target=/cache/target \
    find . -type f -exec touch {} + \
    && read -r triple package gnu < /tmp/target \
    && key=$(echo "$triple" | tr '-' '_') \
    && upper=$(echo "$key" | tr '[:lower:]' '[:upper:]') \
    && export "CC_$key=$gnu-gcc" "CXX_$key=$gnu-g++" "AR_$key=$gnu-ar" "CARGO_TARGET_${upper}_LINKER=$gnu-gcc" \
    && export "CARGO_TARGET_DIR=/cache/target/$triple" \
    && CARGO_BUILD_JOBS=2 cargo build --release --locked -p membrane-engine --bin mn-context-engine --target "$triple" \
    && mkdir -p target/release \
    && cp "$CARGO_TARGET_DIR/$triple/release/mn-context-engine" target/release/

# The engine is one static-TLS (rustls + bundled roots) binary: no Python,
# interpreter or package manager is needed at runtime.
FROM docker.io/library/debian:bookworm-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e AS runtime

COPY --from=builder /workspace/membrane/target/release/mn-context-engine /usr/local/bin/mn-context-engine

ENV MN_CONTEXT_ADDR=0.0.0.0:50052 \
    MN_CONTEXT_MODEL_COMPRESSION_ENABLED=false \
    CUDA_VISIBLE_DEVICES="" \
    HIP_VISIBLE_DEVICES=""
EXPOSE 50052

ENTRYPOINT ["/usr/local/bin/mn-context-engine"]
