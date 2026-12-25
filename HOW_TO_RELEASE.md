# How to Release MirrorNeuron

MirrorNeuron is a multi-repository release. Source tags identify the released
commits, while Google Artifact Registry (GAR) is the sole package and runtime
artifact authority. GitHub tag workflows may remain enabled, but the release
process does not wait for or consume packages produced by them.

## Update-only release (usual)

Publish only the artifacts whose source changed. Each gets its own next
version; nothing else is rebuilt or re-uploaded:

```bash
./scripts/release.sh changed # Plan (the default): show each changed component and its next version.
./scripts/release.sh changed --apply  # Build, publish, verify, then commit and push the new pins.
./scripts/release.sh changed --apply --only clients --publish-clients-to-ios
./scripts/release.sh changed --only clients web-ui motifs skills-wasm --apply --no-web-ui-server
```

Every changed component gets the next patch version (mn-sdk included: its
wheel and native binaries move together, and the bump is written into
`python/pyproject.toml`, `rust/Cargo.toml` and `rust/Cargo.lock` after a
successful publish; commit those in mn-sdk). `./scripts/release.sh changed`
is the same command.

Kinds: `python` (including the mn-sdk wheel), `clients` (with `mn-web-ui-server`),
`sdk`, `motifs`, `skills-wasm`, `web-ui`, `core` and `membrane`. A first
release of `mn-motifs` or `mn-skills-wasm` publishes the version install.sh
already pins. Every single publisher also plans by default:
`./scripts/publish/publish-component.sh <kind> --version vX.Y.Z` lists the uploads, and `--apply`
performs them. See GOOGLE_ARTIFACT_REGISTRY.md for each artifact's format.

## Aggregate release

Run the orchestrator from `mn-deploy`:

```bash
./scripts/release.sh all --plan   # Preview (the default) using local tags; no writes or publishing.
./scripts/release.sh all --apply  # Refresh tags and release changed committed sources.
./scripts/release.sh all --apply --publish-scripts  # Also publish the public installers.
./scripts/release.sh all --apply --publish-clients-to-ios
```

The command:

1. verifies every release worktree is clean, on `main`, and synchronized, then
   validates a disposable candidate package index with the runtime gate;
2. selects per-package versions, updates installer defaults, and locally commits
   the immutable installer-support snapshot before tagging. SDK Python, Cargo
   workspace and lockfile versions advance together;
3. creates local annotated tags needed by tag-derived builds;
4. builds, publishes, and verifies all artifacts from the local sibling
   worktrees in GAR;
5. atomically pushes each repository's prepared `main` and source tag only after
   GAR verification succeeds;
6. updates named blueprint dependency pins and records the release; and
7. with `--publish-scripts`, copies the tagged installers and uninstallers, including the
   Windows `.ps1` scripts, to
   `mn-website/public` and commits and pushes the website's `main` branch.

With `--publish-clients-to-ios`, either release command copies the published
`mn.wasm`, `mn-api.wasm` and `mn-client-support.wasm` into
`/Users/homer/Projects/otterdesk-ios-app/OtterDesk/Resources/Client` (the iOS
checkout beside the MirrorNeuron workspace). Set `MN_IOS_APP_DIR` to use a
different iOS checkout. All three GAR checksums and WebAssembly component
headers are verified before replacing any resource. This is a local copy; the
iOS checkout is neither committed nor pushed. The changed release also supports
refreshing the pinned client versions when there are no changed components.

The website checkout (override with `MN_WEBSITE_DIR`) must be on `main`, with
an `origin` remote and clean installer files when starting the release.

If artifact publishing fails, prepared commits and tags remain local and can be reused by a retry as long
as they still point at `HEAD`. A remote release tag is treated as immutable and
causes a new aggregate release attempt to stop.

## GAR layout

All release artifacts live in the `mirrorneuron-public-packages` project in
`us-central1`. GAR requires a repository per artifact format:

- `agent-skills`: standard Python repository for the indexed skills and the mn-sdk wheel. Public dependencies come directly from PyPI.
- `mirrorneuron-npm`: standard npm repository for the self-contained Web UI build. Public build dependencies come directly from npmjs.
- `mirrorneuron-runtime`: Docker repository for Core and Membrane images.
- `mirrorneuron-binaries`: generic packages: Wasm clients, `mn-web-ui-server`,
  mn-sdk binaries, `mn-motifs`, `mn-skills-wasm` and Membrane archives.

Prepare missing repositories and the local Python publishing environment once:

```bash
./scripts/setup_google_artifact_registry.sh \
  --project mirrorneuron-public-packages \
  --location us-central1 \
  --repository agent-skills \
  --npm-repository mirrorneuron-npm
```

This changes GAR/IAM state and installs the local publishing virtualenv, so it
is intentionally separate from routine validation.

## Release repositories

The aggregate tag is created in:

```text
mn-api
mn-cli
mn-web-ui
mn-deploy
mn-client-support
mn-docs
mn-motifs
mn-sdk
mn-skills
MirrorNeuron
Membrane
```

All must be clean and synchronized with `origin/main`. Commit and push source
changes before invoking the orchestrator. If an `otterdesk-blueprints` checkout
is present, finalization also requires it to be clean and synchronized.

## Component publishers

The aggregate release publishes the computer-use app, Python packages, Wasm
clients, Web UI, Membrane and Core. Run `scripts/publish/publish-component.sh --help` to list
the individual publishers and `scripts/publish/publish-component.sh clients --help` for an
example of the available options.

Use `scripts/publish/publish-component.sh otterdesk` for an independent desktop release and
`scripts/publish/publish-component.sh dmr` to restore the native runners pinned by the SDK.
Publishing environments, package indexes, and generated artifacts keep their
existing locations under `mn-deploy/`.

Each publisher also supports a dry run or focused backfill. For example:

```bash
./scripts/publish/publish-component.sh python \
  --python ./.venv-gar-publish/bin/python \
  --project mirrorneuron-public-packages \
  --no-prune

./scripts/publish/publish-component.sh web-ui --version v1.3.43

./scripts/publish/publish-component.sh core \
  --apply --version v1.3.43

./scripts/publish/publish-component.sh membrane \
  --apply --version v1.3.43 --skip-binary
```

The Python publisher verifies every locally built distribution filename after
upload. The Web UI publisher compares the local tarball integrity with GAR.
The runtime publishers verify the immutable version and `latest` image tags.
Aggregate retries verify every installer-required file and checksum of existing
generic packages, including all native platforms and every skill in the manifest.
Original generic build bytes stay under `dist/generic-releases/` until publication
finishes, so a partial upload can resume without rebuilding different bytes.

### Kept builds

Releases keep compiled third-party packages, so later releases skip that work. The
project's own crates are always compiled again. Kept builds are in:

- `dist/build-cache/`: macOS builds and the runtime checks.
- The Podman volume `mn-release-build`: Linux builds of the SDK and web UI server.
- Podman cache mounts and image layers: the Membrane and Core images.

A Rust upgrade starts new folders and removes the old ones. `podman image prune --all`
removes the Core layers, and the next release builds them again. To reclaim disk space
or force a full build when no release is running:

```bash
rm -rf dist/build-cache
podman volume rm mn-release-build
```

## Tags and GitHub workflows

Pushing the source tags can still trigger existing GitHub workflows. Those
workflows are independent side effects: `scripts/release.sh all` does not require
`gh`, inspect workflow status, download workflow artifacts, or verify packages
on PyPI or the public npm registry.

Do not move an already-pushed release tag. Fix the source, choose a new patch
version, and run the release again.

## Post-release pins

Installer defaults are committed locally before release tags are created, so tagged
installers and support snapshots describe the same package set. After GAR
verification and tag pushes, finalization updates exact requirements by package
name and GAR dependency records in the optional blueprint checkout. Blueprint
identity versions, external package pins, and compatibility ranges are preserved.
The confirmed destinations are appended to `released.md`. Prepared installer pins
are not pushed to `main` before their artifacts have passed verification.

## Automatic and independent versions

Omitting `--version` chooses one patch above the largest numeric release tag
across the release repositories, after fetching remote tags. If committed source
trees have not changed, the command exits without publishing. `released.md`
finalization changes do not trigger another release. `--plan` uses local tags
and committed source only; commit changes before relying on that preview.
An explicit `-v MAJOR.MINOR.PATCH` selects the aggregate release-set tag, not a
forced version for every Python distribution.
Preview selects `MN_PUBLISH_PYTHON`, the existing publishing environment
(`MN_GAR_PUBLISH_VENV` or `.venv-gar-publish` in `mn-deploy`), or `python3` on
PATH when that environment is absent. It only requires Python 3.12 with
`packaging` and `tomllib`; it never installs dependencies. Publishing still
requires Python 3.12 with build and Twine. A normal release prepares its
dedicated publishing environment with `uv` when needed.
An existing dedicated environment using another Python minor is recreated with
Python 3.12 before publishing dependencies are installed. `MN_PUBLISH_PYTHON`
remains an explicit selection and must already satisfy the publishing requirements.

Each package index entry records a source fingerprint. The SDK also declares
`source_paths` for its Rust workspace and sibling Membrane native sources. Changes to tracked
package inputs or shared repository build files increment that package's patch;
unchanged packages reuse their previous version when dependencies permit it.
The planner checks all indexed projects' runtime and optional dependencies,
including platform markers. It selects the lowest compatible final
`MAJOR.MINOR.PATCH` at or above each proposed version, promoting a dependency
when consumers require a newer version. For example, `>=1.3.58.dev83` selects
the final `1.3.58`, never a development version. Upper bounds, exact pins, and
exclusions remain authoritative; unsatisfiable requirements stop preparation
before any package index, static metadata, or installer/Compose pins are written.
Static versions advance automatically unless already manually increased. SDK
and SDK component wheels remain one version group: the runtime catalog derives component
defaults from the SDK version. Other Python packages advance independently.
Core, Membrane images, and Web UI currently retain the aggregate release tag.

The Python publisher rejects dirty or changed sources when a prepared source
fingerprint is present and checks the frozen index's declared dependencies
before building or replacing local artifacts. It verifies wheel metadata against
the index and rejects internal dependency conflicts, including optional blueprint capabilities, before
any upload. Binary installation selects the explicit SDK wheel, resolves and
caches its dependency wheels before replacement, then installs from that
wheelhouse and runs `pip check` before startup. Third-party dependencies are
resolved for the selected platform; the release inventory is not a complete
cross-platform dependency lock.
Python builds use temporary archives of clean committed repositories, retaining
shared build configuration and SDK component layout. Standalone projects in a
custom index are copied to temporary sources. Backend-generated `build/` and
`.egg-info` changes remain there and never dirty the release checkouts; temporary
sources are removed on success or failure.
Archive extraction requires a current Python 3.12+ with `tarfile.data_filter`.

After a failure, use the printed explicit version and `--resume-from` phase.
If only website publication fails, resume with `--resume-from publish-scripts`
using the same explicit version, `--apply`, and `--publish-scripts`.
If only the iOS copy fails, resume with `--resume-from publish-clients-to-ios`
using the same version, `--apply`, and `--publish-clients-to-ios`.
Do not use automatic version selection to retry a partially published release.
Resumes allow unpublished prepared commits and committed deployment tooling fixes
but reject changed installer, Compose, package-index, or release-snapshot inputs.
Artifact resumes require component sources to remain at the prepared tags.
An incompatible frozen package set cannot be repaired by resuming the Python
phase. Preserve its tags and immutable snapshot, then prepare a new aggregate
version with the corrected planner. For the failed `v1.3.58` set:

```bash
./scripts/release.sh all -v 1.3.59 --plan
./scripts/release.sh all -v 1.3.59 --apply
```

The SDK group selects `1.3.58`; other package versions remain independent.

Offline verification:

```bash
uv run --no-project --python 3.12 --with pytest --with pyyaml --with packaging python -m pytest tests/test_release_contract.py tests/test_gar_artifacts.py -q
uv run --no-project --python 3.12 --with pytest --with pyyaml --with packaging python -m pytest ../mn-system-tests/tests/integration/installer -q
```

Source fingerprints require `v2:` hashes ordered by file path. Older hashes are
unsupported; prepare a new release index when upgrading release tooling.
Historical release tags and support snapshots remain immutable.

## mirrorneuron-pc-use

The aggregate release publishes the native app before its Python skill. For an
independent app release from the checked source, use Python 3.12+ on macOS:

```bash
./scripts/publish/publish-component.sh computer-use
MN_NOTARY_KEYCHAIN_PROFILE=release ./scripts/publish/publish-component.sh computer-use --apply
```

The default targets are arm64 and x86_64; `--architectures arm64` selects one.
`--skills-dir` selects the owning checkout and `--output-dir` holds reusable ZIPs
and notarization receipts. The public generic repository must already exist with
`allUsers` Artifact Registry Reader access. No repository IAM is changed by this
command. New native source bytes create a new immutable GAR version; changing only
Python code reuses the app. Never delete an in-flight notarization directory while
Apple is processing it. A timeout is resumable with the same command/output path.

Customer installation happens only when adding a co-worker that declares the
computer-use dependency with `setup: on_install`. Ship the matching SDK, API/CLI
and blueprint contract together. The runtime package inventory keeps this skill
optional and does not run its native setup.

The publisher verifies anonymous downloads using Google's documented
[generic artifact REST download endpoint](https://docs.cloud.google.com/artifact-registry/docs/generic).
