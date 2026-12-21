# Contributing

## Automatic pre-push checks

From this repository root, install [uv](https://docs.astral.sh/uv/getting-started/installation/), then run:

```bash
uv tool install 'pre-commit==4.5.1'
uv tool update-shell
```

Restart the shell if needed so the uv tool directory is on `PATH`, then run:

```bash
pre-commit validate-config
pre-commit install --hook-type pre-push --install-hooks
```

This installs the pinned pre-commit runner as a persistent tool and isolated checker dependencies,
and activates `.git/hooks/pre-push` for this checkout. Repeat after a fresh clone.
Git does not activate hooks automatically from tracked files. Existing Git hooks
are preserved by pre-commit's migration mode. No global Git settings are changed.
If a previously installed hook reports `pre-commit` not found, its temporary
`uvx` environment may have been removed. Install the tool and reinstall the hook
using the commands above, then retry the push.

Each push checks files changed by the outgoing commits, including new branches.
Deletions need no checks. Checks inspect the working tree; commit or stash pending
edits first so the checked content matches what you push. A failure blocks the
push and prints the problem; checks do not auto-format source files.
Generated protobuf bindings and immutable `install_support/` snapshots are excluded.

Run the same checks manually against every tracked file:

```bash
uvx --from pre-commit==4.5.1 pre-commit run --hook-stage pre-push --all-files
```

Tools are pinned in `.pre-commit-config.yaml`. Python uses Ruff lint (including
syntax errors) and format checks. Shell uses Bash syntax, ShellCheck, and shfmt
(two-space indentation). JSON, YAML, and TOML are parsed; Prettier checks document,
web, and data formatting. Existing per-package Ruff configuration remains active.
First use requires network access to populate tool caches. Existing style debt
may fail checks; fix and commit the reported files before pushing.

To remove this checkout’s hook, run `uvx --from pre-commit==4.5.1 pre-commit uninstall --hook-type pre-push`.

The obsolete `--skills-repo` option is rejected because skills are resolved from package dependencies; it no longer silently accepts an ineffective override.
