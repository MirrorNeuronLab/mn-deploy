# MirrorNeuron Deploy

## Installer interface

Blueprint catalogs are selected separately with `--catalog github|local|host`.
Production defaults to `github` from `MirrorNeuronLab/mn-blueprints`;
development defaults to `local`. Production-only `host` uses a separate service
and private GAR packages, initially publishing only `vc_assistant`.
See the [hosted catalog release and deployment guide](services/blueprint-catalog/README.md).
For temporary shared access, `./install.sh --catalog host` provisions its fixed
download token automatically; fresh machines need no Google Cloud account.

The installer opens with a Mirrorneuron ASCII banner and the selected installer
version in a terminal. It shows the selected mode, home, components, host
architecture, memory and detected GPU. A full install prepares the Wasm
client commands before setting up Podman and the execution runtime. The
installer reports when each part is ready and when runtime startup has passed
its readiness check. With `--no-start`, it reports that runtime verification
was skipped. One completion message gives a primary `Next:`
command that also loads the current shell's environment. A connected client
reinstall suggests `mn node list`; a new client suggests connection setup.
After runtime startup, the installer prints `mn node add <LAN-IP> --token <TOKEN>`
with the runtime's own token after verifying its advertised LAN port against
Podman. A local-only runtime reports that it is available locally.

```bash
./install.sh --help                     # Common choices and examples
./install.sh --help-all                 # Full binary-install reference
./install.sh --interactive              # Choose components; Enter keeps defaults
./install.sh --verbose                  # Substeps, versions, paths and tool output
```

Component choices use defaults unless you pass `--interactive`.
Component prompts accept `y`/`n`, retry invalid input,
and report an error on missing input. `--reset` still requires the exact `YES`
confirmation even with `--yes`. Terminal progress shows activity and elapsed
time; redirected output, `TERM=dumb`, and `NO_COLOR` use stable plain lines.
`--verbose` shows Podman and local editable Python build output. Failed
commands identify their diagnostic logs in the default output. Use
`--detect-only` for machine-readable JSON status.

## Installation roles

| Install                       | Components                                             | Home            |
| ----------------------------- | ------------------------------------------------------ | --------------- |
| `./install.sh`                | CLI/API and runtime, attached automatically            | `~/.mn`         |
| `./install.sh --no-runtime`   | WASI CLI, API and client support                       | `~/.mn`         |
| `./install.sh --runtime-only` | Core, native runtime, Redis and execution dependencies | `~/.mn-runtime` |

A production `./install.sh --no-runtime` downloads three versioned Wasm components from the public GAR generic repository `mirrorneuron-binaries`. The installer verifies their SHA-256 checksums and starts each with Wasmtime before switching the active generation under `~/.mn`. It uses an available Wasmtime installation or downloads the pinned engine for the host. Set `MN_HOME` for a separate client installation.

See [installation downloads, source-mode differences, and size/time estimates](docs/installation-downloads.md)
for the full production component inventory and cold/warm installation assumptions.

```bash
./install.sh --no-runtime
mn node add runtime.example --grpc-port 55051 --token "$RUNTIME_NODE_TOKEN"
mn blueprint run <blueprint-id>
# Optional foreground REST surface:
mn-api
```

Use `mn node add local --runtime-home ~/.mn-runtime` for separately installed
local parts. Runtime-only hosts use `~/.mn-runtime/bin/mn-runtime` or `~/.mn-runtime/server.sh`
for lifecycle management. Runtime nodes share a cluster; surfaces never become
compute nodes. See the [complete role, connection, lifecycle and release contract](docs/installation-roles.md).

### Developer installs

From the `mn-deploy` checkout, prepare a new development host and install from source:

```bash
./scripts/prepare_dev.sh
./install_dev.sh
```

The preparation script checks the native C/C++ build tools and `protoc`, installs missing tools
using the host package manager, prepares Rust with rustup (including rustfmt and
Clippy for the pre-push hooks, and `cargo-llvm-cov` for `mn_test --rust-coverage`), uv and Python 3.12,
Node.js and npm, the WASI SDK, and Podman. On macOS it also installs OpenJDK when
Java 11 or later is missing, for the TLA+ model checks in `mn-system-tests`. It supports macOS and Linux
(APT, DNF and Pacman), including ARM64 Spark hosts. Package installation may
require sudo. On macOS, install the Xcode Command Line Tools and Homebrew first.
The script reuses working tools and installs a checksum-verified Node.js 24
distribution with npm when either command is missing or the host Node.js version
is incompatible with the Web UI. It exposes the installed commands in
`${XDG_BIN_HOME:-$HOME/.local/bin}` and prints a PATH command when needed for the
current shell. The source installer finds the prepared tools automatically.

Run `./install_dev.sh --no-runtime` for the Wasm clients. The default uses the sibling
checkouts. Set `MN_CLIENT_SOURCE_ROOT` to select a different client workspace.
A missing `mn-client-support` sibling is cloned from `main`. Use
`./install_dev.sh --mode github` for GitHub sources and `--help-all` for options.

Use `./install_dev.sh --reset` to reinstall with fresh Redis and runtime data
while reusing downloaded models. `./install_dev.sh --clear-models` removes
managed model downloads and their Podman cache volumes without reinstalling.
Use `./install_dev.sh --reset --clear-models` to clear both. Each command
requires typing `YES`.

The full preparation invokes `./scripts/dev/prepare-dev-toolchain.sh` to prepare
the Rust `wasm32-wasip2` target, the Rust 1.100.0 toolchain that builds
Membrane's components, the WASI C toolchain used to build `mn-api`, and
Podman. This helper installs Podman if needed and verifies its API before reporting success.
On Linux (including ARM64 Spark) and macOS, it downloads the host's pinned
WASI SDK, verifies its SHA-256 checksum, and caches it under
`${XDG_DATA_HOME:-$HOME/.local/share}/mirrorneuron/dev`. Subsequent builds
reuse it. An existing `WASI_SDK_PATH` or target compiler takes precedence.
`./scripts/dev/prepare-dev-toolchain.sh --wasi-path` checks and prints the installed SDK
path for callers that already have the `wasm32-wasip2` target.

For a standalone artifact build, use the SDK directory printed by the script.
The build also needs Wasmtime: it uses `MN_WASMTIME_BIN`, `wasmtime` on `PATH`,
or the installed client at `${MN_HOME:-$HOME/.mn}/client-current/bin/wasmtime`.

```bash
WASI_SDK_PATH=$(./scripts/dev/prepare-dev-toolchain.sh --wasi-only) && export WASI_SDK_PATH
./scripts/release/client-artifacts.sh clients /path/to/dist --wasm-only
```

This writes `mn.wasm`, `mn-api.wasm`, `mn-client-support.wasm`, and their
checksums. Run `./scripts/publish/publish-component.sh clients --version vX.Y.Z` to preview the GAR
packages. Add `--apply` to publish and verify them.

An offline release install accepts `MN_CLIENT_DIST_DIR=/path/to/dist` and
`MN_WASMTIME_BIN=/path/to/wasmtime`.

## Current contracts

Current installation uses explicit component pins and current release-index fingerprints (`v2:`). Historical unified-tag inference, fingerprint recovery, shell-profile migration, retired inline-watchdog matching, and host-BEAM PID cleanup are removed. Historical support snapshots are immutable release artifacts and are not modified by this source change.

Backward compatibility and automatic migration of obsolete state are unsupported.

Every blueprint step runs in a sandbox. Anthropic's sandbox-runtime, which the
Core image includes, confines Native and Wasm steps. NVIDIA OpenShell confines
Docker steps. A normal install does not pull the OpenShell gateway, generate its
keys, or build Docker coworker images. The first Docker coworker prepares them on its
execution node: Podman builds the blueprint's Dockerfile with its declared build
context, and OpenShell creates a sandbox from that image. Later coworkers reuse the
client, gateway and image. Core and its services stay on plain Podman.

A skill or blueprint can also have a microservice, such as the web browser. The SDK
builds and starts it on first use, on plain Podman. `mn runtime stop` stops
the gateway and microservices with the runtime. `mn runtime start` starts them again.

Desktop node identity fixes are unreleased. They require the matching CLI and
Core changes: persistent `MN_HOME/node-identity.json`, startup validation, and
`mn runtime reconnect`. Reinstall preserves existing configured names; missing
or mismatched runtime identity fails readiness. Historical release snapshots and
published installer defaults remain unchanged until the coordinated release.

The current Python release inventory includes the macOS logs and temporal graph
skills required by Mac security investigator. These new inventory entries use
the skills checkout's next final version, `1.3.61`; publishing and a new support
snapshot remain part of the coordinated release. Existing snapshots are immutable.

`mn-deploy` contains the release and developer installers and local service scripts for MirrorNeuron.
`install.sh` installs released Wasm clients and a Podman runtime. A clean macOS
installation uses stock OS utilities, the managed Wasmtime executable for the
client, and the Podman engine for execution. Production installation does not
probe the system Python or Git executables, install uv, or require Homebrew.

The current Compose template defaults LLM completion and embedding concurrency
to five calls per model group (`MN_LITELLM_MAX_CONCURRENT_REQUESTS=5` and
`MN_LITELLM_MAX_CONCURRENT_EMBEDDINGS=5`). Matching SDK model-owner routes
also allow five parallel calls. Queue size and timeout settings are unchanged;
historical installer support snapshots retain their released defaults.

Python 3.12 runs inside the released Core and SDK containers. The installer
prepares a Linux SDK environment from the pinned SDK wheel, motifs and native
Linux artifacts using the already downloaded Core image. The active environment
under `MN_HOME/venv` points to a versioned runtime generation. The host
`mn-runtime` launcher manages Podman and the client surfaces. Catalog Git
operations run through the SDK service. A disconnected client can read a local
or cached catalog and the public HTTPS hosted catalog.

The developer installer selects a native Python 3.12 interpreter or provisions
the existing uv-managed private runtime. Its `--python` / `MN_PYTHON` options
must match `MN_MANAGED_PYTHON_VERSION` (default `3.12`). Package metadata
requires Python 3.12 or newer.

Production reinstall stages a replacement Linux environment inside Podman
and switches the active generation after preflight. A failed activation restores
the previous generation. Source reinstall resolves the base interpreter before
replacing the virtual environment and restores its previous environment if
package installation or import validation fails. Ordinary reinstall preserves
Job data.

The production SDK service observes the container's available hardware. On macOS,
Metal and desktop automation require a native host integration. The source
installer remains available for workloads that depend on those native providers.
Publish matching SDK and client-support artifacts before deploying the updated
release installer. The release pipeline creates a new immutable support snapshot.

## Runtime uninstall cleanup (unreleased)

Run `./uninstall.sh` to remove the installation with confirmation. Default output
shows progress steps and results. Tool diagnostics are captured in a private
temporary log, removed on success and retained with its path on failure.
Use `./uninstall.sh --verbose` to show command output while troubleshooting.

Uninstall removes this installation's Docker worker sandboxes, OpenShell gateway and
microservices, and the SDK worker Compose project (`mirror-neuron-workers`,
or `MN_DOCKER_WORKER_COMPOSE_PROJECT` from the installed Compose environment)
as well as the main runtime project. Containers from both projects are removed
before volumes and networks, so workers cannot hold the runtime network open.
External networks and unrelated projects are retained. Failed Docker inventory
or removal stops uninstall before runtime files are deleted and identifies the
resource to check before retrying.

On macOS, the uninstaller also stops the selected local Podman machine after
runtime removal when both container stores are empty. Any remaining rootless
or rootful container keeps the machine running.

## Public image downloads (unreleased)

Podman pulls the public Core and Membrane images, NVIDIA OpenShell gateway
and Compose provider with anonymous registry credentials. Custom gateway and
Core images use the caller's registry credentials. Source builds in
`install_dev.sh` run anonymously by default, so no credential helper (such as
`gcloud`) is consulted and no `gcloud auth login` is needed. Set
`MN_BUILD_REGISTRY_AUTH=Y` to use your credentials for private base images; if
a credential helper then fails before Podman submits the build, the installer
retries it anonymously.

When a Core or Membrane source build runs on a locally managed macOS Podman
machine with less than 6 GiB of RAM, the installer uses free guest disk space
to bring RAM plus swap to 6 GiB for the build. The guest releases temporary
swap when the build exits, including on failure.

## Installer compatibility fix (unreleased)

Installers on macOS Bash 3.2 now handle empty arrays under strict mode, including
reset with no remaining options, empty Python component selections, and optional
wheel-search arguments. The optional Ubuntu privilege prefix is also safe when
running as root. All three install modes retain argument boundaries and defaults.

## Runtime port selection (unreleased)

The runtime selects the published ranges for Blueprint Web UIs and local
automatic port allocation. It retries with an available range when Docker
rejects an automatically selected port. The installer retains both ranges
across reinstalls and reports the TCP port if a Docker bind conflict stops
startup. Binary installs need the matching `mirrorneuron-runtime` release for
automatic retry.

Set `MN_BLUEPRINT_WEB_UI_PORT_START` and `MN_BLUEPRINT_WEB_UI_PORT_END`, or
`MN_AUTO_PORT_START` and `MN_AUTO_PORT_END`, to pin either range.

## Reinstall and macOS paths (unreleased)

Release this installer together with the CLI change that resolves sidecars from
`MN_HOME/venv`; older CLI wheels still look under `~/.local/share/mn_venv`.

Normal reinstall preserves runtime data in place, including read-only directories,
symlinks, native-resource records, and OpenShell state. It never copies job data
into the macOS temporary directory or removes the runtime home. A failed install
can be retried with the same command; `--reset` remains explicitly destructive.
Both release and source reinstalls reconcile confirmed native-resource orphans
before stopping the current runtime. Inconclusive cleanup preserves resources
and its evidence instead of blocking a retry.

Installer-managed tools and files now default to `~/.mn`: `bin`, `venv`, `python`,
`uv`, `tmp`, `cache`, and `.config/openshell-mirror-neuron`. `MN_HOME` relocates
this tree. Existing tools under `~/.local` are left untouched; installation
creates the new environment instead of moving a virtual environment with stale
absolute paths. Explicit tool-directory overrides remain supported.

All install modes automatically add `MN_HOME` and `MN_HOME/bin` to shell startup,
so a new terminal can run `mn` directly. Bash setup covers `.bashrc` and the first
existing login file (`.bash_profile`, `.bash_login`, or `.profile`); a new home
gets `.bash_profile`. Zsh setup covers `.zshrc` and `.zprofile` under `ZDOTDIR`
when exported, otherwise under `HOME`. Fish uses
`${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/mirrorneuron.fish`. POSIX login
shells (sh, dash, ash, ksh) use `.profile`. The installer uses `SHELL`, or the
account's login shell when `SHELL` is absent, rather than the Bash process
running `curl | bash`.

Setup replaces one marked block on reinstall, preserves other profile content,
symlinks, and permissions, and avoids duplicate PATH entries. A custom `MN_HOME`
is retained. Unsupported shells or unwritable profiles produce an actionable
warning. For an already-open terminal, run the printed one-time reload command:
`source ~/.mn/env` for Bash/Zsh, `. ~/.mn/env` for POSIX shells, or
`source ~/.mn/env.fish` for Fish. Subsequent terminals load the setup automatically.

Use `--no-openshell` to disable Docker workers on this node.
`--openshell` permits first-use setup, which is the default. The SDK pins the gateway
and its client to OpenShell 0.1.12. The gateway publishes on host loopback
by default. Core reaches it by its Compose service name.

## Podman runtime

Core and Redis run in Podman. The macOS installer initializes new Podman machines with 8192 MiB of memory. Runtime installation automatically installs the Podman CLI if it is missing.
With `--reset`, Podman setup runs after you type `YES` so the installer can
verify and clean the previous runtime before installing the client and runtime.
If the package manager needs administrator access, sudo can prompt for your
password in the terminal. Unattended runs and explicit `--yes` use non-interactive
sudo. On Linux the installer starts the native API socket for the invoking user.
On macOS Homebrew installs the Podman formula without a confirmation prompt,
and workloads run in a Podman machine. The installer accepts the machine's API
socket as either an absolute path or a `unix://` URI and checks the path before
reset deletes any data. The Compose provider runs in a pinned container.

On macOS, developer setup, runtime installation, and uninstallation start the
selected local Podman machine if it is stopped. If the machine reports running
and still refuses connections after the readiness check, the scripts restart
it once. This interrupts its containers. Runtime installation and cleanup
require `podman info` to succeed.

Reset prints its prerequisite and Podman checks immediately after confirmation.
Podman connection queries time out after five seconds; starting a machine times
out after 120 seconds. If startup fails, reset stops before host cleanup and
shows the Podman error. Inspect the machine's console log for guest boot errors.
For example, `XFS ... Corruption detected` or `mount: /sysroot: ... Structure
needs cleaning` means the VM filesystem needs repair. Reinstalling MirrorNeuron
cannot repair it. Preserve the VM disk if its images or volumes matter; removing
the machine also removes data belonging to other Podman workloads.

### Steps that run on this computer

A few blueprints have steps that must run on the computer itself instead of in a
container. On Linux their sandbox needs three packages. The installers report a missing
one and finish, since other jobs don't need them. On Ubuntu or Debian:

```bash
sudo apt install bubblewrap socat ripgrep
```

Ubuntu 24.04 and later also stop `bwrap` from creating user namespaces. Ubuntu supplies
an AppArmor profile that allows this for `bwrap` alone:

```bash
sudo apt install apparmor-profiles
sudo cp /usr/share/apparmor/extra-profiles/bwrap-userns-restrict /etc/apparmor.d/
sudo apparmor_parser -r /etc/apparmor.d/bwrap-userns-restrict
```

This command prints `ready` when the sandbox can start:

```bash
bwrap --unshare-user --ro-bind / / echo ready
```

### GPU jobs

GPU jobs on Linux need the NVIDIA driver and the
[NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html).
Neither installer installs them. When a computer has an NVIDIA GPU, `install.sh` and
`install_dev.sh` check that Podman can use it.

Podman 4, which Ubuntu 24.04 installs, can't read the device file that current toolkits
write. The installers then add one setting to NVIDIA's refresh service and restart it,
which needs administrator access. They change nothing if Podman can already use the GPU.
If the GPU still isn't available, they print a warning and finish the installation, since
other jobs don't need it. To apply the setting yourself:

```bash
echo NVIDIA_CTK_CDI_GENERATE_FEATURE_FLAGS=no-additional-gids-for-device-nodes |
  sudo tee -a /etc/nvidia-container-toolkit/nvidia-cdi-refresh.env
sudo systemctl restart nvidia-cdi-refresh.service
```

This command lists the GPU's devices when Podman can use it:

```bash
podman run --rm --device nvidia.com/gpu=all docker.io/library/redis:8 ls /dev
```

The uninstaller leaves the setting in place because other containers may use it.

Start an existing engine or machine with:

```bash
./install.sh --start-podman
```

Use `podman info` to check the selected container engine. Source runtimes run
GGUF models directly on the host with native llama.cpp, using Metal on macOS
and CUDA or Vulkan on Linux. Podman keeps its own workload container and volume storage.
When moving a node from Docker, stop its legacy MirrorNeuron Compose project
before starting the Podman runtime so it can bind the configured ports.
The runtime selects available Syncthing ports when the installer receives no
explicit `MN_SYNCTHING_GUI_PORT` or `MN_SYNCTHING_SYNC_PORT` values.

## Quick Start

Inspect installer options:

```bash
./install.sh --help
```

Detect an existing runtime without installing or changing anything:

```bash
./install.sh --detect-only
```

The command exits successfully after printing one JSON object. `status` can be
`not_installed`, `stopped`, `running`, `podman_not_running`, `identity_invalid`
or `client`. `podman_not_running` means an install was found but Podman was
unavailable, so runtime `running` is `null`. `podman_installed` and
`podman_running` report the engine state. `runtime_ready` is true only when
the installed `mn-runtime status` health check succeeds. An installation can report
`installed: true` and `runtime_ready: false` when repair or reinstallation may
be needed. `version` is the installed Core release when it can be determined,
otherwise `null`.

Install the local runtime:

```bash
./install.sh
```

Both installers start the runtime with LAN access when the host has an active
LAN interface. With `--no-start`, the runtime configures its listener on the
first `mn runtime start`. To join two hosts, run the connection command printed
on the peer from the other host. It contains the peer's `$MN_HOME/runtime.token`
and includes `--grpc-port` when the published port differs from `55051`.

The Rust SDK selects the LAN interface on each start, skips tunnel and container
interfaces, and keeps a separate loopback endpoint for local clients.
Podman Machine on macOS uses a distinct port for the LAN listener. The runtime
saves that port for subsequent starts. To pin the address on a multihomed host,
set `MN_GRPC_LAN_BIND_HOST` to the interface IP when starting the runtime.
Use `MN_GRPC_ADVERTISE_PORT` for a specific LAN port, or
`MN_GRPC_LAN_BIND_HOST=off` for local-only operation with the default loopback
bind. Check the active publication with `podman port mirror-neuron-core 50051/tcp`.

Install a specific release:

```bash
./install.sh --version v1.2.8
```

Install from the published URL:

```bash
curl -fsSL https://mirrorneuron.io/install.sh | bash
```

Ask before each install choice:

```bash
./install.sh --interactive
```

Reset all existing runtime data and perform a fresh install:

```bash
./install.sh --reset
```

Reset is destructive and always asks you to type the exact uppercase text
`YES`, even when `--yes` is also passed. It deletes and recreates `MN_HOME`
(default `~/.mn`), removes the managed Python virtual environment at
`~/.mn/venv`, clears Redis, and removes the MirrorNeuron Docker
Compose containers and persistent volumes before the selected install mode
runs. Before deletion, reset stops owned detached host observers, watchdogs,
model runners and native helpers. Cleanup uses installation ownership and process
birth evidence, and aborts if verification fails. It also removes co-worker
containers and owned model cache volumes, rotates generated Core credentials,
and removes managed downloads. Ordinary restart preserves credentials and data.
Concurrent runtime startup is blocked during reset.

For a fresh runtime and desktop, close OtterDesk, complete `install.sh --reset`,
then launch OtterDesk with `--reset`. Desktop state is cleared only by that second
command. Source repositories, unrelated processes and external documents/outputs
are preserved.

Install from GitHub repositories:

```bash
./install_dev.sh --mode github
```

Check or control installed services:

```bash
mn-runtime status
mn-runtime start
mn-runtime stop
```

Clear runtime Redis state:

```bash
./scripts/dev/clear-runtime-redis.sh --yes
```

Commit and push changes across sibling development repositories:

```bash
./git_commit_push_all.sh -m "Describe the update"
```

Use `--markdown-prettier` to format pending Markdown, or `--ruff-format`
to format pending Python files and type stubs.
To apply both before committing, run

```bash
./git_commit_push_all.sh --markdown-prettier --ruff-format -m "Describe the update"
```

Both flags use `uvx` (provided by uv) and the corresponding hook in each
repository's pre-commit configuration. They honor hook filters and formatter
settings. The pending files include untracked files and changes in unpublished
local commits. A formatting error stops that repository before commit or push.
The usual validation hooks run at push time.

The Rust client checkouts publish from `mn-api`, `mn-cli`, and `mn-client-support`.
Their Python archives in `mn-api-old`, `mn-cli-old`, and `mn-surface-old` track
the `python-legacy` branch of each corresponding repository. A Rust checkout
with a missing `origin` inherits the remote from its paired archive.

The bulk helper fetches the current branch and all remote tags before updating.
It commits uncommitted changes and pushes unpublished commits, including when
the working tree is already clean. Pushes use fast-forward history; divergent
branches stop for explicit reconciliation.
If a checkout contains uncommitted tracked files that are already
byte-identical to the fetched remote tip, it uses a recovery stash,
fast-forwards, verifies the trees match, and removes the redundant stash. It
stops without changing unique, untracked, or divergent work. For cross-host
development, commit and push on one host and use `git pull --ff-only` plus
`git fetch origin --tags` on the other; do not copy tracked files between
checkouts that will later receive the same commit.

Run its isolated Git regression test with:

```bash
./tests/shell/test-git-commit-push-all.sh
```

## Details

- [Google Artifact Registry Python Publishing](./GOOGLE_ARTIFACT_REGISTRY.md)
- [Released Package Inventory](./released.md)
- [MirrorNeuron Component Guide](../mn-docs/component-guide.md#deployment-scripts)
- [Installation](../mn-docs/installation.md)
- [Docker and OpenShell for Blueprints](../mn-docs/docker_and_openshell_for_blueprints.md)
- [Security Model](../mn-docs/security.md)

## Deployment scripts

Run these commands from the `mn-deploy` checkout. Each accepts `--help`.

| Command                                | Purpose                                                                                                                          |
| -------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `scripts/release.sh`                   | Preview or run a full release with `all`, update individual components with `changed`, or run the `check-runtime` gate.          |
| `scripts/publish/publish-component.sh` | Select one GAR publisher, for example `scripts/publish/publish-component.sh clients --version v2.0.1`. Add `--apply` to publish. |
| `scripts/release/client-artifacts.sh`  | Build Wasm clients with `clients`, validate a release `tag`, create a source `zip`, or `check` artifact files.                   |
| `scripts/dev/clear-runtime-redis.sh`   | Clear the selected Redis database or all Redis state after confirmation.                                                         |

The Python publisher path printed by `scripts/setup_google_artifact_registry.sh` also forwards to `scripts/publish/publish-component.sh python`.

## Publish changed components without advancing the runtime release

```bash
./scripts/release.sh changed # plan (same as --plan)
./scripts/release.sh changed --apply
./scripts/release.sh changed --apply --only python web-ui
./scripts/release.sh changed --apply --only clients --publish-scripts
./scripts/release.sh changed --apply --only clients --publish-clients-to-ios
./scripts/release.sh changed --apply --publish-scripts
./scripts/release.sh changed --apply --publish-scripts --remove-old-versions
```

This helper keeps `MN_DEFAULT_CORE_VERSION` and `MN_DEFAULT_INSTALL_VERSION`
unchanged. Changed Python projects receive independent
patch versions using the existing source fingerprints and dependency planner. Changed Web UI source
receives the next npm patch version. Unchanged packages retain their pins.
Changed Core and Membrane images are rebuilt from committed HEAD and published
under their existing numeric/`v` tags. Docker `latest` is updated only with
`--update-latest`; Docker repositories with immutable tags reject repairs.
Published Python and npm versions are immutable.

For Podman builds on ARM hosts, Core's Rust host is cross-compiled for amd64;
the remaining amd64 image stages run under the Podman machine's emulation.

A client-only release builds the three Rust checkouts together and publishes their
Wasm components to GAR under one version. With `--publish-scripts`, the public
client installer and its checksum advance to that version. Development installs
use the local Rust checkouts.

The default preview uses local Git history and writes no release metadata.
It reports uncommitted work; commit or stash it before `--apply`. Fetch tags
yourself if the locally pinned Docker/Web UI release tags are missing.
Builds use isolated committed sources. Python builds are cached under
`dist/component-updates/` and reused per package across changed release plans
when the version, source fingerprint and build formats match. Cached file hashes
are checked before reuse. If a previous attempt already uploaded a different
archive of the same source, the helper restores a matching validated cached build
only when its bytes match GAR's hashes. Changed source advances past versions
used by earlier cached builds, with dependency constraints checked again. Keep
these caches until publication finishes; a checksum conflict without a matching
original build still fails verification.
Generic SDK, motif and skill builds also retain their original bytes and hashes
before uploading, and reuse matching builds across release plans. Completed
generic uploads record their registry destination and source inputs; retries
verify every published payload and checksum before reusing them. Changed motif
and skill sources advance past versions reserved by earlier builds or uploads.
Uploads are verified against GAR file hashes. Web UI and Docker publishers
verify integrity/digests.
Requires the same publishing tools as `scripts/release.sh all`; set `MN_PUBLISH_PYTHON`
or prepare `.venv-gar-publish` with Python 3.12+, packaging, build and twine.
Use `--help` for registry, platform and component selection options.

After successful publication, the helper updates component defaults, the current
Python inventory, static Python project versions and the current Compose
template. It creates a new immutable support snapshot and advances
`MN_DEFAULT_INSTALL_SUPPORT_VERSION` and
`MN_DEFAULT_AGENT_PACKAGE_INDEX_VERSION` to that snapshot. Apply commits the
generated `mn-deploy` files and pushes `origin/main`. Commit the generated static
Python version changes in their source repositories separately.

`--publish-scripts` then copies `install.sh` and `uninstall.sh` to
`/Users/homer/Projects/mn-website/public` and commits and pushes them to
`origin/main`. Both publishing checkouts must be on `main` with an `origin`
remote and clean release files before the apply starts.

`--remove-old-versions` requires `--publish-scripts`. After all selected GAR
publications and both Git pushes succeed, it deletes displaced Docker digests
that have no remaining tags. Python and npm versions remain available because
installed nodes and immutable snapshots may still pin them. Retiring those
versions requires a separate, explicit registry cleanup after migrating consumers.
If a commit, push, or deletion fails, resolve it and rerun the same command to
resume using the pending release under `dist/component-updates/`.

GAR npm cannot republish an existing name/version, even after deletion;
see [Google's npm package contract](https://docs.cloud.google.com/artifact-registry/docs/nodejs/manage-packages).

## Notes

- Default runtime state is stored under `~/.mn`. The installer also keeps a shell
  environment file for both MirrorNeuron and OtterDesk at `~/.mn/env`.
- Generated Compose settings are stored in `~/.mn/docker-compose.env`. Binary and
  GitHub installs default to `MN_ENV=prod` and `MN_USE_LOCAL_SKILLS=0`; local
  source installs enable local skills explicitly. User-provided values override
  these defaults.
- Every installation starts the same federation-capable runtime; there is no
  worker-only install or runtime mode.
- LiteLLM binds to a federation-reachable interface by default so an
  authenticated peer gateway can route remote model requests through it.
  Restrict port `4000` to trusted LAN/VPN peers with the host firewall; agents
  still call their owner Core's LiteLLM gateway first.
- The Syncthing sidecar is forced into LAN-only mode before every start,
  including when it reuses an existing configuration. Relay and global
  discovery connections, NAT/STUN traversal, usage reporting, automatic
  upgrade checks, and crash reporting are disabled; configured LAN or VPN peer
  addresses continue to work.
- In binary mode, the `mn` and `mn-api` commands are linked under `~/.mn/bin`.
  Shell startup adds that directory automatically. Open a new terminal, or use
  the installer's printed reload command in your current terminal.
- Redis defaults to the Docker Official Image `redis:8`, which includes Redis
  Query Engine support for vector search. Set `MN_REDIS_IMAGE` before install
  or in `~/.mn/docker-compose.env` to pin a specific Redis 8+ tag or digest.
- The installer can set up the core, SDK, CLI, API, Web UI, Redis, and
  OpenShell depending on selected options. `--context-engine` prepares the
  versioned Membrane GAR image before use. A blueprint that requires context
  memory only starts that prepared image; it never builds Membrane source.
- On first use, the SDK generates the OpenShell gateway's credentials in a temporary
  container on the selected node and removes the container. The native CLI uses the published host port
  and Core connects over the internal runtime network.
- The optional host process `mn-web-ui-server` serves the Web UI on port
  `55173` by default. Binary installs use the version of `mirrorneuron-web-ui`
  pinned by the installer. Local checkouts can supply a built `dist` directory.
  Its local job-UI proxy resolves the authenticated job handle and forwards
  only that job's declared dashboard and companion ports; it never redirects a
  browser to a selected remote node's LAN address.
- Installs use default component selections. Pass `--interactive` to choose
  components individually.
- Use `./install.sh` or `./install.sh --mode binary` for release/package installs,
  `./install_dev.sh --mode github` for repository installs, or `./install_dev.sh`
  from a monorepo checkout for editable local installs.
- Local mode resolves the CLI, API, local agent packages, and selected skill projects together
  from sibling repositories. This prevents internal dependencies from falling
  back to GAR and allows local installs to use newly created MirrorNeuron
  packages before they are published to the package registry.
  Agent packages remain available with `--no-skills`: block compilation needs
  the selected default implementations before worker preparation, including
  the supervised-service agent used by CCTV.
  `--no-skills` skips optional skill packages but keeps local skills required by
  runtime services, including the definition-scoped Job response engine and its
  local dependency closure.
- Local, GitHub, and binary installs persist `MN_MEMBRANE_SOURCE_MODE=image`
  and use the versioned Membrane GAR runtime image. The context engine is a
  released container package in every install mode; its source checkout is not
  cloned or built when a blueprint starts.
- GitHub mode without `--version` installs from each repository's default branch.
  Use `--version v1.2.8` only when you want to pin GitHub installs to matching
  release tags.
- In full binary mode, component pins come from the selected installer script;
  `--version` changes its displayed installer label. Use the installer from the
  desired release tag to reproduce that release's independent component pins.
  In client-only mode, `--version` selects the three client artifacts. In binary mode,
  `--core-version`, `--sdk-version`, `--cli-version`, `--api-version`,
  and `--web-ui-version` can override those components independently; for
  example, `./install.sh --core-version v1.2.24 --sdk-version v0.1.1
--cli-version v1.2.24 --api-version v1.2.24 --web-ui-version v1.2.24`.
- `MN_DEFAULT_WEB_UI_SERVER_VERSION` pins the native proxy independently of the
  API. A client release using `--no-web-ui-server` retains that proxy pin so full
  installs continue requesting a published artifact. `MN_WEB_UI_SERVER_VERSION`
  overrides it explicitly.
- Binary installs download `mn-sdk` from the public GAR generic package
  `mirrorneuron-binaries/mn-sdk`: the native `mn-sdk`, `mn-runtime` and
  `mn-native-sdk-grpc` host binaries for the platform, the Linux worker CLI,
  the authoring wheel and the agent catalog, each checked against its
  published `.sha256`. Publish a release with
  `scripts/publish/publish-component.sh sdk --version vX.Y.Z --apply`.
  With no version flags, binary installs use `v1.3.47` for Core, SDK, CLI, API,
  Web UI, the package index, Membrane, and installer support.
- Versioned installer support files live under `install_support/<version>/`.
  Create a release snapshot with:

  ```bash
  ./scripts/save_install_support.sh --version v1.2.8
  ```

- For URL installs without a local checkout, the installer downloads the
  versioned runtime Docker Compose template and binary package index from the
  public `mn-deploy` GitHub repository.
- Installs prepare the Membrane context engine by default: the installer pulls
  the versioned GAR image before any context-memory blueprint runs. Use
  `--no-context-engine` only when the local runtime must omit it. `mn runtime
ensure-context-engine` performs the same package preparation for an existing
  install.
- Python packages published to Google Artifact Registry are controlled by
  `package-index/python-packages.toml`.
  The inventory includes the optional `mirrorneuron-computer-use-skill`; it is
  not a binary installer default and requires separate native OS grants to run.
- Binary mode downloads the client Wasm components from versioned GAR generic packages. Runtime Python packages
  come from
  `https://us-central1-python.pkg.dev/mirrorneuron-public-packages/agent-skills/simple/`, with public dependencies resolved directly from PyPI; the Web UI comes from `https://us-central1-npm.pkg.dev/mirrorneuron-public-packages/mirrorneuron-npm/`, while its public build dependencies come directly from npmjs;
  and runtime images come from the `mirrorneuron-runtime` Docker repository.
- Binary mode installs agent definitions and the Membrane Python runtime from
  that package repository and uses the versioned Membrane GAR image. It does
  not clone `mn-motifs` or `Membrane`; repository checkouts remain development
  inputs for GitHub/local modes.
- Binary mode does not preinstall skill packages. Each blueprint installs its
  declared skill dependencies when they are needed.
- GAR setup:

  ```bash
  ./scripts/setup_google_artifact_registry.sh \
    --project mirrorneuron-public-packages \
    --location us-central1 \
    --repository agent-skills \
    --npm-repository mirrorneuron-npm
  ```

- GAR publish/sync dry run:

  ```bash
  ./scripts/publish/publish-component.sh python \
    --project mirrorneuron-public-packages \
    --location us-central1 \
    --repository agent-skills
  ```

- GAR publish/sync apply:

  ```bash
  ./scripts/publish/publish-component.sh python \
    --apply \
    --project mirrorneuron-public-packages \
    --location us-central1 \
    --repository agent-skills
  ```

- Web UI GAR npm publish dry run:

  ```bash
  ./scripts/publish/publish-component.sh web-ui --version v1.2.30
  ```

- Web UI GAR npm publish apply:

  ```bash
  ./scripts/publish/publish-component.sh web-ui \
    --apply \
    --version v1.2.30
  ```

- Public Core multi-platform Docker image GAR apply:

  ```bash
  ./scripts/publish/publish-component.sh core \
    --apply \
    --version v1.2.30
  ```

  On Apple Silicon this automatically registers QEMU for the x64 release
  image. The standard `./scripts/release.sh all -v 1.2.30 --apply` flow runs this local
  publisher; the Core GitHub Actions workflow only publishes OTP archives.

- Public Membrane Rust binary and Docker image GAR dry run:

  ```bash
  ./scripts/publish/publish-component.sh membrane \
    --version v1.2.8
  ```

- Public Membrane Rust binary and Docker image GAR apply:

  ```bash
  ./scripts/publish/publish-component.sh membrane \
    --apply \
    --version v1.2.8
  ```

  On ARM64 hosts this automatically registers the pinned QEMU binfmt handler
  before building the amd64 image. Use `--qemu never` only when the host already
  provides amd64 emulation.

- Public Otterdesk desktop app package GAR apply:

  ```bash
  ./scripts/publish/publish-component.sh otterdesk \
    --apply \
    --version v1.2.8
  ```

## Python package index

To release only the SDK wheel, matching SDK binaries and clients while keeping
unrelated skill pins, use `scripts/release.sh changed --only clients sdk python
--python-packages mn-sdk --no-web-ui-server --plan`, then `--apply` after checking
the plan. The package selector validates dependency compatibility before builds.

`package-index/python-packages.toml` lists the skill, agent and Membrane Python
projects. It no longer lists the legacy `mn-python-sdk` packages; the SDK ships
as the GAR generic package `mn-sdk` (see "SDK"). A new release
must publish the indexed packages and refresh its version pins and
install-support snapshot together. Release preparation compares tracked package inputs with the previous release
and automatically increments changed packages by one patch. The planner then
checks all internal runtime and optional dependencies and promotes packages to
the lowest compatible final `MAJOR.MINOR.PATCH`, including when a requirement
uses a development minimum such as `>=1.3.58.dev83`. It never selects development
versions or lowers existing versions. Conflicting requirements stop preparation
before metadata changes. Unchanged packages retain their versions when compatible;
manually advanced static versions are preserved. Skills, agents, and Membrane Python
projects advance independently. The CLI, API, and support Wasm releases share
a version so each client can use its matching support component. Historical snapshots remain immutable. The aggregate release builds and verifies the complete Python
inventory and self-contained Web UI package directly from sibling worktrees in
GAR before it pushes the prepared source tags. `scripts/release.sh all` uses `uv` to
create its dedicated Python publishing environment and install the required
build, Twine, keyring, and GAR authentication packages automatically. GitHub
release workflows are neither awaited nor used as package sources.
An existing dedicated publishing environment with another Python minor is
recreated with Python 3.12 before publishing.

Run `./scripts/release.sh all -v 1.4.0 --plan` (or omit `--plan`; it is the
default) for a read-only preview, and add `--apply` to publish. Preview
uses `MN_PUBLISH_PYTHON`, the existing publishing environment (`MN_GAR_PUBLISH_VENV`
or `.venv-gar-publish` in `mn-deploy`), or `python3` on PATH when that environment
is absent. Planning needs Python 3.12 with `packaging` and `tomllib`, without
the publishing dependencies. Preview never installs dependencies.

Use `--publish-clients-to-ios` with `all --apply` or `changed --apply` to
copy the three checksum-verified GAR client Wasms into the sibling iOS app's
`OtterDesk/Resources/Client` folder. Override the iOS checkout with
`MN_IOS_APP_DIR`. The copy has its own `publish-clients-to-ios` aggregate
resume phase.

Run `./scripts/release.sh all --apply --publish-scripts` to also publish the
tagged `install.sh` and `uninstall.sh` to the public website after the full
release completes. Keep the website checkout's installer files clean before
starting the release. Website publication has its own `publish-scripts` resume
phase.

Each publishing step is a named resume phase. On failure, the script prints the
exact recovery command, for example:

```bash
./scripts/release.sh all -v 1.3.46 --apply --resume-from web-ui
```

A resumed release validates the existing local release tags. Web UI builds run
from the release tag in a temporary directory, and Membrane/Core Docker builds
also use their tagged source, so those repositories may advance without changing
the release inputs. Resuming at the Python phase additionally requires package
source checkouts to remain at their tagged commits. Earlier phases are skipped.
Source and wheel tests do not require a live runtime installation.
The Python publisher validates frozen dependency pins before building and keeps
the built-wheel compatibility gate before upload. An incompatible frozen set
requires a new aggregate release version, rather than a Python-phase resume;
see [release recovery](./HOW_TO_RELEASE.md#automatic-and-independent-versions).
Python backends build from temporary source archives so generated `build/` and
`.egg-info` files cannot dirty the source repositories or block retries.

The current Compose template starts the authenticated Membrane v2 service with
CPU processing, authoritative Markdown and one disposable DuckDB index per job.
Optional last-resort record selection uses the existing LiteLLM `default` route
after CPU compaction still exceeds the final budget. Context preparation does not
download or start a separate Docker Model Runner compressor. The installer creates a private persistent
`context_auth.token` and forwards the same token to Core and workers. Publish a
coordinated SDK/engine release before using binary installs; immutable historical
support snapshots retain their original contracts.

The current installer defaults Membrane to the GAR engine release `v2.0.0`:
`us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/membrane-context-engine:v2.0.0`.
It implements `mirrorneuron.context.v2` for the matching Membrane SDK 2 clients,
with CPU Markdown memory and DuckDB indexes. Older context protocols and automatic
memory migration are unsupported. Historical install-support snapshots remain
unchanged.
The release supports `linux/amd64` and `linux/arm64`, was built from Membrane
commit `f857d47725e50e1c3aa3d149694ca5e6c75f389f`, and resolves to manifest digest
`sha256:7edd1cb92e4e053f44da6b147e97bfdad63162f12a3dbd277fa23ee9855442e3`.
The installer `--version` does not change this independent engine version. Use
`MN_MEMBRANE_ENGINE_IMAGE_TAG` to select an explicit engine release.

Use `./install_dev.sh --build-membrane` to build the Membrane runtime
image from the sibling `Membrane` checkout instead. Set `MN_MEMBRANE_DIR` to use a
specific local checkout. The release installer pulls its pinned image. GitHub mode also uses GAR. The flag selects `mirror-neuron-memory-engine:local`,
records source mode, and builds the Dockerfile `runtime` target once per installer
invocation using the Podman build cache. Subsequent runtime/blueprint startup
does not build images. Missing source and `--build-membrane --no-context-engine`
fail before installation; a failed build stops installation. No image is published.

Some VPN exits cannot reach the CDN behind `deb.debian.org` and
`security.debian.org`. If it does not answer, image builds use
`http://debian.csail.mit.edu`, which serves both archives; APT still verifies
their signatures. Set `MN_DEBIAN_MIRROR` to choose another mirror that serves both
`/debian` and `/debian-security`. The developer installer passes the mirror to the
Core and locally built Membrane images, and the SDK uses the same rule for
blueprint worker images.

Source installs keep Cargo output under `$MN_HOME/cache` (clients, SDK and Linux
worker CLI) and use the Podman layer cache for images, so a reinstall compiles
only what changed. Local source changes are always compiled, with or without
flags; local mode also runs the Web UI build when npm is available.
`./install_dev.sh --rebuild` discards those Cargo caches and
builds images with `--no-cache`. A caller's `CARGO_TARGET_DIR` is never removed.
`--reset` and uninstalling clear the Cargo caches under `$MN_HOME`.

## Delete GAR package versions

```bash
./scripts/release/clear-gar.sh -v 1.3.48 --dry-run  # Preview only.
./scripts/release/clear-gar.sh -v 1.3.48            # Delete versions strictly below 1.3.48.
./scripts/release/clear-gar.sh -a                   # Delete all stored package versions.
```

The script inventories every repository location in
`mirrorneuron-public-packages`. Set `MN_GAR_PROJECT` or pass `--project` to
select another project. It prints each selected version and its tags, then
requires the exact uppercase answer `YES`. There is no confirmation bypass.
Repository definitions and IAM are retained; virtual repositories have no
stored artifacts and are skipped. An inventory failure prevents deletion.
A changed deletion plan after confirmation requires a fresh run and confirmation.

Cutoff comparisons are numeric, so `1.3.9` is older than `1.3.48`, while
`1.3.100` is newer. Common prereleases are older than their final release.
Docker versions are selected by release tags; a digest with any comparable tag
at or above the cutoff is retained. Untagged images and unrecognized version
names are reported and skipped in cutoff mode, but included by `-a`.
Deleting a selected version removes its associated tags, including aliases.
For OCI image indexes, the script removes a selected parent manifest before
retrying deletion of any selected child it references. It never expands the
confirmed deletion plan to remove an unselected parent.
This uses Google's [Artifact Registry version deletion command](https://docs.cloud.google.com/sdk/gcloud/reference/artifacts/versions/delete).

**Deletion is permanent.** The cutoff applies to each package's own version,
including independently versioned packages still required by a newer release.
Old installer snapshots, blueprints, and deployed applications can therefore
lose required artifacts. The script does not rewrite their dependency pins.

Requires authenticated `gcloud` with Artifact Registry deletion permission and
Python 3.10+. Run offline regression tests with:

```bash
uv run --no-project --python 3.12 --with pytest --with pyyaml --with packaging python -m pytest tests/test_clean_gar.py -q
```

## Filesystem runtime memory (unreleased)

The current Compose template mounts the installed home directory's `memory/`
into Membrane at `/var/lib/mirrorneuron/memory` and sets
`MN_CONTEXT_FS_MEMORY_ROOT`. Markdown revisions hold complete preprocessed text
and durable runtime receipts. Job memory is shared explicitly; run memory is
isolated. One disposable DuckDB file per job provides lexical, graph and vector
queries. `MN_CONTEXT_AUTH_TOKEN` binds trusted runtime access. Optional
`MN_CONTEXT_OBSERVABILITY=true` logs detailed authorized sources and assembly.
Membrane has no Redis dependency and CPU settings default to two DuckDB threads
and 256 MiB. Optional embeddings require a configured local CPU checkpoint.
This profile requires Membrane SDK 2 and the matching v2 engine. A new coordinated
release is required for binary installations; historical snapshots remain unchanged.
These source edits do not restart or reset an installed runtime.

Membrane publishes its authenticated gRPC port on host loopback for native Job
responders: `127.0.0.1:50052`, configurable with `MN_CONTEXT_HOST_PORT`.
Docker workers keep the internal service address. The matching SDK resolves
host connections and the installed private `context_auth.token`. Existing
runtimes must apply the current Compose template and restart the native SDK
service to use this contract; job and memory data remain intact.

Managed Markdown context turns may bind a trusted serving-tokenizer integration
with `MN_CONTEXT_TOKEN_COUNTER_FACTORY=package.module:create_counter`. The factory
receives `request`, `scope` and `principal` keyword arguments and returns a
Membrane `VerifiedCounter` calibrated against actual provider prompt usage for
that request's serving route, including tools and schema framing. Workers receive
the setting through native/runtime preparation. No factory means counting remains
unavailable; errors or lexical/byte estimates never authorize dispatch. Install
the serving integration in the worker environment before enabling live managed
turns. Tokenization and context processing must remain on CPU.

Membrane no longer contains Python packages. mn-sdk ships Membrane's client
logic as a WIT component inside its own wheel, so the install adds
only the `context` extra (wasmtime). mn-python-sdk still depends on the
published `mirrorneuron-membrane-python-sdk` 2.2.x; local installs of that SDK
build it from Membrane's `legacy-python` tag. The package index no longer lists
the Membrane Python SDK, `mn-context-source-code` or the Membrane benchmarks.
Historical install-support snapshots are unchanged.
The existing code-search and BEAM-analysis skill checkouts are also registered
as optional capabilities so declared source-mode dependencies resolve through
the same inventory. Their registration does not publish a release.

The unreleased skill inventory uses `mirrorneuron-docs-to-markdown-skill` for
complete document conversion, embedded PDF extraction and lazy OCR. Separate
document-reading, PDF-extraction and OCR packages are removed from the current
inventory. Install-support snapshots remain historical release records.

## Local model serving

With the native source runtime, the six catalog models run with llama.cpp on
their selected Linux or macOS owner. Run `mn model add nano` to prepare Bolt and `mn model probe nano`
to exercise its LiteLLM route. The first start downloads the GGUF weights
into the model's host cache. Later starts reuse that cache. The SDK can
provision a verified native binary or use `MN_LLAMA_SERVER`.
See the [model runtime guide](../mn-docs/model-runtime.md#local-model-serving).

The Web UI sidecar supports owner-scoped Job UI forwarding across connected
computers, including live WebSockets. It requires the matching API relay and SDK
execution-bound UI handles. `tests/test_job_ui_proxy.py` exercises the actual
Compose JavaScript without Docker or a live runtime.

## Native computer-use app releases

`scripts/publish/publish-component.sh computer-use` plans by default;
`--apply` builds, Developer ID signs, notarizes, staples and publishes macOS arm64
and x86_64 ZIPs to public `mirrorneuron-binaries/mn-computer-use` in GAR. The native
app version plus the SHA-256 of bundled Swift/plist sources identifies an immutable
release. Per-architecture checksum manifests are uploaded last; existing artifacts
must match and are verified through anonymous HTTPS downloads. Unchanged releases
are verified and reused. The tool never changes repository IAM or overwrites files.

`release.sh all` runs the `computer-use` phase before Python publication;
`release-changed-components.py` also publishes/verifies native artifacts before a
changed computer-use skill wheel. New builds require macOS with Xcode Command Line
Tools, a Developer ID Application identity for team `983M79B224`, and either
`MN_NOTARY_KEYCHAIN_PROFILE`, `KEY`/`KEY_ID`/`ISSUER`, or
`APPLE_ID`/`APPLE_APP_SPECIFIC_PASSWORD`/`APPLE_TEAM_ID`.
`MN_COMPUTER_USE_SIGNING_IDENTITY` optionally selects the signing identity. Keep
credentials in the release environment/keychain, never in source or command logs.

The helper is not installed by OtterDesk or any runtime installer mode. Its skill
remains `binary_default = false`. Co-worker dependencies opt in with
`setup: on_install`; the SDK invokes setup during API hiring or CLI blueprint add.
Customer setup downloads and verifies the notarized artifact without a compiler,
Xcode or gcloud. Existing immutable install-support snapshots remain unchanged.

The runtime separation release gate (`scripts/release.sh check-runtime`) requires
Node for the shipped browser proxy and Elixir for execution credential binding.
Its offline phase runs worker SDK supervision
and endpoint-publication contracts plus `tests/test_job_ui_proxy.py`. The
`--two-runtimes` phase exercises the browser URL through the real HTTP surface
and both native gateways, including assets, video streaming and WebSockets.

## SDK

`./install_dev.sh --no-start` builds the Rust-based `mn-sdk`, its Python authoring interface and its native host lifecycle commands. Local mode reads the sibling `mn-sdk` checkout. GitHub mode builds the selected source ref. The legacy `mn-python-sdk` is no longer installed by `install_dev.sh`.

The source install reads agent templates from the portable catalog. It installs executable handler factories and the selected WIT skill providers into the host environment. GitHub mode keeps the skill checkout under its commit ID. When Membrane is enabled, the installer includes its gRPC client for source indexing and review memory.

The Rust runtime verifies its authenticated native SDK before starting Core.
When another installation occupies the default native SDK, API or Web UI port,
it selects and saves free host ports and updates Core's native proxy destination.
Explicit port environment values and custom configured ports remain fixed.
The completion message reads the saved Web UI address and port.
