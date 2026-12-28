# Released Packages

This is the append-only record of published MirrorNeuron release artifacts.
Add a new dated section for each release; do not edit an earlier release to
represent a later publication. Record only destinations that were actually
published. Python distributions use the public GAR `agent-skills` repository;
`mirrorneuron-runtime` is Docker-only.

## 2026-07-18

| What                                              | Version             | Where                                                                                                                                        |
| ------------------------------------------------- | ------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| MirrorNeuron Core runtime                         | `v1.2.27`           | GitHub Releases (OTP tarballs). GAR: not published.                                                                                          |
| `mirrorneuron-api`                                | `1.2.27`            | PyPI; GAR Python: `agent-skills` (`https://us-central1-python.pkg.dev/mirrorneuron-public-packages/agent-skills/simple/`).                   |
| `mirrorneuron-cli`                                | `1.2.27`            | PyPI; GAR Python: `agent-skills` (`https://us-central1-python.pkg.dev/mirrorneuron-public-packages/agent-skills/simple/`).                   |
| `mirrorneuron-python-sdk`                         | `1.2.27`            | PyPI; GAR Python: `agent-skills` (`https://us-central1-python.pkg.dev/mirrorneuron-public-packages/agent-skills/simple/`).                   |
| `mirrorneuron-web-ui`                             | `1.2.27`            | npm. GAR: not published.                                                                                                                     |
| `mirrorneuron-membrane-python-sdk`                | `1.2.27`            | GAR Python: `agent-skills` (`https://us-central1-python.pkg.dev/mirrorneuron-public-packages/agent-skills/simple/`).                         |
| `membrane-context-engine` runtime image           | `v1.2.27`, `1.2.27` | GAR Docker: `mirrorneuron-runtime` (`us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/membrane-context-engine`). |
| `mirrorneuron-actor-review-skill`                 | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-autonomous-research-skill`          | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-blueprint-support-skill`            | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-client-report-skill`                | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-document-reading-skill`             | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-evidence-engine-skill`              | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-litellm-communicate-skill`          | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-llm-ocr-skill`                      | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-public-research-orchestrator-skill` | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-rag-skill`                          | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-scoring-framework-skill`            | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-w3m-browser-skill`                  | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-web-browser-skill`                  | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-websocket-stream-skill`             | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mn-prototype-actor-review-agent`                 | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mn-prototype-artifact-finalizer-agent`           | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mn-prototype-bounded-tool-loop-agent`            | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mn-prototype-entity-queue-agent`                 | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mn-prototype-stateful-step-agent`                | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mn-prototype-stream-processor-agent`             | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mn-prototype-supervised-service-agent`           | `1.2.27`            | GAR Python: `agent-skills`.                                                                                                                  |

The `latest` image tag also points to the Membrane engine release digest at
publication time, but installers must use the immutable `:v1.2.27` tag.

## 2026-07-19

| What                                      | Version             | Where                                                                                                                                        |
| ----------------------------------------- | ------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| MirrorNeuron Core runtime                 | `v1.2.29`           | GitHub Releases (OTP tarballs).                                                                                                              |
| `mirrorneuron-api`                        | `1.2.29`            | GAR Python: `agent-skills` (`https://us-central1-python.pkg.dev/mirrorneuron-public-packages/agent-skills/simple/`).                         |
| `mirrorneuron-cli`                        | `1.2.29`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-python-sdk`                 | `1.2.29`            | GAR Python: `agent-skills`.                                                                                                                  |
| `mirrorneuron-web-ui`                     | `1.2.29`            | npm. GAR: not published.                                                                                                                     |
| `mirrorneuron-membrane-python-sdk`        | `1.2.29`            | PyPI; GAR Python: `agent-skills`.                                                                                                            |
| `membrane-context-engine` runtime image   | `v1.2.29`, `1.2.29` | GAR Docker: `mirrorneuron-runtime` (`us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/membrane-context-engine`). |
| All indexed skill and agent distributions | `1.2.29`            | GAR Python: `agent-skills` — 52 packages, 103 wheel/source distributions.                                                                    |

The Membrane runtime image digest is
`sha256:4833dd00e712a054a35225b82f7b472d3fffbd41edceb64508943ede79e49bfa`.
The `latest` image tag also points to this digest at publication time, but
installers must use the immutable `:v1.2.29` tag.

## 2026-07-21

| What                                   | Version  | Where                                                                                                                |
| -------------------------------------- | -------- | -------------------------------------------------------------------------------------------------------------------- |
| `mirrorneuron-use-generic-model-skill` | `1.2.29` | GAR Python: `agent-skills` (`https://us-central1-python.pkg.dev/mirrorneuron-public-packages/agent-skills/simple/`). |

## 2026-07-29 — v1.2.31

| What                                      | Version                       | Where                                                                                                                                                                                          |
| ----------------------------------------- | ----------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| MirrorNeuron Core runtime                 | `v1.2.31`, `1.2.31`, `latest` | GitHub Releases (OTP tarballs); GAR Docker: `mirrorneuron-runtime` (`us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/mirror-neuron-core`), Linux amd64 and arm64. |
| `mirrorneuron-api`                        | `1.2.31`                      | PyPI; GAR Python: `agent-skills` (`https://us-central1-python.pkg.dev/mirrorneuron-public-packages/agent-skills/simple/`).                                                                     |
| `mirrorneuron-cli`                        | `1.2.31`                      | PyPI; GAR Python: `agent-skills`.                                                                                                                                                              |
| `mirrorneuron-python-sdk`                 | `1.2.31`                      | PyPI; GAR Python: `agent-skills`.                                                                                                                                                              |
| `mirrorneuron-web-ui`                     | `1.2.31`                      | npm.                                                                                                                                                                                           |
| `mirrorneuron-membrane-python-sdk`        | `1.2.31`                      | PyPI; GAR Python: `agent-skills`.                                                                                                                                                              |
| All indexed skill and agent distributions | `1.2.31`                      | GAR Python: `agent-skills` — 107 wheel/source distributions, including `mirrorneuron-live-video-analysis-skill`.                                                                               |
| `membrane-context-engine` runtime image   | `v1.2.31`, `1.2.31`, `latest` | GAR Docker: `mirrorneuron-runtime` (`us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/membrane-context-engine`), Linux amd64 and arm64.                            |

The Core runtime image tags all resolve to
`sha256:dad099b5485322051e6a9056c176599d82542887d348a7f570e132a8996ac630`.
The Membrane runtime image tags all resolve to
`sha256:1e904fde2ea9fae825e829a584b4402b575d0047c7ea151882be5499b607f9ed`.
The release scope excludes `otterdesk-desktop-app` and
`mirrorneuron-system-tests`.

## 2026-07-29 — mn-cli v1.2.32

| What               | Version  | Where                  |
| ------------------ | -------- | ---------------------- |
| `mirrorneuron-cli` | `1.2.32` | GitHub Releases; PyPI. |

This patch prevents the runtime update check from treating an older release
plan component as a downgrade offer. The default installer pins this CLI
version and disables periodic update checks while it starts the newly installed
runtime.

## v1.3.47 -- 2026-09-13

- GAR npm: in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml, including
  mirrorneuron-api, mirrorneuron-cli, and mirrorneuron-python-sdk.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v1.3.47, 1.3.47, and latest (pointing to this release at confirmation).
- GitHub tag: v1.3.47 across the release repositories.

## v1.3.51 -- 2026-09-13

- GAR npm: mirrorneuron-web-ui@1.3.51 in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml, including
  mirrorneuron-api, mirrorneuron-cli, and mirrorneuron-python-sdk.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v1.3.51, 1.3.51, and latest (pointing to this release at confirmation).
- GitHub tag: v1.3.51 across the release repositories.

## v1.3.52 -- 2026-09-13

- GAR npm: mirrorneuron-web-ui@1.3.52 in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml, including
  mirrorneuron-api, mirrorneuron-cli, and mirrorneuron-python-sdk.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v1.3.52, 1.3.52, and latest (pointing to this release at confirmation).
- GitHub tag: v1.3.52 across the release repositories.

## v1.3.54 -- 2026-09-16

- GAR npm: mirrorneuron-web-ui@1.3.54 in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml, including
  mirrorneuron-api, mirrorneuron-cli, and mirrorneuron-python-sdk.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v1.3.54, 1.3.54, and latest (pointing to this release at confirmation).
- GitHub tag: v1.3.54 across the release repositories.

## v1.3.55 -- 2026-09-25

- GAR npm: mirrorneuron-web-ui@1.3.55 in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml, including
  mirrorneuron-api, mirrorneuron-cli, and mirrorneuron-python-sdk.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v1.3.55, 1.3.55, and latest (pointing to this release at confirmation).
- GitHub tag: v1.3.55 across the release repositories.

## v1.3.56 -- 2026-09-25

- GAR npm: mirrorneuron-web-ui@1.3.56 in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml, including
  mirrorneuron-api, mirrorneuron-cli, and mirrorneuron-python-sdk.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v1.3.56, 1.3.56, and latest (pointing to this release at confirmation).
- GitHub tag: v1.3.56 across the release repositories.

## v1.3.57 -- 2026-09-25

- GAR npm: mirrorneuron-web-ui@1.3.57 in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml, including
  mirrorneuron-api, mirrorneuron-cli, and mirrorneuron-python-sdk.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v1.3.57, 1.3.57, and latest (pointing to this release at confirmation).
- GitHub tag: v1.3.57 across the release repositories.

## v1.3.59 -- 2026-10-10

- GAR npm: mirrorneuron-web-ui@1.3.59 in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml, including
  mirrorneuron-api, mirrorneuron-cli, and mirrorneuron-python-sdk.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v1.3.59, 1.3.59, and latest (pointing to this release at confirmation).
- GitHub tag: v1.3.59 across the release repositories.

## v1.3.60 -- 2026-10-11

- GAR npm: mirrorneuron-web-ui@1.3.60 in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml, including
  mirrorneuron-api, mirrorneuron-cli, and mirrorneuron-python-sdk.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v1.3.60, 1.3.60, and latest (pointing to this release at confirmation).
- GitHub tag: v1.3.60 across the release repositories.

## mirrorneuron-api 1.3.54 replacement -- 2026-10-11

- GAR Python: replaced only the mirrorneuron-api==1.3.54 wheel and source
  archive in mirrorneuron-public-packages/us-central1/agent-skills.
- Job UI discovery now queries the Job owner's service registry for its latest
  execution. The registered Web UI continues to use the existing iframe proxy.
- Source commit: 33352ca53e168b3f18e92fb4571ca82ad8d832c2 in mn-api.
- Verified GAR checksums and fresh public downloads for both artifacts:
  - mirrorneuron_api-1.3.54-py3-none-any.whl:
    53f9d7104ce499b6069c8fa145757b7e37599d1c37a6ae6151db807f44e3e56e
  - mirrorneuron_api-1.3.54.tar.gz:
    c552a8e30acaa4a73e0eb6b95d49ca95894466cf517fb1d932d28defe55a2138
- Package version, dependency requirements, and installer pins are unchanged.
  Existing installations require a forced reinstall to receive the replacement.

## mirrorneuron-cli 1.3.54 replacement -- 2026-10-11

- GAR Python: replaced only the mirrorneuron-cli==1.3.54 wheel and source
  archive in mirrorneuron-public-packages/us-central1/agent-skills.
- API-only sidecar restart preserves the Docker Compose Web UI endpoint in
  runtime-endpoints.json, keeping registered Job UIs on the existing iframe proxy.
- Source commit: 5d05f3220c36f9364a7ef62db779914501583102 in mn-cli.
- Verified GAR checksums and fresh public downloads for both artifacts:
  - mirrorneuron_cli-1.3.54-py3-none-any.whl:
    da4d2408d6b349c62ea833dee20a4ecd28079b71da6f012923c726deb9b8459f
  - mirrorneuron_cli-1.3.54.tar.gz:
    583b1f904d2a4512010e2ef2b13afa93ea890cf2db5ac11cdb30ef853b6f8fd2
- Package version, dependency requirements, and installer pins are unchanged.
  Existing installations require a forced reinstall to receive the replacement.

## v1.4.0 -- 2026-10-23

- GAR npm: mirrorneuron-web-ui@1.4.0 in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml, including
  mirrorneuron-api, mirrorneuron-cli, and mirrorneuron-python-sdk.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v1.4.0, 1.4.0, and latest (pointing to this release at confirmation).
- GitHub tag: v1.4.0 across the release repositories.

## Python runtime hardening — 2026-11-04

Published to the public Google Artifact Registry repository
`mirrorneuron-public-packages/us-central1/agent-skills` in prerequisite order.
Membrane 2.2.0 preceded the SDK 1.4.1 family. API and CLI candidates passed
verification against fresh public SDK downloads before their publication.

| Distribution                       | Version  |
| ---------------------------------- | -------- |
| `mirrorneuron-membrane-python-sdk` | `2.2.0`  |
| `mn-python-sdk-common`             | `1.4.1`  |
| `mn-python-sdk-web-ui`             | `1.4.1`  |
| `mn-python-sdk-models`             | `1.4.1`  |
| `mn-python-sdk-mcp`                | `1.4.1`  |
| `mn-python-sdk-collaboration`      | `1.4.1`  |
| `mn-python-sdk-rag`                | `1.4.1`  |
| `mn-python-sdk-job-response`       | `1.4.1`  |
| `mirrorneuron-python-sdk`          | `1.4.1`  |
| `mn-blueprint-blocks`              | `1.4.1`  |
| `mirrorneuron-cli`                 | `1.3.65` |
| `mirrorneuron-api`                 | `1.3.64` |

The release checks passed 312 Membrane tests, 23 cross-component contracts,
158 focused API tests, 82 focused CLI tests, the complete 660-test API suite,
and the complete CLI suite with 1,092 passes and one skip.
The API served the baseline OpenAPI document from its installed executable.
SDK exports and signatures, CLI command metadata and representative output
matched the compatibility baseline. Package installation passed `pip check`.

GAR checksums and fresh public downloads matched all 23 staged artifacts.
Prepared installer pins and support snapshot `v1.4.8` for the published SDK
and adapter versions. GitHub synchronization of the source and installer commits
requires separate approval.

| Source repository | Release commit                             |
| ----------------- | ------------------------------------------ |
| `Membrane`        | `3de199479466a5a0218604a2164abffad164a3f2` |
| `mn-python-sdk`   | `5452c65141b1feb22070da1c0d362ddee6937c0b` |
| `mn-api`          | `f55bbb6694b0142cc3bc1bab99c60f70a6a26a9a` |
| `mn-cli`          | `f4b753852251f6e99987f6cadb8e778f75815696` |

| Main wheel                                                | SHA-256                                                            |
| --------------------------------------------------------- | ------------------------------------------------------------------ |
| `mirrorneuron_membrane_python_sdk-2.2.0-py3-none-any.whl` | `ceb1c662be8ec347bf8b8c3c43e205722874831fcb7640041796d5b19c67ce6d` |
| `mirrorneuron_python_sdk-1.4.1-py3-none-any.whl`          | `91bd42e833094f00eb61b705b81f4f616cd36a943ffb22e109abed061fb29441` |
| `mirrorneuron_api-1.3.64-py3-none-any.whl`                | `1fddcbd531478bc99e9f05719d2ef0ecfa429dbb29549378adae468a0ae2a10c` |
| `mirrorneuron_cli-1.3.65-py3-none-any.whl`                | `870b8dcc5d720bac3da6b5ca61d4f95f9cc853bf7df494a071fb1b38db7aa100` |

## GAR artifact layout -- 2026-12-08 (not yet published)

- New generic packages in `mirrorneuron-binaries`: `mn-web-ui-server` (replaces
  the GitHub release asset), `mn-motifs` (moved out of `mn-sdk`) and
  `mn-skills-wasm` (skill WIT components with `components.json`).
- The mn-sdk wheel moves from the `mn-sdk` generic package to the public
  `agent-skills` pip index; its native binaries stay in generic `mn-sdk`.
- The next `publish.sh python --apply` prunes the legacy Python package names
  (mn-python-sdk, mn-agents, Membrane Python, retired skills). Install support
  snapshots before v2.0.0 that name them will no longer install.
- install.sh falls back to the earlier locations until each new package exists.

## Release tooling: scripts layout and mn-sdk auto-versioning

- `scripts/` now holds only `release.sh` and `update.sh` (the update-only
  release, `--plan` then `--apply`; `release.sh changed` still works). Other
  scripts moved and were renamed: `publish/publish-component.sh`,
  `release/client-artifacts.sh`, `release/common.sh`,
  `release/generic-packages.sh`, `release/multiarch-images.sh`,
  `release/artifact-registry.sh`, `lib/*.py` (e.g.
  `lib/release-changed-components.py`, `lib/python-package-index.py`), and
  `dev/prepare-dev-toolchain.sh`, `dev/prepare-test-cluster.sh`,
  `dev/clear-runtime-redis.sh`, `dev/format-pending-changes.py`.
  `publish-membrane.sh` became `publish/membrane-podman.sh`; the one-line
  `publish_python_packages_to_google_artifact_registry.sh` wrapper was removed.
- mn-sdk now gets the next patch version automatically when it changes; its
  wheel and native binaries are published together at that version.
- install.sh downloads `mn-web-ui-server` only from GAR (no GitHub Releases
  fallback), and a GAR file that fails its checksum now stops the install
  instead of falling back to another source.

## v2.0.8 -- 2026-12-24

- GAR generic: mn-cli, mn-api and mn-client-support Wasm components and the
  mn-web-ui-server proxy at v2.0.8; mn-motifs and mn-skills-wasm at v2.0.8;
  mn-sdk native binaries at the mn-sdk version in install.sh.
- GAR npm: mirrorneuron-web-ui@2.0.8 in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml.
- GAR generic: signed, notarized mirrorneuron-pc-use for macOS arm64 and x86_64;
  immutable native-source versions in mirrorneuron-binaries/mn-computer-use.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v2.0.8, 2.0.8, and latest (pointing to this release at confirmation).
- GitHub tag: v2.0.8 across the release repositories.

## v2.0.11 -- 2026-12-27

- GAR generic: mn-cli, mn-api and mn-client-support Wasm components and the
  mn-web-ui-server proxy at v2.0.11; mn-motifs and mn-skills-wasm at v2.0.11;
  mn-sdk native binaries at the mn-sdk version in install.sh.
- GAR npm: mirrorneuron-web-ui@2.0.11 in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml.
- GAR generic: signed, notarized mirrorneuron-pc-use for macOS arm64 and x86_64;
  immutable native-source versions in mirrorneuron-binaries/mn-computer-use.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v2.0.11, 2.0.11, and latest (pointing to this release at confirmation).
- GitHub tag: v2.0.11 across the release repositories.

## v2.0.12 -- 2026-12-27

- GAR generic: mn-cli, mn-api and mn-client-support Wasm components and the
  mn-web-ui-server proxy at v2.0.12; mn-motifs and mn-skills-wasm at v2.0.12;
  mn-sdk native binaries at the mn-sdk version in install.sh.
- GAR npm: mirrorneuron-web-ui@2.0.12 in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml.
- GAR generic: signed, notarized mirrorneuron-pc-use for macOS arm64 and x86_64;
  immutable native-source versions in mirrorneuron-binaries/mn-computer-use.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v2.0.12, 2.0.12, and latest (pointing to this release at confirmation).
- GitHub tag: v2.0.12 across the release repositories.

## v2.0.13 -- 2026-12-27

- GAR generic: mn-cli, mn-api and mn-client-support Wasm components and the
  mn-web-ui-server proxy at v2.0.13; mn-motifs and mn-skills-wasm at v2.0.13;
  mn-sdk native binaries at the mn-sdk version in install.sh.
- GAR npm: mirrorneuron-web-ui@2.0.13 in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml.
- GAR generic: signed, notarized mirrorneuron-pc-use for macOS arm64 and x86_64;
  immutable native-source versions in mirrorneuron-binaries/mn-computer-use.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v2.0.13, 2.0.13, and latest (pointing to this release at confirmation).
- GitHub tag: v2.0.13 across the release repositories.

## v2.0.14 -- 2026-12-28

- GAR generic: mn-cli, mn-api and mn-client-support Wasm components and the
  mn-web-ui-server proxy at v2.0.14; mn-motifs and mn-skills-wasm at v2.0.14;
  mn-sdk native binaries at the mn-sdk version in install.sh.
- GAR npm: mirrorneuron-web-ui@2.0.14 in mirrorneuron-npm.
- GAR Python: all packages in package-index/python-packages.toml.
- GAR generic: signed, notarized mirrorneuron-pc-use for macOS arm64 and x86_64;
  immutable native-source versions in mirrorneuron-binaries/mn-computer-use.
- GAR Docker: mirror-neuron-core and membrane-context-engine each published
  v2.0.14, 2.0.14, and latest (pointing to this release at confirmation).
- GitHub tag: v2.0.14 across the release repositories.
