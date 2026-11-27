#!/bin/sh
# Offline tests for compositor/bump-upstream.sh using local temporary git repos.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
SCRIPT="$ROOT/compositor/bump-upstream.sh"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-compositor-bump.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

fail() {
    printf 'compositor-bump: FAIL: %s\n' "$*" >&2
    exit 1
}

eq() {
    [ "$1" = "$2" ] || fail "$3 (got '$1', expected '$2')"
}

has() {
    printf '%s' "$1" | grep -qF -- "$2" || fail "$3 (missing '$2')"
}

[ -x "$SCRIPT" ] || fail "compositor/bump-upstream.sh is not executable"
out=$("$SCRIPT" --help)
has "$out" "--check" "help lists --check"
has "$out" "--verify-only" "help lists --verify-only"

# Build a minimal fake upstream repo with v0.57.2 and v0.58.0 tags.
UP="$TMP/upstream"
mkdir -p "$UP"
git -C "$UP" init -q -b main
git -C "$UP" config user.name "Test"
git -C "$UP" config user.email "test@example.invalid"
printf 'base\n' >"$UP/core.txt"
printf 'upstream-only\n' >"$UP/other.txt"
git -C "$UP" add .
git -C "$UP" commit -q -m "upstream base"
git -C "$UP" tag v0.57.2
UP_OLD=$(git -C "$UP" rev-parse HEAD)

printf 'upstream-58\n' >>"$UP/other.txt"
git -C "$UP" add other.txt
git -C "$UP" commit -q -m "upstream 0.58.0"
git -C "$UP" tag v0.58.0
UP_NEW=$(git -C "$UP" rev-parse HEAD)

# Fork repo cloned from upstream at v0.57.2 with 2 clean feature commits.
FORK="$TMP/hyprlerp"
git clone -q "$UP" "$FORK"
git -C "$FORK" remote rename origin upstream
git -C "$FORK" config user.name "Test"
git -C "$FORK" config user.email "test@example.invalid"
git -C "$FORK" checkout -q -b hyprlerp v0.57.2
printf 'lerp feature 1\n' >"$FORK/lerp1.txt"
git -C "$FORK" add lerp1.txt
git -C "$FORK" commit -q -m "lerp: feature 1"
printf 'lerp feature 2\n' >"$FORK/lerp2.txt"
git -C "$FORK" add lerp2.txt
git -C "$FORK" commit -q -m "lerp: feature 2"
FORK_OLD=$(git -C "$FORK" rev-parse HEAD)

LOCK="$TMP/hyprlerp.lock"
cat >"$LOCK" <<EOF
upstream_tag=v0.57.2
upstream_commit=$UP_OLD
fork_branch=hyprlerp
fork_commit=$FORK_OLD
EOF

# 1. --check reports pinned tag, commit count, and detects v0.58.0.
chk=$(HYPRLERP_DIR="$FORK" HYPRLERP_LOCK="$LOCK" "$SCRIPT" --check --no-fetch)
has "$chk" "pinned:   v0.57.2" "--check prints pinned tag"
has "$chk" "2 commit(s) ahead" "--check prints commits ahead"
has "$chk" "v0.58.0" "--check lists newer tag v0.58.0"

# 2. Dirty working tree is refused cleanly.
printf 'dirty\n' >"$FORK/untracked.tmp"
if HYPRLERP_DIR="$FORK" HYPRLERP_LOCK="$LOCK" "$SCRIPT" v0.58.0 --no-fetch --no-test >/dev/null 2>&1; then
    fail "dirty working tree should be rejected"
fi
rm -f "$FORK/untracked.tmp"

# 3. --dry-run prints plan without mutating branch or lockfile.
dry=$(HYPRLERP_DIR="$FORK" HYPRLERP_LOCK="$LOCK" "$SCRIPT" v0.58.0 --dry-run --no-fetch)
has "$dry" "dry-run: create branch hyprlerp-v0.58.0 from hyprlerp" "dry-run names stage branch"
has "$dry" "dry-run: git -C $FORK rebase --onto v0.58.0 $UP_OLD" "dry-run prints rebase command"
eq "$(git -C "$FORK" rev-parse --abbrev-ref HEAD)" "hyprlerp" "dry-run leaves branch unchanged"
has "$(cat "$LOCK")" "upstream_tag=v0.57.2" "dry-run leaves lockfile unchanged"

# 4. Real rebase (--no-test) creates hyprlerp-v0.58.0, preserves both commits, enables rerere, updates lockfile.
HYPRLERP_DIR="$FORK" HYPRLERP_LOCK="$LOCK" "$SCRIPT" v0.58.0 --no-fetch --no-test >/dev/null
eq "$(git -C "$FORK" rev-parse --abbrev-ref HEAD)" "hyprlerp-v0.58.0" "switched to staging branch"
eq "$(git -C "$FORK" rev-list --count v0.58.0..HEAD)" "2" "both fork commits replayed cleanly"
eq "$(git -C "$FORK" config --get rerere.enabled)" "true" "git rerere enabled"
[ -f "$FORK/lerp1.txt" ] && [ -f "$FORK/lerp2.txt" ] || fail "fork files preserved"
has "$(cat "$FORK/other.txt")" "upstream-58" "upstream change pulled in"

NEW_HEAD=$(git -C "$FORK" rev-parse HEAD)
# shellcheck source=/dev/null
. "$LOCK"
eq "$upstream_tag" "v0.58.0" "lockfile upstream_tag updated"
eq "$upstream_commit" "$UP_NEW" "lockfile upstream_commit updated"
eq "$fork_commit" "$NEW_HEAD" "lockfile fork_commit updated"
eq "$(git -C "$FORK" rev-parse hyprlerp)" "$FORK_OLD" "original hyprlerp branch untouched"

# 5. Conflict case leaves lockfile untouched and prints --verify-only guidance.
printf 'upstream-conflict\n' >"$UP/core.txt"
git -C "$UP" add core.txt
git -C "$UP" commit -q -m "upstream conflict 0.59.0"
git -C "$UP" tag v0.59.0

git -C "$FORK" checkout -q hyprlerp-v0.58.0
git -C "$FORK" branch -f hyprlerp HEAD
git -C "$FORK" checkout -q hyprlerp
printf 'fork-conflict\n' >"$FORK/core.txt"
git -C "$FORK" add core.txt
git -C "$FORK" commit -q -m "lerp: touch core.txt"
BEFORE_CONFLICT=$(cat "$LOCK")

conflict_err="$TMP/conflict.err"
if HYPRLERP_DIR="$FORK" HYPRLERP_LOCK="$LOCK" "$SCRIPT" v0.59.0 --no-test >/dev/null 2>"$conflict_err"; then
    fail "conflict rebase should exit non-zero"
fi
has "$(cat "$conflict_err")" "--verify-only" "conflict prints --verify-only recovery step"
eq "$(cat "$LOCK")" "$BEFORE_CONFLICT" "conflict leaves lockfile untouched"
git -C "$FORK" rebase --abort

echo "compositor-bump: ok"
