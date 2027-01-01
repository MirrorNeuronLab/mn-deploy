#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/mn-deploy-git-sync.XXXXXX")"
WORKSPACE="$TEST_ROOT/workspace"
REMOTE="$TEST_ROOT/origin.git"
SEED="$TEST_ROOT/seed"
PUBLISHER="$TEST_ROOT/publisher"
TARGET="$WORKSPACE/project"
HELPER_DIR="$WORKSPACE/mn-deploy"
OUTPUT="$TEST_ROOT/helper-output.log"

cleanup() {
  rm -rf -- "$TEST_ROOT"
}
trap cleanup EXIT

git init --bare "$REMOTE" >/dev/null
git init "$SEED" >/dev/null
git -C "$SEED" config user.name "mn-deploy test"
git -C "$SEED" config user.email "mn-deploy-test@example.invalid"
git -C "$SEED" branch -M main
printf '%s\n' "base" >"$SEED/value.txt"
git -C "$SEED" add value.txt
git -C "$SEED" commit -m "base" >/dev/null
git -C "$SEED" remote add origin "$REMOTE"
git -C "$SEED" push -u origin main >/dev/null
git --git-dir="$REMOTE" symbolic-ref HEAD refs/heads/main

mkdir -p "$WORKSPACE" "$HELPER_DIR"
cp "$REPO_DIR/git_commit_push_all.sh" "$HELPER_DIR/git_commit_push_all.sh"
mkdir -p "$HELPER_DIR/scripts/dev"
cp "$REPO_DIR/scripts/dev/format-pending-changes.py" "$HELPER_DIR/scripts/dev/"
git clone "$REMOTE" "$TARGET" >/dev/null
git -C "$TARGET" config user.name "mn-deploy test"
git -C "$TARGET" config user.email "mn-deploy-test@example.invalid"
git clone "$REMOTE" "$PUBLISHER" >/dev/null
git -C "$PUBLISHER" config user.name "mn-deploy test"
git -C "$PUBLISHER" config user.email "mn-deploy-test@example.invalid"

# Tags added after a clone can point to commits the clone already has. An
# ordinary branch fetch does not guarantee that those tags are downloaded.
git -C "$PUBLISHER" tag sync-test-tag
git -C "$PUBLISHER" push origin refs/tags/sync-test-tag >/dev/null
test -z "$(git -C "$TARGET" tag --list sync-test-tag)"

"$HELPER_DIR/git_commit_push_all.sh" >"$OUTPUT" 2>&1

test "$(git -C "$TARGET" rev-parse refs/tags/sync-test-tag)" = \
  "$(git -C "$PUBLISHER" rev-parse refs/tags/sync-test-tag)"
grep -q "Fetching latest changes and tags" "$OUTPUT"

# A missing branch and an inaccessible remote need different instructions.
git -C "$TARGET" switch -c local-only >/dev/null
if "$HELPER_DIR/git_commit_push_all.sh" >"$OUTPUT" 2>&1; then
  echo "expected an unpublished branch to fail" >&2
  exit 1
fi
grep -q 'local-only does not exist on origin' "$OUTPUT"
git -C "$TARGET" switch main >/dev/null
git -C "$TARGET" remote set-url origin "$TEST_ROOT/missing.git"
if "$HELPER_DIR/git_commit_push_all.sh" >"$OUTPUT" 2>&1; then
  echo "expected an inaccessible remote to fail" >&2
  exit 1
fi
grep -q 'could not check origin for main' "$OUTPUT"
if grep -q 'does not exist on origin (local-only branch)' "$OUTPUT"; then
  echo "remote failure was incorrectly reported as a missing branch" >&2
  exit 1
fi
git -C "$TARGET" remote set-url origin "$REMOTE"

printf '%s\n' "published duplicate" >"$PUBLISHER/value.txt"
git -C "$PUBLISHER" add value.txt
git -C "$PUBLISHER" commit -m "published duplicate" >/dev/null
git -C "$PUBLISHER" push origin main >/dev/null
printf '%s\n' "published duplicate" >"$TARGET/value.txt"

"$HELPER_DIR/git_commit_push_all.sh" >"$OUTPUT" 2>&1

test "$(git -C "$TARGET" rev-parse HEAD)" = \
  "$(git -C "$TARGET" rev-parse origin/main)"
test -z "$(git -C "$TARGET" status --porcelain)"
test -z "$(git -C "$TARGET" stash list)"
grep -q "Duplicate local changes reconciled" "$OUTPUT"

# A clean working tree can still contain unpublished commits. Publish them
# without creating another commit or rewriting either side's history.
printf '%s\n' "committed locally" >"$TARGET/value.txt"
git -C "$TARGET" add value.txt
git -C "$TARGET" commit -m "committed locally" >/dev/null
LOCAL_COMMIT="$(git -C "$TARGET" rev-parse HEAD)"
test "$LOCAL_COMMIT" != "$(git --git-dir="$REMOTE" rev-parse main)"

"$HELPER_DIR/git_commit_push_all.sh" >"$OUTPUT" 2>&1

test "$(git --git-dir="$REMOTE" rev-parse main)" = "$LOCAL_COMMIT"
test "$(git -C "$TARGET" rev-parse HEAD)" = "$LOCAL_COMMIT"
test -z "$(git -C "$TARGET" status --porcelain)"
grep -q "Pushing to origin/main" "$OUTPUT"

# Repeating a completed sync is a no-op, and new dirty work still gets saved.
"$HELPER_DIR/git_commit_push_all.sh" >"$OUTPUT" 2>&1
test "$(git --git-dir="$REMOTE" rev-parse main)" = "$LOCAL_COMMIT"
grep -q "Already synchronized with origin/main" "$OUTPUT"
printf '%s\n' "new local work" >"$TARGET/value.txt"
"$HELPER_DIR/git_commit_push_all.sh" -m "new local work" >"$OUTPUT" 2>&1
test "$(git --git-dir="$REMOTE" rev-parse main)" = "$(git -C "$TARGET" rev-parse HEAD)"
test "$(git -C "$TARGET" log -1 --format=%s)" = "new local work"
test -z "$(git -C "$TARGET" status --porcelain)"

# Formatting is opt-in and runs before the formatted content is committed.
# Stub only the tool runner; all Git synchronization uses isolated real repos.
mkdir -p "$TEST_ROOT/bin"
cat >"$TEST_ROOT/bin/uvx" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
test "$1" = "--from"
test "$2" = "pre-commit==4.5.1"
test "$3" = "python"
test -f "$4"
test "${4##*/}" = "format-pending-changes.py"
test "$5" = "refs/remotes/origin/main"
shift 5
printf '%s\n' "$*" >>"$UVX_LOG"
if [ "${FORMAT_SHOULD_FAIL:-N}" = "Y" ]; then
  echo "formatter failed" >&2
  exit 1
fi
for formatter in "$@"; do
  case "$formatter" in
  prettier) printf '%s\n' '# Formatted' >README.md ;;
  ruff-check) ;;
  ruff-format) printf '%s\n' 'value = 1' >sample.py ;;
  *) exit 2 ;;
  esac
done
SH
chmod +x "$TEST_ROOT/bin/uvx"
export UVX_LOG="$TEST_ROOT/uvx.log"
export PATH="$TEST_ROOT/bin:$PATH"

printf '%s\n' '#   Unformatted' >"$TARGET/README.md"
printf '%s\n' 'value=1' >"$TARGET/sample.py"
if "$HELPER_DIR/git_commit_push_all.sh" --prettier >"$OUTPUT" 2>&1; then
  echo "expected the removed --prettier option to fail" >&2
  exit 1
fi
grep -q 'invalid option --prettier' "$OUTPUT"
"$HELPER_DIR/git_commit_push_all.sh" -m "without formatter" >"$OUTPUT" 2>&1
test ! -f "$UVX_LOG"
test "$(cat "$TARGET/README.md")" = '#   Unformatted'

printf '%s\n' '#    Pending format' >"$TARGET/README.md"
"$HELPER_DIR/git_commit_push_all.sh" --markdown-prettier -m "formatted work" >"$OUTPUT" 2>&1
test "$(tail -n 1 "$UVX_LOG")" = 'prettier'
test "$(cat "$TARGET/sample.py")" = 'value=1'
test "$(cat "$TARGET/README.md")" = '# Formatted'
test "$(git -C "$TARGET" log -1 --format=%s)" = "formatted work"
test "$(git --git-dir="$REMOTE" show main:README.md)" = '# Formatted'
test -z "$(git -C "$TARGET" status --porcelain)"

printf '%s\n' '#   Pending Markdown' >"$TARGET/README.md"
printf '%s\n' 'value  =  1' >"$TARGET/sample.py"
"$HELPER_DIR/git_commit_push_all.sh" --ruff-format >"$OUTPUT" 2>&1
test "$(tail -n 1 "$UVX_LOG")" = 'ruff-check ruff-format'
test "$(git --git-dir="$REMOTE" show main:sample.py)" = 'value = 1'
test "$(git --git-dir="$REMOTE" show main:README.md)" = '#   Pending Markdown'

printf '%s\n' '#    Combined' >"$TARGET/README.md"
printf '%s\n' 'value =1' >"$TARGET/sample.py"
"$HELPER_DIR/git_commit_push_all.sh" --markdown-prettier --ruff-format >"$OUTPUT" 2>&1
test "$(tail -n 1 "$UVX_LOG")" = 'prettier ruff-check ruff-format'
test "$(git --git-dir="$REMOTE" show main:README.md)" = '# Formatted'
test "$(git --git-dir="$REMOTE" show main:sample.py)" = 'value = 1'

# A formatting failure must leave both histories and the dirty work untouched.
printf '%s\n' 'broken formatting' >"$TARGET/README.md"
LOCAL_COMMIT="$(git -C "$TARGET" rev-parse HEAD)"
REMOTE_COMMIT="$(git --git-dir="$REMOTE" rev-parse main)"
if FORMAT_SHOULD_FAIL=Y "$HELPER_DIR/git_commit_push_all.sh" -m "must not commit" --ruff-format >"$OUTPUT" 2>&1; then
  echo "expected formatting failure to stop before commit/push" >&2
  exit 1
fi
grep -q "formatter failed" "$OUTPUT"
test "$(git -C "$TARGET" rev-parse HEAD)" = "$LOCAL_COMMIT"
test "$(git --git-dir="$REMOTE" rev-parse main)" = "$REMOTE_COMMIT"
test "$(cat "$TARGET/README.md")" = 'broken formatting'
printf '%s\n' '# Formatted' >"$TARGET/README.md"

# Formatting also runs for unpublished commits in an otherwise clean worktree.
printf '%s\n' '#   Committed format' >"$TARGET/README.md"
git -C "$TARGET" add README.md
git -C "$TARGET" commit -m "unpublished formatting" >/dev/null
"$HELPER_DIR/git_commit_push_all.sh" -m "format local commit" --markdown-prettier >"$OUTPUT" 2>&1
test "$(git --git-dir="$REMOTE" show main:README.md)" = '# Formatted'
test "$(git -C "$TARGET" log -1 --format=%s)" = "format local commit"
test -z "$(git -C "$TARGET" status --porcelain)"

git -C "$PUBLISHER" fetch origin >/dev/null
git -C "$PUBLISHER" merge --ff-only origin/main >/dev/null
printf '%s\n' "new remote value" >"$PUBLISHER/value.txt"
git -C "$PUBLISHER" add value.txt
git -C "$PUBLISHER" commit -m "new remote value" >/dev/null
git -C "$PUBLISHER" push origin main >/dev/null
printf '%s\n' "unique local value" >"$TARGET/value.txt"

if "$HELPER_DIR/git_commit_push_all.sh" >"$OUTPUT" 2>&1; then
  echo "expected unique dirty worktree reconciliation to fail" >&2
  exit 1
fi

grep -q "local changes differ from origin/main" "$OUTPUT"
test "$(sed -n '1p' "$TARGET/value.txt")" = "unique local value"
test -n "$(git -C "$TARGET" status --porcelain)"

# Committing that unmatched work leaves a clean but divergent branch. Neither
# local nor remote commits may be discarded or force-pushed by the helper.
git -C "$TARGET" add value.txt
git -C "$TARGET" commit -m "unique local work" >/dev/null
LOCAL_COMMIT="$(git -C "$TARGET" rev-parse HEAD)"
REMOTE_COMMIT="$(git --git-dir="$REMOTE" rev-parse main)"
if "$HELPER_DIR/git_commit_push_all.sh" >"$OUTPUT" 2>&1; then
  echo "expected clean divergent branch reconciliation to fail" >&2
  exit 1
fi
test "$(git -C "$TARGET" rev-parse HEAD)" = "$LOCAL_COMMIT"
test "$(git --git-dir="$REMOTE" rev-parse main)" = "$REMOTE_COMMIT"
test -z "$(git -C "$TARGET" status --porcelain)"

# Exercise an archive whose old main still points to the Python tip.
CLIENTS="$TEST_ROOT/clients"
HELPER="$CLIENTS/mn-deploy/git_commit_push_all.sh"
NATIVE="$CLIENTS/mn-client-support"
ARCHIVE="$CLIENTS/mn-surface_old"
mkdir -p "$CLIENTS/mn-deploy"
cp "$REPO_DIR/git_commit_push_all.sh" "$HELPER"
git -C "$SEED" push origin HEAD:refs/heads/python-legacy >/dev/null
git clone "$SEED" "$ARCHIVE" >/dev/null
git -C "$ARCHIVE" remote set-url origin "$REMOTE"
git clone "$REMOTE" "$NATIVE" >/dev/null
git -C "$NATIVE" remote remove origin
for client in "$NATIVE" "$ARCHIVE"; do
  git -C "$client" config user.name "mn-deploy test"
  git -C "$client" config user.email "mn-deploy-test@example.invalid"
done
printf '[package]\nname = "mn-client-support"\n' >"$NATIVE/Cargo.toml"
printf 'legacy\n' >"$ARCHIVE/client.py"
"$HELPER" -m "test client migration" >"$OUTPUT" 2>&1
test "$(git -C "$NATIVE" remote get-url origin)" = "$REMOTE"
test "$(git -C "$ARCHIVE" branch --show-current)" = python-legacy
test "$(git -C "$ARCHIVE" rev-parse --abbrev-ref '@{u}')" = origin/python-legacy
test "$(git -C "$NATIVE" rev-parse HEAD)" = "$(git --git-dir="$REMOTE" rev-parse main)"
test "$(git -C "$ARCHIVE" rev-parse HEAD)" = "$(git --git-dir="$REMOTE" rev-parse python-legacy)"
git --git-dir="$REMOTE" cat-file -e main:Cargo.toml
git --git-dir="$REMOTE" cat-file -e python-legacy:client.py
if git --git-dir="$REMOTE" cat-file -e main:client.py 2>/dev/null ||
  git --git-dir="$REMOTE" cat-file -e python-legacy:Cargo.toml 2>/dev/null; then
  echo "client source was published to the wrong branch" >&2
  exit 1
fi

git -C "$ARCHIVE" switch main >/dev/null
printf 'unpublished\n' >"$ARCHIVE/unique.py"
if "$HELPER" >"$OUTPUT" 2>&1; then
  echo "expected an ambiguous archived checkout to stop" >&2
  exit 1
fi
grep -q 'Reconcile the archived checkout with origin/python-legacy' "$OUTPUT"
test -f "$ARCHIVE/unique.py"
test "$(git -C "$NATIVE" rev-parse HEAD)" = "$(git --git-dir="$REMOTE" rev-parse main)"

echo "git_commit_push_all synchronization tests passed"
