@AGENTS.md

<!-- Rules for every coding agent go in AGENTS.md. Keep only Claude Code rules here. -->

## Claude Code

- Use plan mode before changing `install.sh`, `uninstall.sh` or a publisher.
- Do not run an installer, uninstaller, publisher or `git_commit_push_all.sh` to check
  your work. Use `bash -n` and the offline tests.
- `install.sh` is several thousand lines. Search for the function, then read around it.
- Exclude `install_support/` from searches and bulk edits. It holds frozen releases.
