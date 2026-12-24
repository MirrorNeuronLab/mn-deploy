# Application surfaces and runtime nodes

The installer supports three roles. `MN_HOME` overrides the default
home and each installed command remembers its home.

| Command                       | Role      | Installed components                                            | Default home    |
| ----------------------------- | --------- | --------------------------------------------------------------- | --------------- |
| `./install.sh`                | `full`    | CLI/API surface and runtime node                                | `~/.mn`         |
| `./install.sh --no-runtime`   | `client`  | Wasm CLI, API and client support on host Wasmtime               | `~/.mn`         |
| `./install.sh --runtime-only` | `runtime` | Core, SDK, Redis, and selected execution dependencies in Podman | `~/.mn-runtime` |

The Rust CLI and API call `mn-client-support` through the versioned WIT interface over an authenticated loopback connection. Support connects to Core over `mirrorneuron.runtime.v1.RuntimeControlService`. Its build includes a copy of the runtime protobuf. Production execution nodes install the Linux SDK and its Python environment using the pinned Core image, and run the SDK control service in Podman. The host lifecycle launcher is a released Rust executable.

Full and runtime installs stage the Bytecode Alliance WAC executable in the
Linux SDK environment. The runtime uses it to link WebAssembly blueprint workers
to their declared skill components during preparation. Reinstalls verify the
managed binary against the pinned release digest and download it when needed.

The production client requires Wasmtime and the runtime requires Podman. Python,
pip and Git run inside Podman. Git repository catalog operations use the connected
runtime. A client without a connection can read an existing local catalog or the
public HTTPS hosted catalog.

The role flags are mutually exclusive. All modes support client-only installation. The runtime-only role is available in binary mode. Client-only installation installs three WASI components, stock Wasmtime and user-owned state under `MN_HOME`. `install.sh` downloads versioned Wasm assets from GAR. `install_dev.sh` builds from the three sibling checkouts by default or from their Git refs with `--mode github`.

Full and runtime installations start their selected services by default. Use
`--no-start` to prepare an installation without starting services. A full startup
waits for authenticated runtime readiness before starting its surface. It creates
an automatic local connection if no profile exists. A client starts no services;
`mn-api` is an optional foreground process.

## Windows

`install.ps1` installs a client on Windows and a full installation inside Podman's WSL2
machine. With `--no-runtime`, it installs only the client.

| Where                 | What runs there                                                     |
| --------------------- | ------------------------------------------------------------------- |
| Windows               | `mn` and client support on Wasmtime, the Podman CLI, llama.cpp      |
| Podman's WSL2 machine | The unmodified `install.sh --yes`: Core, SDK, Redis, API and Web UI |

It installs each missing part in this order:

1. **WSL2 2.5.1 or later.** One administrator prompt runs `wsl --update` and
   `wsl --install --no-distribution`. If Windows must restart, the installer stops. Run it
   again after the restart.
2. **The Podman CLI**, with `winget install -e --id RedHat.Podman`.
3. **A Podman machine.** An existing WSL machine is reused and never replaced.
4. **The client**, in `%USERPROFILE%\.mn`. Its versions come from the pins in `install.sh`.
5. **llama.cpp**, with its own installer, so that it runs on Windows and can use the GPU. If
   this step fails, the installation continues.
6. **The runtime**, in the machine's `~/.mn`.

`mn runtime` commands run inside the machine. `mn runtime start` also starts the machine and
saves the connection. The runtime does not start with Windows, so run it after a restart.

Limits:

- The runtime does not use the Windows llama.cpp. It looks for a GPU and starts model servers
  inside the machine.
- Blueprints in a local Windows folder are not supported. Use catalog blueprints.
- `--runtime-only` and `--catalog` are not available.

`uninstall.ps1` removes the runtime from the machine, then the client. It keeps WSL, Podman,
its machine and llama.cpp, because other programs may use them.

## Connect

```bash
# On the execution computer:
./install.sh --runtime-only
# Share its reachable Core gRPC host/port and runtime.token securely.

# On an application computer:
./install.sh --no-runtime
mn node add runtime.example --grpc-port 55051 --token "$RUNTIME_NODE_TOKEN"
mn blueprint run example --node worker@example --queue

# Alternatively, attach separately installed parts on the same computer:
mn node add local --runtime-home ~/.mn-runtime
mn-api
```

Use a runtime control token, not a surface API bearer token or federation token.
A remote host is a hostname or IP address, optionally with a port; HTTP API URLs
are not runtime endpoints. IPv6 addresses with ports use brackets. Local
attachment reads installed private credentials and validates the installation
identity; omitting `--runtime-home` requires exactly one discoverable runtime.
No anonymous remote attachment is supported. Expose the Core endpoint only over
your intended trusted network or secure tunnel.

CLI and API share one atomic mode-0600 `MN_HOME/client.json` profile. Validation
checks runtime identity, protocol version and required capabilities before
committing the profile. A failed connection leaves the prior profile intact;
subsequent requests use a successful change while existing streams retain their
original connection. Legacy `api_url` profiles require explicit reconnection
with a runtime endpoint/token and remain intact until that succeeds.

The first `mn node add` attaches the surface to an entry runtime. Later additions
ask that runtime to federate with another runtime. All runtime nodes belong to
the shared cluster; the surface never registers as a compute node. A full install
uses this same native connection protocol for its local node.

`mn node list/show` inspect cluster membership. `mn node remove NODE` removes that
runtime from the cluster only after its authoritative drain and admission checks
pass. Drain and finish existing work first; removal does not cancel work, stop
services, uninstall packages or erase data. Removing the entry node also deletes
this surface's connection profile. The REST equivalents are `POST /api/v1/nodes`
and `DELETE /api/v1/nodes/{node_id}`.

## Runtime ownership

The runtime service lives in `mn-sdk/rust/crates/runtime` with Python domain
providers in `mn-sdk/python/mn_sdk/host`. It owns host lifecycle, SDK service hosting, model/storage
monitors, context-service startup, blueprint catalogs, preparation hooks,
dependency setup, durable preparation operations, and delivery observation.
Core owns membership, admission, scheduling, execution, persistence and ownership.
The SDK owns wire contracts, clients, validation and reusable preparation logic.
Neither surface package depends on the runtime package; runtime modules never
import either surface package.

Core's exposed gRPC endpoint serves the versioned runtime-control gateway. It
terminates the runtime credential and delegates work to the SDK service on the
runtime Compose network. Peer forwarding uses registered Core membership and separate federation
credentials. Required capabilities cover catalog, preparation, durable operations,
events, artifacts, uploads, job UIs, membership and MCP. Incompatible nodes fail
with an upgrade instruction instead of selecting another transport.

The surface continues to expose REST `/api/v1`, including structured errors,
operations, SSE, byte ranges, downloads, existing uploads and job UI HTTP and
WebSockets. Its bearer token comes from `api.token` or `MN_API_TOKEN` and is never
forwarded to a runtime or job UI. Runtime owner streams replace owner-node REST
calls. File reads retain owner/generation fences; UI streams retain execution
identity, registered port allowlists and cancellation.

Blueprint preparation runs on runtime nodes and survives a surface disconnect.
Remote catalog IDs and input paths resolve on the runtime. Existing local path,
repository, revision and offline workflows require attachment to a local runtime;
there is no new implicit source packaging/upload workflow. Configuration overrides,
job/run IDs, node selection, queue admission, scheduling and monitoring keep their
existing meanings. After an interrupted request, observe its existing job or
operation before submitting again: transport clients never automatically resubmit.

## Lifecycle and maintenance

`MN_HOME/bin/mn-runtime` and `MN_HOME/server.sh` operate without CLI/API packages:

```bash
~/.mn-runtime/bin/mn-runtime status --json
~/.mn-runtime/server.sh start
~/.mn-runtime/server.sh stop
```

The `mn runtime` commands delegate to that installed entry point. In client mode
they report that no local runtime is installed and never bootstrap one. Stopping
an API or CLI process leaves runtime preparation and execution running.

`install_metadata.json.install_role` is `full`, `client` or `runtime`. Same-role
reinstallation preserves identity, jobs, credentials and connection settings.
Changing roles requires another installation directory; an installer does not
implicitly convert an existing directory. Detection, reset, uninstall, package
selection and service startup follow the persisted role. An explicit reset remains
destructive and uses the installer's existing confirmation. Uninstall only targets
the selected installation and its owned resources.

## Release gate

Release the matching Core, SDK components, runtime, CLI and API pins together with
a new immutable installer-support snapshot. Historical snapshots are unchanged.
Run package/import closure checks, offline contracts, fake-tool installer tests,
and pinned repository checks before publishing. The live acceptance gate must be
explicitly provisioned:

```bash
cd ../mn-system-tests
RUN_MN_SYSTEM_TESTS=1 MN_SPLIT_RUNTIME_ACCEPTANCE=1 \
  PYTHONPATH=../mn-python-sdk/packages/runtime/src \
  .venv/bin/python -m pytest tests/integration/live/test_split_runtime_acceptance.py
```

That test uses two private Core/native processes, temporary Redis containers,
independent credentials and ephemeral ports; it never attaches to an installed
node. A skipped live gate is not release acceptance.

Use the coordinated Core, SDK, Wasm client-support and installer-support pins
from the release pipeline. Matching SDK and client-support artifacts must be
published before the updated binary installer can use the containerized runtime.

`bash scripts/release.sh check-runtime --two-runtimes` runs all required local
checks, clean wheel builds and the provisioned acceptance test. `release.sh all`
requires it before publishing, including resumed releases. Review-time source
checks use `python-package-index.py --verify-worktree`; publishing still
requires clean committed source matching the index and immutable release tags.
