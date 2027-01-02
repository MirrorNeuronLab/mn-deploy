# mn-deploy

Installs MirrorNeuron on your machine, removes it, and publishes its releases.

## Install

On macOS or Linux:

```bash
curl -fsSL https://mirrorneuron.io/install.sh | bash
```

To read the script first, run it from a checkout instead:

```bash
git clone https://github.com/MirrorNeuronLab/mn-deploy.git
cd mn-deploy
./install.sh --help
./install.sh
```

The installer sets up Podman when it is missing, starts the runtime and prints the next
command. Open a new terminal, then check it:

```bash
mn runtime status
```

### Windows

In PowerShell:

```powershell
irm https://mirrorneuron.io/install.ps1 | iex
```

[install.ps1](install.ps1) installs the client, [llama.cpp](https://llama.app/docs/installation)
and the runtime. It turns on WSL2 and installs the Podman CLI with winget when they are
missing. After turning on WSL2, Windows can need a restart. Then run the same command again.

To install only the client, or to pass another option:

```powershell
& ([scriptblock]::Create((irm https://mirrorneuron.io/install.ps1))) --no-runtime
```

The options are `--no-runtime`, `--no-start`, `--no-web-ui`, `--detect-only` and `--help`.
The runtime does not use the Windows llama.cpp yet. See
[Windows](docs/installation-roles.md#windows) for the details.

> [!NOTE]
> Windows needs a release newer than `v2.0.8`. With `v2.0.8`, the installer stops with
> `MN_CONFIG_INVALID`.

### Choose what to install

| Command                       | Installs                                               | Home            |
| ----------------------------- | ------------------------------------------------------ | --------------- |
| `./install.sh`                | CLI, API and runtime, connected automatically          | `~/.mn`         |
| `./install.sh --no-runtime`   | CLI, API and client support only                       | `~/.mn`         |
| `./install.sh --runtime-only` | Core, native runtime, Redis and execution dependencies | `~/.mn-runtime` |

Set `MN_HOME` to use another home. These options are the most useful:

| Option                          | Effect                                                               |
| ------------------------------- | -------------------------------------------------------------------- |
| `--interactive`                 | Ask before each component                                            |
| `--no-start`                    | Install without starting the runtime                                 |
| `--catalog github\|local\|host` | Choose the [blueprint catalog](services/blueprint-catalog/README.md) |
| `--detect-only`                 | Print the state of an existing install as JSON; change nothing       |
| `--start-podman`                | Start an existing Podman engine or machine, then exit                |
| `--verbose`                     | Show substeps, versions, paths and tool output                       |
| `--help-all`                    | List every option                                                    |

### Connect another machine

A started runtime prints an `mn node add` command that contains its token. Keep the token
private. From a machine with only the clients:

```bash
mn node add runtime.example --grpc-port 55051 --token "$RUNTIME_NODE_TOKEN"
mn blueprint run <blueprint-id>
```

For a runtime installed separately on the same machine, use
`mn node add local --runtime-home ~/.mn-runtime`. See
[installation roles](docs/installation-roles.md).

## Install from source

Prepare the host once, then install from the sibling checkouts:

```bash
./scripts/prepare_dev.sh
./install_dev.sh
```

`prepare_dev.sh` installs the missing build tools: C/C++ and `protoc`, Rust with rustfmt,
Clippy and `cargo-llvm-cov` (for `mn_test --rust-coverage`), uv and Python 3.12, Node.js, WAC,
the WASI SDK and Podman, plus Java on macOS. It can need sudo. On macOS, install the Xcode
Command Line Tools and Homebrew first.

| Command                             | Effect                                     |
| ----------------------------------- | ------------------------------------------ |
| `./install_dev.sh --no-runtime`     | Build only the Wasm clients                |
| `./install_dev.sh --mode github`    | Build from the GitHub repositories         |
| `./install_dev.sh --build-membrane` | Build the Membrane image from its checkout |
| `./install_dev.sh --rebuild`        | Discard the build caches first             |

## Reinstall, reset and uninstall

Run the same install command again to upgrade or repair. Jobs and data stay in place.

> [!WARNING]
> The commands below permanently delete data. The two resets and `--clear-models` ask you
> to type `YES`.

| Command                                | Deletes                                                               |
| -------------------------------------- | --------------------------------------------------------------------- |
| `./install.sh --reset`                 | `MN_HOME`, Redis, containers, volumes and models; then installs again |
| `./install_dev.sh --reset`             | Redis and runtime data; keeps downloaded models                       |
| `./install_dev.sh --clear-models`      | Managed model downloads only                                          |
| `./scripts/dev/clear-runtime-redis.sh` | All runtime Redis state, or one database with `--db`                  |
| `./uninstall.sh`                       | The installation, its containers and its volumes                      |
| `uninstall.ps1`                        | The same on Windows; keeps WSL, Podman and llama.cpp                  |

To start fresh with the desktop app too, close OtterDesk, finish the reset, then launch
OtterDesk with `--reset`.

## Steps that run on this computer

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

## GPU jobs

GPU jobs on Linux need the NVIDIA driver and the
[NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html).
Neither installer installs them, but both check that Podman can use an NVIDIA GPU.

Podman 4, which Ubuntu 24.04 installs, can't read the device file that current toolkits
write. The installers then add one setting to NVIDIA's refresh service and restart it,
which needs administrator access. If the GPU still isn't available, they print a warning
and finish. To apply the setting yourself:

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

## Release tools

Each command accepts `--help`. `changed`, `all` and `publish-component.sh` only preview
unless you add `--apply`.

| Command                                | Purpose                                                   |
| -------------------------------------- | --------------------------------------------------------- |
| `scripts/release.sh changed`           | Release only the components that changed (the usual path) |
| `scripts/release.sh all`               | Run a full release                                        |
| `scripts/release.sh check-runtime`     | Run the runtime separation gate                           |
| `scripts/publish/publish-component.sh` | Publish one component                                     |
| `scripts/release/client-artifacts.sh`  | Build the Wasm clients and check release files            |

`scripts/release/clear-gar.sh` is different: it permanently deletes published versions
after you type `YES`. Pass `--dry-run` to preview.

## Learn more

| Read                                                     | For                                                |
| -------------------------------------------------------- | -------------------------------------------------- |
| [Installer reference](docs/installer-reference.md)       | Modes, ports, paths, Podman, reset and versions    |
| [Installation roles](docs/installation-roles.md)         | Clients, runtimes, connections and lifecycle       |
| [Installation downloads](docs/installation-downloads.md) | What is downloaded, its size and the time it takes |
| [How to release](HOW_TO_RELEASE.md)                      | The release procedure                              |
| [Release and publish](docs/releasing.md)                 | Release options, resuming, deletion and bulk push  |
| [Google Artifact Registry](GOOGLE_ARTIFACT_REGISTRY.md)  | Registry setup and access                          |
| [released.md](released.md)                               | Published versions                                 |
| [Installation guide](../mn-docs/installation.md)         | The full user guide                                |
| [AGENTS.md](AGENTS.md)                                   | Installer rules and offline tests                  |
