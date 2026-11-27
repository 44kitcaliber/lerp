#!/bin/sh
# Rebase the hyprlerp fork onto a newer tagged Hyprland release, verify it,
# and update compositor/hyprlerp.lock atomically.
#
#   compositor/bump-upstream.sh --check
#   compositor/bump-upstream.sh v0.58.0 [--dry-run] [--no-fetch] [--no-test] [--no-lock]
#   compositor/bump-upstream.sh v0.58.0 --verify-only [--no-test] [--no-lock]
#
# HYPRLERP_DIR      fork checkout (default: ../hyprlerp, fallback ~/git/lerp/hyprlerp)
# HYPRDECOR_DIR  optional hyprdecor checkout (default: ../hyprdecor)
# UPSTREAM_URL      upstream remote URL if missing (default: https://github.com/hyprwm/Hyprland.git)
set -eu

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=../lib/lerp-common.sh
. "$here/../lib/lerp-common.sh"
lock_file=${HYPRLERP_LOCK:-$here/hyprlerp.lock}
[ -f "$lock_file" ] || { printf 'bump-upstream: missing lockfile: %s\n' "$lock_file" >&2; exit 1; }
# shellcheck source=/dev/null
. "$lock_file"

src=$(lerp_find_hyprlerp "$here")
win_dir=${HYPRDECOR_DIR:-$here/../../hyprdecor}
upstream_url=${UPSTREAM_URL:-https://github.com/hyprwm/Hyprland.git}

usage() {
    cat <<'EOF'
Usage:
  compositor/bump-upstream.sh --check [--no-fetch]
  compositor/bump-upstream.sh <tag> [--dry-run] [--no-fetch] [--no-test] [--no-lock]
  compositor/bump-upstream.sh <tag> --verify-only [--no-test] [--no-lock]

Options:
  --check        Show current pin, fork commit count, and newer upstream v* tags
  --dry-run      Print the planned rebase and lockfile update without mutating anything
  --verify-only  Skip branch creation/rebase (use after resolving conflicts manually)
  --no-fetch     Do not fetch tags from the upstream remote
  --no-test      Skip CTest, hyprtester --regress, and hyprdecor unit checks
  --no-lock      Do not update compositor/hyprlerp.lock
  -h, --help     Show this help
EOF
}

die() {
    printf 'bump-upstream: %s\n' "$*" >&2
    exit 1
}

mode=bump
target_tag=''
dry_run=0
do_fetch=1
do_test=1
do_lock=1

while [ $# -gt 0 ]; do
    case "$1" in
        --check) mode=check ;;
        --verify-only) mode=verify ;;
        --dry-run|-n) dry_run=1 ;;
        --no-fetch) do_fetch=0 ;;
        --no-test) do_test=0 ;;
        --no-lock) do_lock=0 ;;
        -h|--help) usage; exit 0 ;;
        -*)
            printf 'bump-upstream: unknown option: %s\n' "$1" >&2
            usage >&2
            exit 2
            ;;
        *)
            [ -z "$target_tag" ] || die "unexpected extra argument: $1"
            target_tag=$1
            ;;
    esac
    shift
done

git -C "$src" rev-parse --is-inside-work-tree >/dev/null 2>&1 ||
    die "no git checkout at $src (set HYPRLERP_DIR)"

ensure_upstream_remote() {
    if ! git -C "$src" remote get-url upstream >/dev/null 2>&1; then
        [ "$dry_run" = 1 ] && {
            printf 'dry-run: git -C %s remote add upstream %s\n' "$src" "$upstream_url"
            return 0
        }
        git -C "$src" remote add upstream "$upstream_url"
    fi
    if [ "$do_fetch" = 1 ]; then
        if [ "$dry_run" = 1 ]; then
            printf 'dry-run: git -C %s fetch upstream --tags\n' "$src"
        else
            git -C "$src" fetch upstream --tags --quiet
        fi
    fi
}

update_lockfile() {
    new_tag=$1
    new_up=$2
    new_fork=$3
    tmp=$(mktemp "$(dirname -- "$lock_file")/.hyprlerp.lock.XXXXXX")
    cat >"$tmp" <<EOF
# The exact Hyprland build Lerp is tested against. compositor/build.sh reads this.
upstream_tag=$new_tag
upstream_commit=$new_up
fork_branch=$fork_branch
fork_commit=$new_fork
EOF
    mv -f "$tmp" "$lock_file"
}

run_verification() {
    build_dir="$src/build-lerp-test"
    printf '==> building hyprland_gtests in %s\n' "$build_dir"
    cmake -S "$src" -B "$build_dir" -G Ninja -DCMAKE_BUILD_TYPE=Debug
    cmake --build "$build_dir" --target hyprland_gtests -j"$(nproc)"
    ctest --test-dir "$build_dir" --output-on-failure

    if [ -x "$here/test.sh" ]; then
        printf '==> running compositor/test.sh --regress\n'
        HYPRLERP_DIR="$src" sh "$here/test.sh" --regress
    fi

    if [ -f "$win_dir/tests/run.sh" ]; then
        printf '==> running hyprdecor unit tests\n'
        (cd "$win_dir" && bash tests/run.sh)
    fi
}

if [ "$mode" = check ]; then
    ensure_upstream_remote
    base_ref=$upstream_commit
    git -C "$src" cat-file -e "$base_ref^{commit}" 2>/dev/null || base_ref=$upstream_tag
    fork_ref=$fork_branch
    git -C "$src" rev-parse --verify "$fork_ref" >/dev/null 2>&1 || fork_ref=HEAD
    ahead=$(git -C "$src" rev-list --count "${base_ref}..${fork_ref}" 2>/dev/null || echo '?')
    printf 'lockfile: %s\n' "$lock_file"
    printf 'pinned:   %s (%s)\n' "$upstream_tag" "$upstream_commit"
    printf 'fork:     %s (%s, %s commit(s) ahead)\n' "$fork_branch" "$fork_commit" "$ahead"
    newer=$(git -C "$src" tag -l 'v*' --sort=-v:refname | awk -v cur="$upstream_tag" '
        $0 == cur { exit }
        { print }
    ')
    if [ -n "$newer" ]; then
        printf 'newer tags:\n'
        printf '%s\n' "$newer" | head -n 10 | sed 's/^/  /'
    else
        printf 'newer tags: none (up to date with %s)\n' "$upstream_tag"
    fi
    exit 0
fi

[ -n "$target_tag" ] || { usage >&2; exit 2; }
case "$target_tag" in
    *[!A-Za-z0-9._+-]*|''|-*) die "invalid tag name: $target_tag" ;;
esac

if [ "$mode" = bump ]; then
    if [ -n "$(git -C "$src" status --porcelain)" ]; then
        die "working tree at $src is dirty; commit or stash changes before rebasing"
    fi
    ensure_upstream_remote
    target_commit=$(git -C "$src" rev-parse --verify "$target_tag^{commit}" 2>/dev/null) ||
        die "tag '$target_tag' not found in $src"
    base_commit=$(git -C "$src" rev-parse --verify "$upstream_commit^{commit}" 2>/dev/null ||
        git -C "$src" rev-parse --verify "$upstream_tag^{commit}" 2>/dev/null) ||
        die "pinned upstream base ($upstream_tag / $upstream_commit) not found in $src"

    stage_branch="${fork_branch}-${target_tag}"
    if [ "$dry_run" = 1 ]; then
        printf 'dry-run: enable git rerere in %s\n' "$src"
        printf 'dry-run: create branch %s from %s\n' "$stage_branch" "$fork_branch"
        printf 'dry-run: git -C %s rebase --onto %s %s\n' "$src" "$target_tag" "$base_commit"
        [ "$do_test" = 1 ] && printf 'dry-run: run hyprland_gtests, compositor/test.sh --regress, hyprdecor tests\n'
        [ "$do_lock" = 1 ] && printf 'dry-run: update %s -> upstream_tag=%s upstream_commit=%s\n' "$lock_file" "$target_tag" "$target_commit"
        exit 0
    fi

    git -C "$src" config rerere.enabled true
    if git -C "$src" show-ref --verify --quiet "refs/heads/$stage_branch"; then
        die "branch '$stage_branch' already exists; delete it or resume with --verify-only"
    fi
    git -C "$src" checkout -b "$stage_branch" "$fork_branch"

    if ! git -C "$src" rebase --onto "$target_tag" "$base_commit"; then
        cat >&2 <<EOF

bump-upstream: rebase paused with conflicts on branch '$stage_branch'.
Next steps:
  1. Resolve conflicts in $src (check: git -C "$src" status)
  2. git -C "$src" add <files> && git -C "$src" rebase --continue
  3. Re-run verification and lockfile update:
     HYPRLERP_DIR="$src" $0 $target_tag --verify-only

Your original '$fork_branch' branch and $lock_file are untouched.
EOF
        exit 1
    fi
else
    target_commit=$(git -C "$src" rev-parse --verify "$target_tag^{commit}" 2>/dev/null) ||
        die "tag '$target_tag' not found in $src"
    if [ -d "$(git -C "$src" rev-parse --git-path rebase-merge)" ] \
        || [ -d "$(git -C "$src" rev-parse --git-path rebase-apply)" ]; then
        die "rebase is still in progress in $src; finish git rebase --continue first"
    fi
fi

if [ "$do_test" = 1 ]; then
    run_verification
fi

new_head=$(git -C "$src" rev-parse HEAD)
if [ "$do_lock" = 1 ] && [ "$dry_run" = 0 ]; then
    update_lockfile "$target_tag" "$target_commit" "$new_head"
    printf 'updated %s (upstream=%s fork=%s)\n' "$lock_file" "$target_tag" "$new_head"
fi

cat <<EOF

bump-upstream: ready on $(git -C "$src" rev-parse --abbrev-ref HEAD) ($new_head).
Next steps when satisfied:
  1. Test interactively in a nested session: compositor/run-nested.sh
  2. Advance '$fork_branch': git -C "$src" branch -f $fork_branch HEAD && git -C "$src" checkout $fork_branch
  3. Install into private prefix: compositor/build.sh
  4. Rebuild hyprdecor against the new headers: $win_dir/build.sh
EOF
