# Production full install: existing Podman and Python

Reviewed December 13, 2026. This report describes the current working installer;
it does not introduce another installer behavior change.

Assumptions: Apple Silicon macOS, a working Podman CLI/machine/socket, Python 3.12
with pip, no installed MirrorNeuron products, empty product/image/Python caches,
default full installation with startup, and effective 100 Mbps throughput.
Wasmtime is not assumed to be installed. Published artifacts must be available:
the earlier anonymous SDK and Web UI requests returned 404, so exact released
totals and a complete published installation remain unverified.

**Skills are already excluded from global installation.** The installer records
their index/release locations but does not install all indexed skill wheels or
download all skill Wasm components. Moving skills to first use saves **zero
additional bytes** from this installer. The larger upfront costs are runtime
images, SDK dependencies and several eager execution tools.

## What is installed now and what can wait

| Component                            | Current full install                                             | Required before any blueprint?                                              | Appropriate boundary                                                                                   |
| ------------------------------------ | ---------------------------------------------------------------- | --------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------ |
| Podman machine/CLI and Python        | Check and reuse the supplied installation                        | Yes for this deployment architecture                                        | Already supplied; no VM image or interpreter download in this scenario                                 |
| CLI, API and client support          | Download three Wasm components and checksums                     | Yes for the selected full client/API experience                             | Install                                                                                                |
| Host Wasmtime                        | Reuse a suitable engine or download its pinned archive           | Yes: the installed CLI/API execute on it                                    | Install                                                                                                |
| Native Web UI server and site assets | Download executable and built npm tarball                        | Yes for the full UI; optional for headless operation                        | Install for full; `--no-web-ui` excludes them                                                          |
| Native SDK host commands             | Download `mn-sdk`, `mn-runtime`, `mn-native-sdk-grpc`            | Current runtime uses these commands/services                                | Install                                                                                                |
| Linux worker `mn-sdk`                | Download an additional Linux executable on macOS                 | No; used by container/sandbox workers                                       | Candidate: prepare before the first applicable worker; current code expects the file already installed |
| SDK Python wheel/base dependencies   | Cache wheels, create a private venv, install and run `pip check` | Current installer imports SDK code; runtime/status adapters also use Python | Keep required adapters; split optional dependencies before attempting a smaller environment            |
| SDK `source-providers` extra         | Install `wheel` and `setuptools-scm`                             | Not an obvious requirement for prebuilt-only startup                        | Candidate: developer/custom source provisioning, after import/contract checks                          |
| SDK `context` extra                  | Install Python `wasmtime==51.0.0` by default                     | Capability-dependent; distinct from the host CLI engine                     | Candidate: context provisioning after dependency/import separation                                     |
| Motif/agent catalog                  | Download whole archive and verify template digests               | Used by current installer validation and authoring                          | Keep: compressed current source archive is under 1 MiB; it is not the skill dependency bundle          |
| WAC                                  | Download the pinned composition executable                       | No; linking is used when a prepared Wasm agent needs plugins                | Candidate: first plugin composition; current code has no first-use downloader                          |
| Support snapshot/package inventory   | Download versioned metadata unless already beside the script     | Release configuration                                                       | Keep; listing packages does not install them                                                           |
| Core image                           | Pull released image                                              | Yes for a usable local runtime                                              | Install                                                                                                |
| Redis image                          | Compose pulls and starts Redis                                   | Yes for current default Core persistence                                    | Install                                                                                                |
| Compose provider image               | Pull/run pinned `docker/compose-bin` helper                      | Yes for the current Compose lifecycle                                       | Install/first startup; temporary container                                                             |
| Membrane context engine              | Explicitly pull by default, then start through Compose           | Context capability is blueprint-dependent                                   | Good deferral candidate; current lifecycle/dependency contracts need changes first                     |
| Syncthing                            | `auto` enables its profile and starts it                         | Not intrinsically required for one node without shared-file replication     | Candidate: explicit sharing/federation; `--no-syncthing` already excludes its profile                  |
| LiteLLM gateway                      | Start from the same image as Core                                | Model-routing capability is blueprint-dependent                             | Candidate for lazy startup; download savings also require separating image contents                    |

Default startup launches **six persistent containers**: Core, Redis, Syncthing,
Membrane, the native SDK TCP proxy and LiteLLM. Core, the TCP proxy and LiteLLM
share **one Core image**; its layers are downloaded once, not three times.
There are four persistent image identities and a fifth, temporary Compose
provider image. The host also starts the native SDK service, API and Web UI
server; CLI/runtime management commands do not all remain as daemons.

The installer does not separately install host Rust/WASI compiler toolchains,
Cargo build dependencies, frontend `node_modules`, all skills, local model
weights or a desktop-control helper. Some build utilities are nevertheless baked
into the Core image.

## What is already on demand

| Capability                                                | Current trigger                                                                                                                |
| --------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------ |
| WIT/Wasm skill components                                 | Resolving/preparing a blueprint declaring the pinned component; bytes are verified and cached under `MN_HOME/cache/wit-skills` |
| Python skill requirements for workers                     | Preparation of the declared worker environment on its selected runtime node                                                    |
| Explicit skill setup, including computer-use native setup | Adding a blueprint/coworker dependency declaring `setup: on_install`                                                           |
| Model binaries/weights and serving preparation            | Explicit model preparation or the applicable blueprint preparation path                                                        |
| OpenShell CLI/gateway/sandbox images                      | First applicable OpenShell coworker or runner preparation                                                                      |
| Custom Docker worker images/application dependencies      | Preparation of that blueprint worker                                                                                           |

On demand can mean blueprint addition/admission/preparation **before** the first
execution, which permits early errors. It does not mean preparing every
capability in the global runtime installer.

One provisioning gap needs explicit attention: the host-dispatched WIT Python
provider path uses `metadata.distribution("mirrorneuron-<skill>-skill")` and
expects the wheel to be installed already. That invocation does not download it.
Working WIT caches, worker requirements and explicit setup hooks therefore do not
prove that every host-backed provider can bootstrap itself. Those providers need
declared preparation, not a global installation of every skill.

## Measured small payloads and remaining unknowns

These are **local observations**, not measurements of the published release.
Generic executables are uploaded as raw files, but local builds may differ from
the pinned published artifacts. MiB means 1,048,576 bytes.

| Local payload                       |       Bytes |    MiB | Qualification                                                               |
| ----------------------------------- | ----------: | -----: | --------------------------------------------------------------------------- |
| CLI Wasm                            |   6,861,197 |   6.54 | Installed local client                                                      |
| API Wasm                            |  11,456,609 |  10.93 | Installed local client                                                      |
| Client support Wasm                 |   4,702,129 |   4.48 | Installed local client                                                      |
| Native Web UI server                |   7,961,808 |   7.59 | Installed local executable                                                  |
| Three SDK host executables combined | 107,056,576 | 102.10 | Installed local executables                                                 |
| Linux worker CLI                    |  26,174,376 |  24.96 | Installed worker executable on this Mac                                     |
| WAC                                 |  16,355,936 |  15.60 | Digest matches the installer's pinned macOS arm64 file                      |
| SDK wheel                           |   1,761,129 |   1.68 | Cached `mn_sdk-0.1.1-py3-none-any.whl`; dependency wheels excluded          |
| Motif catalog archive               |     662,906 |   0.63 | Compressed `git archive HEAD`; current source, not a verified published pin |
| Web UI `dist`                       |   1,410,727 |   1.35 | Uncompressed built assets; npm transfer is compressed                       |
| Host Wasmtime executable            |  58,025,200 |  55.34 | Unpacked binary; installer downloads a compressed archive                   |

The three client Wasm components total about **21.95 MiB**. Raw
client/proxy/SDK/worker/WAC payloads together total **172.20 MiB**, before the
Wasmtime archive, SDK/dependency wheels, catalog, UI tarball and images. Do not
count unpacked Wasmtime/UI bytes as compressed transfer measurements.

### Full-install product size excluding Podman and the host Python environment

For this exclusion, native SDK executables and the worker executable remain
product runtime files even though their installation paths are under `venv`.
The Python interpreter, SDK Python wheel, Python site-packages, wheel caches and
Podman files are excluded. This describes full-install product contents rather
than the separate `--runtime-only` installation role.

The local reference files total **241,833,838 bytes = 230.63 MiB** (about **0.242 GB**):
client Wasm 21.95 MiB, native SDK 102.10 MiB, Linux worker 24.96 MiB, native Web UI
server 7.59 MiB, unpacked host Wasmtime 55.34 MiB, WAC 15.60 MiB, installed catalog
1.74 MiB and built UI assets 1.35 MiB. Container images are additional.

This is a local installed-file reference, not compressed download size or a
verified published release. The transfer consists of roughly **181 MB of raw
generic/WAC payloads**, plus the compressed Wasmtime archive, small catalog/UI
archives, and the unique layers of Core, Redis, Membrane, Syncthing and the
Compose provider. Image bytes remain unverified. Python/LiteLLM already baked
inside Core remain part of that image transfer; excluding the host Python
environment cannot remove those layers.

The earlier **0.8–2.5 GB** can remain a conservative product-download planning
budget, but it is not a measured total and does not justify a more precise range
after subtracting an unmeasured Python dependency closure. Podman/VM and host
Python environment downloads are outside this requested subtotal.

The local Web UI checkout occupied about 233 MB because it included development
files. Production packaging stages `dist`, package metadata, README and license;
it does not ship that checkout or `node_modules`. Checkout size would greatly
overcount the production UI download.

SDK Python dependencies are distinct from skills. The base wheel requires
jsonschema, referencing, packaging, cryptography, DuckDB, grpcio, protobuf, MCP,
Pydantic, AnyIO, PyYAML and Rich, plus their transitive dependencies. Default
extras add wheel, setuptools-scm and Python Wasmtime. Existing Python avoids
an interpreter download, **not** these dependencies. Their exact wheel total
requires a resolved release/platform inventory.

The largest unknown is the **compressed, per-architecture container layer total**.
The earlier **0.8–2.5 GB** remains a broad capacity-planning estimate, already
excluding optional skill payloads and model weights. It is not a measured bill
of materials. Exact per-image costs/savings require published manifests and
layer sizes, with shared layers counted only once.

**3–10 minutes** likewise remains a planning estimate, not a benchmark. At
100 Mbps, 0.8–2.5 GB alone takes about **64–200 seconds** ideally. Dependency
resolution, extraction, venv installation, cold Wasm execution and service
readiness add time. This scenario has no VM initialization or Python interpreter
provisioning delay.

## Priorities for a smaller base install

1. **Keep skills deferred.** There is no global skill payload to remove. Close the
   host-provider provisioning gap for providers needing a separate Python wheel.
2. **Reduce the Core image.** Its Dockerfile uses Elixir as the final build/runtime
   stage and retains Git, Make, g++, development headers, protoc and the compiled
   Mix project. It also contains Python, `litellm[proxy]`, FastAPI and dependencies.
   A separate production runtime stage and separately provisioned model gateway
   are the largest apparent opportunities. Audit legitimate Native runner needs
   before removing tools. Delaying LiteLLM startup alone does not remove bytes
   already baked into Core.
3. **Make Membrane truly optional at base startup.** Both the current Compose
   template and pinned `v2.0.1` snapshot have an unprofiled Membrane service, and
   LiteLLM has an unconditional dependency on it. `INSTALL_CONTEXT_ENGINE=N`
   skips an explicit installer pull but does not remove that service from
   `compose up -d`. Blueprint context preparation also uses `--pull never`.
   Deferral needs coordinated profile/dependency changes and a verified image
   preparation step before the first context-enabled blueprint. Historical
   snapshots must remain immutable.
4. **Defer Syncthing without a sharing requirement.** Its profile can already be
   disabled with `--no-syncthing`. A future default could prepare it when a peer
   or file-sharing policy actually requires it.
5. **Prepare execution tools on first use.** WAC and the extra Linux worker CLI
   total about **40.56 MiB** in the local reference. Provision each before its
   applicable composition/worker preparation. Simply deleting current installer
   downloads would break first use because the runtime expects those files.
6. **Split SDK Python capabilities deliberately.** Keep required status/runtime
   adapters available; examine moving source-providers, Python Wasmtime and
   feature dependencies into explicit extras with admission-time provisioning.
   `pip --no-deps` would break the current package contract, not fix it.
7. **Keep the small catalog/metadata.** Under 1 MiB compressed in the current
   source, it offers little download saving relative to added first-use complexity.

A reasonable target is the full local UI with ready Core/Redis/native SDK and a
minimal Python adapter environment. Model serving, context memory, replication,
worker tooling and optional providers would be prepared only when the selected
blueprint or operator action needs them. This is a proposed target, not current
startup behavior.

## Owning source evidence

- [Installer downloads and SDK wheel preparation](../install.sh)
- [Compose services and profiles](../docker-compose.yml)
- [Pinned support snapshot](../install_support/v2.0.1/docker-compose.yml)
- [Core image contents](../../MirrorNeuron/Dockerfile)
- [SDK dependency metadata](../../mn-sdk/python/pyproject.toml)
- [Compose provider image](../../mn-sdk/rust/crates/runtime/src/host.rs)
- [WIT first-use cache](../../mn-sdk/rust/crates/blueprints/src/wit.rs)
- [Blueprint setup hooks](../../mn-sdk/rust/crates/runtime/src/service/catalog.rs)
- [Host Python provider invocation](../../mn-sdk/python/mn_sdk/integrations/wit_skills.py)
- [Context image must already be prepared](../../mn-sdk/rust/crates/runtime/src/context_engine.rs)

No live install, container startup, image pull or publication was performed for
this report. Measurements used local files, a read-only Git archive stream and
parsed Compose/source files. Installer behavior was not changed.
