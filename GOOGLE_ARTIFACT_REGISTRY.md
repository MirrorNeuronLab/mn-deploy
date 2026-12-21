# Google Artifact Registry Publishing

One public GAR project, `mirrorneuron-public-packages` in `us-central1`, is the
only source a production `install.sh` reads MirrorNeuron artifacts from. GAR
keeps one format per repository, so the project has four. All are
anonymous-read; `scripts/setup_google_artifact_registry.sh` creates them.

## What is published, in which format

Every artifact has its own version. A release uploads only the artifacts whose
source changed (`scripts/release.sh changed`); each publisher plans by default
and changes the registry only with `--apply`.

| Artifact                                                 | Source                            | Repository (format)               | Package                                 | Version                                       | Publisher                  | Consumer                            |
| -------------------------------------------------------- | --------------------------------- | --------------------------------- | --------------------------------------- | --------------------------------------------- | -------------------------- | ----------------------------------- |
| Skill wheels `mirrorneuron-*-skill`                      | mn-skills                         | `agent-skills` (python)           | per package                             | independent patch bumps in the index          | `publish.sh python`        | runtime, on demand                  |
| `mn-sdk` wheel, `mn-sdk-ext-local-tracing`               | mn-sdk/python                     | `agent-skills` (python)           | `mn-sdk`, …                             | mn-sdk's own version (`auto_version = false`) | `publish.sh python`        | install.sh (`pip download`)         |
| `mn.wasm`, `mn-api.wasm`, `mn-client-support.wasm`       | mn-cli, mn-api, mn-client-support | `mirrorneuron-binaries` (generic) | `mn-cli`, `mn-api`, `mn-client-support` | client version                                | `publish.sh clients`       | install.sh                          |
| `mn-web-ui-server-<target>` (4 targets)                  | mn-api                            | `mirrorneuron-binaries` (generic) | `mn-web-ui-server`                      | API version                                   | `publish.sh web-ui-server` | install.sh                          |
| `mn-sdk`, `mn-runtime`, `mn-native-sdk-grpc` × 4 targets | mn-sdk/rust                       | `mirrorneuron-binaries` (generic) | `mn-sdk`                                | mn-sdk's own version                          | `publish.sh sdk`           | install.sh                          |
| `mn-motifs.tar.gz`                                       | mn-motifs                         | `mirrorneuron-binaries` (generic) | `mn-motifs`                             | own version                                   | `publish.sh motifs`        | install.sh                          |
| `<skill>.wasm` + `components.json`                       | mn-skills                         | `mirrorneuron-binaries` (generic) | `mn-skills-wasm`                        | own version                                   | `publish.sh skills-wasm`   | runtime (`MN_SKILLS_WASM_BASE_URL`) |
| Membrane native archives                                 | Membrane                          | `mirrorneuron-binaries` (generic) | `membrane`                              | Membrane version                              | `publish.sh membrane`      | not used by install.sh              |
| Web UI static package                                    | mn-web-ui                         | `mirrorneuron-npm` (npm)          | `mirrorneuron-web-ui`                   | Web UI version                                | `publish.sh web-ui`        | install.sh                          |
| `mirror-neuron-core` (amd64, arm64)                      | MirrorNeuron                      | `mirrorneuron-runtime` (docker)   | `mirror-neuron-core`                    | `vX.Y.Z`, `X.Y.Z`, `latest`                   | `publish.sh core`          | install.sh (Podman)                 |
| `membrane-context-engine` (amd64, arm64)                 | Membrane                          | `mirrorneuron-runtime` (docker)   | `membrane-context-engine`               | `vX.Y.Z`, `X.Y.Z`, `latest`                   | `publish.sh membrane`      | install.sh (Podman)                 |

Not published: the LiteLLM proxy variant (Compose reuses the Core image) and
the NVIDIA OCR/transcribe skill runtime images.

Conventions:

- A generic package version is immutable. Each file `F` ships with `F.sha256`;
  publishers upload with `--skip-existing`, then download every file again and
  compare bytes (`scripts/release/generic-packages.sh`).
- `components.json` is the skill manifest: name, type, version and sha256 of
  every component. The publisher refuses a file whose digest or WebAssembly
  component header does not match it.
- mn-sdk ships its wheel and its native binaries at one version. Bump
  `mn-sdk/python/pyproject.toml` and `mn-sdk/rust/Cargo.toml` together; the
  release tooling never bumps them and skips mn-sdk, with a warning, when its
  sources changed without a bump.
- install.sh pins each artifact (`MN_DEFAULT_*_VERSION`). For artifacts that
  predate their GAR package it falls back to the earlier location: the GitHub
  release asset for `mn-web-ui-server`, and the `mn-sdk` generic package for the
  wheel and `mn-motifs.tar.gz`.

## Client WebAssembly components

`scripts/publish/publish-component.sh clients --version vX.Y.Z --apply` verifies the component identities before upload and reads the published files back. `install.sh --no-runtime` consumes these releases directly.

Tagged releases cache the original build by version and the three source trees before uploading.
The changed-component publisher retains it with the release plan. To retry from another
machine, pass the original Wasm files and checksums with `--artifacts DIR`. Another build of
the same Rust source can produce different bytes.

## Python repository pruning

`publish.sh python --apply` deletes GAR package names that are no longer in
the index. The 2.0 index dropped the legacy `mn-python-sdk-*`, `mn-agents`,
`mirrorneuron-cli`/`-api`/`-runtime`, Membrane Python and retired skill
packages, so the first apply removes them; install support snapshots before
v2.0.0 that name them no longer install. Pass `--no-prune` to keep them.

## Runtime Image Release Contract

For release tag `v1.2.27`, the local runtime publishers publish immutable and
convenience tags to the **Docker** `mirrorneuron-runtime` repository:

```text
us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/mirror-neuron-core:v1.2.27
us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/mirror-neuron-core:1.2.27
us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/mirror-neuron-core:latest
us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/membrane-context-engine:v1.2.27
us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/membrane-context-engine:1.2.27
us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/membrane-context-engine:latest
```

Binary installs select the release tag form (`:v1.2.27`). Do not point a
runtime image at the Python `agent-skills` repository.

Verify a published release with:

```bash
for image in mirror-neuron-core membrane-context-engine; do
  $HOME/google-cloud-sdk/bin/gcloud artifacts docker tags list \
    "us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/${image}" \
    --format='table(tag,version,updateTime)' \
    --sort-by='~updateTime'
done
```

The standard `scripts/release.sh all` flow builds and verifies every GAR artifact
from the local workspace before pushing source tags. It does not wait for or
consume GitHub release workflow artifacts.

## Package Source Layout

All MirrorNeuron-owned Python distributions publish to the standard `agent-skills` repository. Binary installers first force-install each indexed MirrorNeuron distribution from this GAR repository without dependencies, then resolve its missing public dependencies directly from PyPI. The Web UI build uses npmjs for public build dependencies and publishes only its self-contained static package to `mirrorneuron-npm`. No GAR remote or virtual proxy repositories are required.

## Auth

Publishing requires both normal `gcloud` auth and Application Default
Credentials because Twine uses Google's Artifact Registry keyring backend.

```bash
$HOME/google-cloud-sdk/bin/gcloud auth login
$HOME/google-cloud-sdk/bin/gcloud auth application-default login
$HOME/google-cloud-sdk/bin/gcloud auth application-default set-quota-project mirrorneuron-public-packages
```

Use the full `gcloud` path above if the SDK is not on `PATH`.

## One-Time Setup

Run this from `mn-deploy`:

```bash
cd $HOME/Projects/mirror-neuron-set/mn-deploy

PATH="$HOME/google-cloud-sdk/bin:$PATH" \
./scripts/setup_google_artifact_registry.sh \
  --project mirrorneuron-public-packages \
  --location us-central1 \
  --repository agent-skills \
  --npm-repository mirrorneuron-npm
```

The setup script verifies or creates the public Python and npm repositories,
checks auth, creates `.venv-gar-publish/`, and installs:

- `build`
- `twine`
- `keyring`
- `keyrings.google-artifactregistry-auth`

## Dry Run

Always run the dry run first. It builds all indexed packages, runs
`twine check`, generates `local-python-index/`, lists remote GAR packages, and
prints stale package names that would be deleted. It does not upload or delete.

```bash
PATH="$HOME/google-cloud-sdk/bin:$PATH" \
./scripts/publish/publish-component.sh python \
  --project mirrorneuron-public-packages \
  --location us-central1 \
  --repository agent-skills
```

Expected shape:

- `Indexed packages: 39`
- `Stale remote packages: 0` unless intentionally pruning
- `dist/python-packages/` contains built wheels/sdists
- `local-python-index/simple/` contains a local PEP 503-style index

Warnings from `twine check` about missing long descriptions are currently
non-fatal for some skill packages. Fix them package by package when polishing
package metadata.

## Publish

Only run `--apply` after the dry run passes and the package list is expected.
This uploads built distributions that are missing from GAR and deletes GAR
package names that are not present in the local package index.

```bash
PATH="$HOME/google-cloud-sdk/bin:$PATH" \
./scripts/publish/publish-component.sh python \
  --apply \
  --project mirrorneuron-public-packages \
  --location us-central1 \
  --repository agent-skills
```

Pruning is package-level: the script removes remote package names missing from
`package-index/python-packages.toml`, but it does not delete old versions of a
package that remains indexed. Package names are compared by their canonical
Python package name, so GAR and local spelling differences in `-`, `_`, or `.`
do not affect pruning.

GAR's Python repository endpoint does not support Twine's `--skip-existing`.
The publish script intentionally omits that flag and compares GAR file listings
before upload so reruns can complete a partially published version without
resending files that already exist.

## Web UI npm Package

The Web UI publisher runs `npm ci` and `npm run build` in the local
`mn-web-ui` checkout, then creates a dependency-free static npm tarball. This
uses npmjs for its public build dependencies. Binary installation downloads only the resulting self-contained MirrorNeuron package from GAR.

```bash
./scripts/publish/publish-component.sh web-ui --version v1.2.30
./scripts/publish/publish-component.sh web-ui --apply --version v1.2.30
```

Apply mode authenticates with a short-lived `gcloud auth print-access-token`
token, publishes to `mirrorneuron-npm`, and verifies the remote npm integrity
against the locally built tarball. A rerun accepts an identical version and
rejects different content under the same immutable version.

## Public Membrane Binaries And Docker Images

Membrane runtime publishing uses the same public GAR project:
`mirrorneuron-public-packages`.

The dedicated publisher is:

```bash
./scripts/publish/publish-component.sh membrane --version v1.2.8
```

Dry run is the default. To publish:

```bash
./scripts/publish/publish-component.sh membrane \
  --apply \
  --version v1.2.8
```

Defaults:

- Rust binary archives: `us-central1-generic.pkg.dev/mirrorneuron-public-packages/mirrorneuron-binaries/membrane:v1.2.8`
- Docker runtime image: `us-central1-docker.pkg.dev/mirrorneuron-public-packages/mirrorneuron-runtime/membrane-context-engine:v1.2.8`
- Docker platforms: `linux/amd64,linux/arm64`

The script creates the generic and Docker repositories if needed, grants
`roles/artifactregistry.reader` to `allUsers` with `--condition=None`, uploads
generic Rust release archives with `gcloud artifacts generic upload
--skip-existing`, and builds and pushes images with Podman manifest lists
(`--engine docker` or `MN_CONTAINER_ENGINE=docker` uses `docker buildx build --push`).

If GitHub release assets were already built, upload those instead of building a
local host-only Rust archive:

```bash
./scripts/publish/publish-component.sh membrane \
  --apply \
  --version v1.2.8 \
  --binary-artifacts-dir /path/to/membrane-release-assets
```

This publisher uses normal `gcloud auth login` credentials. The Python
publisher also needs Application Default Credentials because Twine uses the
Google Artifact Registry keyring backend.

To publish only the runtime image with the standalone Podman script:

```bash
gcloud auth login
./scripts/publish/membrane-podman.sh --apply
```

It publishes the installer's pinned version for `linux/amd64` and `linux/arm64`,
refuses to replace a published version without `--force`, and checks anonymous
download afterwards. `install_dev.sh` without `--build-membrane` pulls that image.

## Public Core Docker Image

The Core runtime image is published locally from the exact requested Core Git
tag:

```bash
./scripts/publish/publish-component.sh core \
  --apply \
  --version v1.2.30
```

The publisher pushes a multi-platform `linux/amd64,linux/arm64` manifest with
the `vX.Y.Z`, `X.Y.Z`, and `latest` tags. On an ARM64 release machine it
automatically registers pinned QEMU amd64 emulation. Erlang build commands use
single-mapped JIT memory during emulation because QEMU user mode cannot execute
the normal dual-mapped JIT memory layout.

Images are built with Podman by default; a running Podman machine is enough,
and its built-in QEMU emulates amd64. Pass `--qemu always` when an Apple Silicon
shell reports x64 through Rosetta, or `--qemu never` to skip the emulation build
argument. With `--engine docker` (or `MN_CONTAINER_ENGINE=docker`), Docker
Desktop and Docker Buildx are required instead, and QEMU is registered through a
short-lived privileged `tonistiigi/binfmt` container.

## Public Otterdesk Desktop Packages

Otterdesk desktop app packages can be published manually to the same public GAR
project without GitHub Actions:

```bash
./scripts/publish/publish-component.sh otterdesk \
  --apply \
  --version v1.2.8
```

By default the script uploads existing package files from
`../otterdesk-desktop-app/dist/` into:

`us-central1-generic.pkg.dev/mirrorneuron-public-packages/otterdesk-desktop/otterdesk:v1.2.8`

Build locally first when needed:

```bash
cd ../otterdesk-desktop-app
npm run build
npm run dist:mac:all
cd ../mn-deploy
./scripts/publish/publish-component.sh otterdesk --apply --version v1.2.8
```

Download a file through GAR:

```bash
gcloud artifacts generic download \
  --project=mirrorneuron-public-packages \
  --location=us-central1 \
  --repository=otterdesk-desktop \
  --package=otterdesk \
  --version=v1.2.8 \
  --name=otterdesk-v1.2.8-SHA256SUMS.txt \
  --destination=/tmp/otterdesk-download
```

## Install From Public GAR

Run `./install.sh --no-runtime --yes` to install the three Wasm clients from the version pinned in the installer. A full `./install.sh` also installs the mn-sdk binaries (generic `mn-sdk`), the mn-sdk wheel (`agent-skills` pip index), the motif catalog (generic `mn-motifs`), the web UI proxy (generic `mn-web-ui-server`), the Web UI package and the Core and Membrane images, each at its pinned version. It writes `MN_SKILLS_WASM_VERSION` and `MN_SKILLS_WASM_BASE_URL` for the runtime, which fetches skill components on demand.

## Package Index Fields

Each entry in `package-index/python-packages.toml` has:

- `name`: package name uploaded to GAR
- `path`: package directory relative to the `mirror-neuron-set` workspace root
- `publish_group`: coarse release grouping, such as `skill`, `skills` or `sdk`
- `installer_groups`: groups consumed by `install.sh --mode binary`
- `default_extras`: optional extras installed by default for a group
- `binary_default`: whether the package is part of the default binary runtime
- `build_formats`: optional list of build artifacts, defaulting to
  `["sdist", "wheel"]`
- `auto_version`: `false` when the owning project sets the version itself
  (mn-sdk); releases then never bump it
- `source_hash`: fingerprint of the tracked sources at the indexed version

Membrane no longer publishes Python packages.

## Public Read-Only IAM

The public standard, remote, virtual, npm, and Docker repositories require:

```bash
$HOME/google-cloud-sdk/bin/gcloud org-policies set-policy /private/tmp/public-registry-drs-exception.yaml \
  --project=mirrorneuron-public-packages

for repository in agent-skills mirrorneuron-npm; do
  $HOME/google-cloud-sdk/bin/gcloud artifacts repositories add-iam-policy-binding "$repository" \
  --project=mirrorneuron-public-packages \
  --location=us-central1 \
  --member=allUsers \
  --role=roles/artifactregistry.reader \
  --condition=None
done
```

The `--condition=None` flag avoids conditional-policy prompts and was required
when the public reader binding was created.

Verify:

```bash
$HOME/google-cloud-sdk/bin/gcloud artifacts repositories get-iam-policy agent-skills \
  --project=mirrorneuron-public-packages \
  --location=us-central1 \
  --format='table(bindings.role,bindings.members)'
```

Expected public binding:

```text
ROLE                               MEMBERS
['roles/artifactregistry.reader']  [['allUsers']]
```

## Troubleshooting

If `scripts/setup_google_artifact_registry.sh` says ADC is missing, rerun:

```bash
$HOME/google-cloud-sdk/bin/gcloud auth application-default login
$HOME/google-cloud-sdk/bin/gcloud auth application-default set-quota-project mirrorneuron-public-packages
```

If adding `allUsers` fails with `constraints/iam.allowedPolicyMemberDomains`,
the project-level org-policy exception is missing or has not propagated.

If publishing fails with:

```text
ERROR UnsupportedConfiguration: ... does not have support for the following features: --skip-existing
```

make sure `scripts/publish/publish-component.sh python` does not pass
`--skip-existing` to `twine upload`.

If anonymous `/simple/` returns `404` before publishing, that can simply mean
the repository is empty. After publishing, package pages should be visible to
public pip clients.
