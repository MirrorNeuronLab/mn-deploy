# Production and source installations

`install.sh` installs released artifacts. `install_dev.sh` builds from sibling
checkouts by default, or clones sources with `--mode github`. Both support full,
client-only (`--no-runtime`) and runtime-only (`--runtime-only`) roles. Full and
client installations default to `~/.mn`; runtime-only defaults to `~/.mn-runtime`.

## What the production installer downloads

The defaults below describe the current script, before a new release advances
its independent pins. These source changes do not publish any artifact.

| Component                             | Default                      | Source and behavior                                                                                                                      |
| ------------------------------------- | ---------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| CLI, API and client support           | `v2.0.2`                     | Three portable Wasm components and SHA-256 files from GAR generic packages                                                               |
| Client engine                         | Wasmtime `51.0.0`            | Reuses a suitable installed engine; otherwise downloads the checksum-pinned host archive from GitHub                                     |
| Native Web UI proxy                   | `v2.0.2`                     | Host-specific executable and checksum from GAR; independent of the API pin                                                               |
| Web UI assets                         | `1.4.4`                      | Self-contained npm tarball from GAR; SHA-512 verified; Node/npm is not required on the customer host                                     |
| Core                                  | `v1.4.1`                     | Host-architecture container image from GAR, including container-side LiteLLM and native SDK proxy services                               |
| SDK host commands                     | `v0.1.1`                     | Host-specific `mn-sdk`, `mn-runtime` and `mn-native-sdk-grpc`, each checksum verified                                                    |
| Linux worker command                  | `v0.1.1`                     | Linux `mn-sdk` for the host CPU; on Linux the already downloaded host binary is reused                                                   |
| SDK Python environment                | `mn-sdk==0.1.1`              | Authoring wheel from GAR plus `source-providers,context` dependencies; third-party wheels from the configured extra index, normally PyPI |
| Motif/agent catalog                   | `v1.0.0`                     | GAR archive and checksum; its pinned template digests are checked by the SDK                                                             |
| Runtime support and package inventory | `v2.0.1`                     | Local immutable snapshot, or versioned files downloaded from mn-deploy on GitHub                                                         |
| Redis                                 | `redis:8`                    | Container image pulled when preparing runtime services                                                                                   |
| Syncthing                             | `syncthing/syncthing:latest` | Container image when automatic shared-storage replication is enabled                                                                     |
| Membrane context engine               | `v1.4.0`                     | Pulled by default; the current unprofiled Compose service can still start with `--no-context-engine`                                     |
| Wasm composition tool                 | WAC `v0.12.0`                | Checksum-pinned host executable from GitHub                                                                                              |
| Python toolchain                      | Python `3.12`                | Reuses a suitable interpreter; otherwise provisions private Python through uv. uv is downloaded only if needed                           |
| Container engine                      | Podman                       | Installs the CLI if missing. On macOS, initializes/downloads a machine image if needed; Linux uses its native engine/socket              |

On Windows, `install.ps1` downloads the same client components, the Windows build of
Wasmtime `51.0.0` with its own pinned checksum, and Podman through winget. It then runs
llama.cpp's installer from `llama.app`, which chooses its own version and publishes no
checksum. The table applies to the runtime inside Podman's WSL2 machine.

The SDK and third-party wheels are resolved and cached before the installed
runtime is stopped. Installation then uses that wheelhouse without another pip
index request and runs `pip check`. Existing owned host services stop before
their executable environment is replaced. Failure restores the previous venv,
generated configuration, client links and Core image alias, and attempts to
restart a previously ready runtime. Durable job data and job-owned worker
containers remain in place. Runtime startup failures retain their diagnostic log.

See [the detailed full-install report](production-full-install-report.md) for
startup dependencies, measured local payload sizes, existing lazy skill paths,
and further deferral opportunities. The current runtime also pulls a pinned
Compose provider container to execute its service lifecycle.

Optional blueprint skills, their Wasm components, model weights and computer-use
native setup are prepared when the relevant capability is requested. The installer
records the skills-Wasm release `v1.0.0`; it does not fetch every skill at install.
OpenShell gateway setup and images are also deferred until an OpenShell coworker
is installed. No model-weight download is included in the estimates below.

`--no-runtime` downloads only the three client components and, if necessary,
Wasmtime. It needs no Podman, Redis, Python, Web UI assets or SDK environment.
`--runtime-only` skips the CLI/API/client engine and Web UI, while retaining Core,
the native SDK, Python environment, worker command, catalog, WAC and selected
runtime infrastructure. `--no-start` prepares the runtime without starting it;
some infrastructure images are consequently pulled on the first start.

## How source installation differs

|                  | `install.sh`                                                | `install_dev.sh`                                                                                       |
| ---------------- | ----------------------------------------------------------- | ------------------------------------------------------------------------------------------------------ |
| Product code     | Download released artifacts with independent pins           | Build sibling working sources, or clone selected GitHub refs                                           |
| CLI/API          | Download the portable Wasm components                       | Compile Rust to Wasm; prepare the pinned WASI SDK if needed                                            |
| Native SDK/proxy | Download host executables and worker command                | Compile Rust executables from source                                                                   |
| Core             | Pull the released image                                     | Build its container from source, pulling build images and dependencies                                 |
| Python           | Install released SDK wheel and dependency wheels            | Build/install the SDK from source; local mode resolves selected local projects together                |
| Web UI           | Download built static assets                                | Build source with npm dependencies when selected                                                       |
| Skills           | Resolve released capabilities on demand                     | May register selected local skill checkouts and their dependencies                                     |
| Prerequisites    | No Rust/WASI SDK/Node compiler toolchain for product builds | Requires Rust and source-build prerequisites; may download Cargo crates, WASI SDK and npm dependencies |
| Purpose          | Reproduce published artifacts                               | Develop and test current source changes                                                                |

Both can provision Python/Podman, install runtime infrastructure and prepare a
released Membrane image. Source mode can explicitly build Membrane locally.
Local mode enables development/local skill sources; production mode selects
released providers. Full-mode `--version` on the production script is an installer
label, not a lookup of a historical aggregate component manifest; use a tagged
installer script for that release's baked-in component pins.

## Download size and elapsed time

These are **planning estimates, not measured release totals**. Assumptions: Apple
Silicon Mac with SSD, effective 100 Mbps connection, no model weights, and the
default component choices. Installed image/dependency caches reduce downloads.

| Scenario                                                                                 | Estimated network download | Estimated elapsed install time |
| ---------------------------------------------------------------------------------------- | -------------------------- | ------------------------------ |
| Production client-only, empty client cache                                               | 50–200 MB                  | 1–3 minutes                    |
| Production full, Podman machine and Python already available, empty product/image caches | 0.8–2.5 GB                 | 3–10 minutes                   |
| Production full, new Mac without Podman machine/private Python                           | 2–5 GB                     | 8–25 minutes                   |
| Production reinstall, unchanged product/dependency images mostly cached                  | 0.1–0.6 GB                 | 1–5 minutes                    |
| Source full, cold build caches, build prerequisites available                            | 3–10+ GB                   | 30–90+ minutes                 |
| Source full, warm caches and small source change                                         | 0–300 MB                   | 2–15 minutes                   |

At 100 Mbps, 1 GB takes about 80 seconds at ideal sustained throughput. Registry
latency, Python dependency resolution, extraction, VM initialization, compilation
and readiness checks add time. Halving throughput roughly doubles the transfer
portion. Source builds vary substantially with the selected skills and CPU/RAM.
Developer toolchain installation, Xcode and large ML dependencies can add GB and
are outside the source-build estimate when not already provisioned.

For scale, the three existing native SDK executables on the reviewed Mac totaled
107,056,576 bytes (about 102 MiB) on disk. That is a local observation, not a
measurement of the next release or its compressed/container download size.

As checked on December 13, 2026, anonymous requests for the pinned SDK runtime
file and Web UI npm version returned 404, and authenticated GAR metadata queries
required gcloud reauthentication. Therefore exact published totals and a complete
cold production installation could not be verified. Publish and verify the full
artifact set before distributing an updated installer. Measure the next release
from its generic-file sizes, npm tarball size, per-architecture unique container
layers and resolved Python wheels; count shared container layers only once.
