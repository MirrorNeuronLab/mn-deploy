# Release and publish

The details behind the release tools. Follow [How to release](../HOW_TO_RELEASE.md) for the normal procedure and [Google Artifact Registry](../GOOGLE_ARTIFACT_REGISTRY.md) for setup and access. Every tool previews by default; `--apply` publishes. Run the commands from the `mn-deploy` checkout.

## Update changed components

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

`--publish-scripts` then copies `install.sh`, `uninstall.sh` and the Windows scripts
`install.ps1` and `uninstall.ps1` to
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

### Release only the SDK and clients

To release only the SDK wheel, matching SDK binaries and clients while keeping
unrelated skill pins, use `scripts/release.sh changed --only clients sdk python
--python-packages mn-sdk --no-web-ui-server --plan`, then `--apply` after checking
the plan. The package selector validates dependency compatibility before builds.

## Full release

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
tagged `install.sh`, `uninstall.sh`, `install.ps1` and `uninstall.ps1` to the public
website after the full release completes. Keep the website checkout's installer files clean before
starting the release. Website publication has its own `publish-scripts` resume
phase.

### Resume a failed release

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
see [release recovery](../HOW_TO_RELEASE.md#automatic-and-independent-versions).
Python backends build from temporary source archives so generated `build/` and
`.egg-info` files cannot dirty the source repositories or block retries.

### Runtime separation gate

The runtime separation release gate (`scripts/release.sh check-runtime`) requires
Node for the shipped browser proxy and Elixir for execution credential binding.
Its offline phase runs worker SDK supervision
and endpoint-publication contracts plus `tests/test_job_ui_proxy.py`. The
`--two-runtimes` phase exercises the browser URL through the real HTTP surface
and both native gateways, including assets, video streaming and WebSockets.

## Python package index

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

- Python packages published to Google Artifact Registry are controlled by
  `package-index/python-packages.toml`.
  The inventory includes the optional `mirrorneuron-computer-use-skill`; it is
  not a binary installer default and requires separate native OS grants to run.

The current Python release inventory includes the macOS logs and temporal graph
skills required by Mac security investigator. These new inventory entries use
the skills checkout's next final version, `1.3.61`; publishing and a new support
snapshot remain part of the coordinated release. Existing snapshots are immutable.

The unreleased skill inventory uses `mirrorneuron-docs-to-markdown-skill` for
complete document conversion, embedded PDF extraction and lazy OCR. Separate
document-reading, PDF-extraction and OCR packages are removed from the current
inventory. Install-support snapshots remain historical release records.

## Installer support snapshots

- Versioned installer support files live under `install_support/<version>/`.
  Create a release snapshot with:

  ```bash
  ./scripts/save_install_support.sh --version v1.2.8
  ```

## Publish one component

The Python publisher path printed by `scripts/setup_google_artifact_registry.sh` also forwards to `scripts/publish/publish-component.sh python`.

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

### Native computer-use app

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

## Delete package versions

**Deletion is permanent.** The cutoff applies to each package's own version,
including independently versioned packages still required by a newer release.
Old installer snapshots, blueprints, and deployed applications can therefore
lose required artifacts. The script does not rewrite their dependency pins.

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

Requires authenticated `gcloud` with Artifact Registry deletion permission and
Python 3.10+. Run offline regression tests with:

```bash
uv run --no-project --python 3.12 --with pytest --with pyyaml --with packaging python -m pytest tests/test_clean_gar.py -q
```

## Push the development workspace

```bash
./git_commit_push_all.sh -m "Describe the update"
```

Use `--markdown-prettier` to format pending Markdown and TypeScript, or
`--ruff-format` to remove unused imports from pending Python files and type
stubs and format them. Other lint errors still stop the push.
To apply both before committing, run

```bash
./git_commit_push_all.sh --markdown-prettier --ruff-format -m "Describe the update"
```

Both flags use `uvx` (provided by uv) and the corresponding hooks in each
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
