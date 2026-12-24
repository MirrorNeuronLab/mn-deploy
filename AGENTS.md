# AGENTS.md

Instructions for coding agents working in this repository. These instructions
apply only to `mn-deploy`.

## Start Here

Read the complete target script, its support files and its regression tests before
editing, plus the sections of `SPEC.md` and `README.md` that cover it. Check `git status`; installer
work is high impact, so preserve unrelated changes and avoid unrequested live
installation or cleanup.

## Repository Map

- `install.sh`: standalone end-user installer for released artifacts.
- `install.ps1`, `uninstall.ps1`: Windows. The runtime part runs `install.sh` inside
  Podman's WSL2 machine. Run `tests/windows/run.ps1` on Windows after a change.
- `install_dev.sh`: local and GitHub source installations.
- `scripts/dev/prepare-dev-toolchain.sh`: developer WASI toolchain setup.
- `uninstall.sh`: runtime and installed-component removal.
- `scripts/prepare_dev.sh` prepares the development host tools.
- `scripts/dev/prepare-test-cluster.sh` is a cluster test helper.
- `docker-compose.yml`: current runtime service template.
- `install_support/<version>/`: immutable release snapshots consumed by
  versioned/URL installs.
- `package-index/python-packages.toml`: published Python package inventory.
- `scripts/save_install_support.sh`: creates versioned support snapshots.
- `scripts/setup_google_artifact_registry.sh`: provisions GAR repositories and
  the publishing environment.
- `scripts/release.sh` provides `all` (full release), `changed` (update-only release,
  `--plan` then `--apply`) and `check-runtime`. Additional supporting tools live
  in subfolders: `publish/` (one publisher per kind plus
  `publish-component.sh`), `release/` (shared shell libraries and
  `client-artifacts.sh`), `lib/` (Python release helpers) and `dev/` (developer
  and operations tools).
- `scripts/publish/publish-component.sh` selects a GAR publisher under `scripts/publish/`.
- `scripts/release/client-artifacts.sh` builds clients and handles release tags and ZIPs.
- The Core, Membrane and Otterdesk publishers share command execution and
  registry operations in `scripts/release/`. Core and Membrane also share
  multi-architecture build support there.
- `tests/`: offline regression tests for installers, release tools, and runtime containers.
- `tests/shell/` exercises install detection and workspace Git synchronization.

## Installer Rules

- Preserve the three install modes and their boundaries: release/package
  (`binary`), repository (`github`), and sibling checkout (`local`).
- Keep non-interactive defaults deterministic. `--interactive` is the explicit
  prompt-driven path; automation must not unexpectedly block for input.
- Treat component versions, package index entries, Compose templates, and
  `install_support/<version>` as one release contract.
- Do not silently edit an existing historical support snapshot. Create a new
  versioned snapshot for new release behavior.
- Keep state under `MN_HOME`/the documented installed roots. Normalize and
  validate paths before writes or deletion; never broaden cleanup globs.
- Installer and uninstaller operations must be idempotent enough to retry after
  partial failure and must print an actionable next step.
- Never echo credentials or repository/package tokens. Quote shell variables
  and use strict mode in new Bash entrypoints.
- Keep macOS/Linux differences explicit. Do not assume GNU-only flags when a
  script is intended to run on macOS.
- Do not run install, uninstall, publish, registry setup, Redis cleanup, or
  cluster mutation as a routine verification step.

## Native Job-Data Ownership

- Core runs in Docker as `root`, while Spark's native SDK runs as the host
  runtime user. Ensure Core-created job-data directories are group-writable by
  that host user; do not leave them as `root:root` and inaccessible to native
  response services.
- Scope any ownership or permission repair strictly to the managed job-data
  tree. Preserve least-privilege access rather than making runtime data
  world-writable.

## Cross-Host Repository Sync

- Do not `rsync`, `scp`, or otherwise copy tracked source files into a second
  checkout when the same changes will later arrive there through Git. Commit
  and push from one checkout, then use `git pull --ff-only` on the other host.
- If temporary cross-host source copying is required for testing, reconcile it
  before the next bulk pull. Fetch first and treat local edits as duplicates
  only when the complete tracked working tree matches the fetched remote tip
  and there are no untracked files.
- Preserve a recovery stash before reconciling proven duplicates, fast-forward,
  verify the stash tree equals the new `HEAD`, and only then remove the stash.
  Never use `git reset --hard`, `git checkout --`, or an equivalent destructive
  shortcut for unmatched work.
- A dirty checkout that differs from the fetched remote must stop with an
  actionable instruction to commit, stash, or resolve the work. Automation
  must not guess which side is newer.

`git_commit_push_all.sh` commits and pushes every pending change in every sibling
repository. Run it only when the user asks for it.

## CLI Output Standards

- Default output is concise and action oriented; verbose diagnostics stay
  behind `-v`/`--verbose` where supported.
- Use the established vocabulary: `==>` progress, `✓` success, `warning:` for
  recoverable conditions, `error:` for failures, and `Next:` for follow-up.
- Honor `NO_COLOR`; output must remain meaningful without color.
- Avoid ASCII art, boxes, emojis, inconsistent tokens, and spinners in piped
  output.
- UI-only edits must not change installer behavior or contracts.

## Verification

At minimum, syntax-check every touched shell script:

```bash
bash -n install.sh
bash -n uninstall.sh
find . -path './.git' -prune -o -name '*.sh' -print0 | xargs -0 -n1 bash -n
```

For behavioral changes, run the offline tests with Python 3.12 and pytest, then the
installer contract tests from `../mn-system-tests`:

```bash
python -m pytest tests -q
for script in tests/shell/*.sh; do bash "$script" || echo "FAILED $script"; done
(cd ../mn-system-tests && .venv/bin/mn_test --suite installer)
```

Use an isolated temporary `MN_HOME` only when a real smoke test is explicitly
authorized, and report any platform/mode not exercised.

## Issue-Fixing Policy

- Fix the root cause in the installer/release contract unless the user asks for
  a temporary workaround.
- Avoid fallback paths or compatibility shims that hide a broken primary mode.
- Keep intentional legacy behavior narrow, documented, and regression-tested.
