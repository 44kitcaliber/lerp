#!/bin/sh
# Offline test for bin/lerp-update and the window plugin:
#
#   sh tests/update-plugin-rollback.test.sh
#
# A failed post-update window-plugin rebuild must not leave the checkout at the
# new revision with a broken plugin. The updater restores the previous
# hyprdecor.so/built-for, resets the checkout to the pre-update HEAD and
# reinstalls, then exits non-zero. --check stays inert.
#
# Everything runs in a temporary HOME/XDG tree with a fake `git` and fake
# install/build scripts. No network, no sudo, no real installer, no ~/.config.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-update-plugin.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

PASS=0
FAIL=0

ok() {
    PASS=$((PASS + 1))
    printf 'ok %d - %s\n' "$PASS" "$1"
}

not_ok() {
    FAIL=$((FAIL + 1))
    printf 'not ok %d - %s\n' "$((PASS + FAIL))" "$1"
    if [ "$#" -gt 1 ] && [ -f "$2" ]; then
        sed 's/^/    /' "$2" >&2
    fi
}

check_contains() { # description needle [file]
    t_desc=$1
    t_needle=$2
    t_file=${3:-$OUT}
    if grep -Fq -- "$t_needle" "$t_file"; then
        ok "$t_desc"
    else
        not_ok "$t_desc (missing: $t_needle)" "$t_file"
    fi
}

check_absent() { # description needle [file]
    t_desc=$1
    t_needle=$2
    t_file=${3:-$OUT}
    if grep -Fq -- "$t_needle" "$t_file"; then
        not_ok "$t_desc (found: $t_needle)" "$t_file"
    else
        ok "$t_desc"
    fi
}

check_file() { # description path expected
    if [ "$(cat "$2" 2>/dev/null || true)" = "$3" ]; then
        ok "$1"
    else
        not_ok "$1 (got: $(cat "$2" 2>/dev/null || true))"
    fi
}

# ── isolated HOME/XDG and a fake git ────────────────────────────────────────

export HOME="$TMP/home"
export XDG_CONFIG_HOME="$TMP/config"
export XDG_DATA_HOME="$TMP/data"
export XDG_STATE_HOME="$TMP/state"
export XDG_BIN_HOME="$TMP/bin"
export XDG_CACHE_HOME="$TMP/cache"
export XDG_RUNTIME_DIR="$TMP/run"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" \
    "$XDG_BIN_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
unset LERP_RICE_ROOT 2>/dev/null || true
unset HYPRLAND_INSTANCE_SIGNATURE 2>/dev/null || true
unset LERP_TEST_BAD_REV 2>/dev/null || true

OUT="$TMP/output"
CALLS="$TMP/calls.log"
: > "$CALLS"
export LERP_TEST_CALLS="$CALLS"

SHIMS="$TMP/shims"
mkdir -p "$SHIMS"
cat > "$SHIMS/git" <<'SHIM'
#!/bin/sh
set -eu
printf 'git %s\n' "$*" >> "${LERP_TEST_CALLS:-/dev/null}"
root=""
while [ "${1:-}" = "-C" ]; do
    root=$2
    shift 2
done
cmd=${1:-}
shift || true
state=${LERP_FAKE_GIT_STATE:?}
case "$cmd" in
    rev-parse)
        case "${1:-}" in
            --git-dir) exit 0 ;;
            --show-toplevel) printf '%s\n' "${root:-$PWD}"; exit 0 ;;
            --abbrev-ref) printf 'origin/main\n'; exit 0 ;;
            --verify) cat "$state/remote-head"; exit 0 ;;
            HEAD) cat "$state/head"; exit 0 ;;
            *) exit 1 ;;
        esac
        ;;
    symbolic-ref) printf 'main\n'; exit 0 ;;
    remote) printf 'origin\n'; exit 0 ;;
    fetch) exit 0 ;;
    pull)
        cat "$state/remote-head" > "$state/head"
        cat "$state/head" > "${LERP_FAKE_REVISION:?}"
        exit 0
        ;;
    reset)
        sha=${2:?}
        printf '%s\n' "$sha" > "$state/head"
        printf '%s\n' "$sha" > "${LERP_FAKE_REVISION:?}"
        exit 0
        ;;
    status)
        if [ "${LERP_FAKE_DIRTY:-0}" = 1 ]; then
            printf ' M tracked-file\n'
        fi
        exit 0
        ;;
    cat-file) exit 0 ;;
    *) exit 0 ;;
esac
SHIM
chmod 755 "$SHIMS/git"
PATH="$SHIMS:$PATH"
export PATH

GIT_STATE="$TMP/gitstate"
mkdir -p "$GIT_STATE"
export LERP_FAKE_GIT_STATE="$GIT_STATE"

PLUGIN="$XDG_DATA_HOME/hyprdecor"

# A checkout with the two files the updater requires and fake install/build
# scripts. The build writes partial artifacts and exits 1 for
# LERP_TEST_BAD_REV, which is the half-updated state the updater must undo.
write_checkout() { # directory
    c_dir=$1
    mkdir -p "$c_dir/hyprdecor"
    printf 'version = "0.0.0"\n\n[rice]\nversion = "0.0.0"\n' > "$c_dir/manifest.toml"
    cat > "$c_dir/install.sh" <<'EOS'
#!/bin/sh
printf 'install %s rev=%s\n' "$*" "$(cat "$LERP_TEST_REPO/REVISION")" \
    >> "${LERP_TEST_CALLS:-/dev/null}"
if sh "$LERP_TEST_REPO/hyprdecor/build.sh"; then
    exit 0
fi
# Match the real installer's wording so the updater can name the component.
printf 'error: window-plugin-build build failed; fix the toolchain/dependencies above\n' >&2
exit 1
EOS
    chmod 755 "$c_dir/install.sh"
    cat > "$c_dir/hyprdecor/build.sh" <<'EOS'
#!/bin/sh
set -eu
repo=${LERP_TEST_REPO:?}
rev=$(cat "$repo/REVISION")
printf 'build rev=%s\n' "$rev" >> "${LERP_TEST_CALLS:-/dev/null}"
dest="${XDG_DATA_HOME:?}/hyprdecor"
mkdir -p "$dest"
if [ "$rev" = "${LERP_TEST_BAD_REV:-}" ] ||
    [ "${LERP_TEST_FAIL_ALL:-0}" = 1 ]; then
    # Simulate a rebuild that already replaced the installed files and then
    # failed. The updater must put the previous binary and stamp back.
    printf 'broken-plugin-%s\n' "$rev" > "$dest/hyprdecor.so"
    printf 'broken-stamp-%s\n' "$rev" > "$dest/built-for"
    exit 1
fi
printf 'plugin-%s\n' "$rev" > "$dest/hyprdecor.so"
printf 'stamp-%s\n' "$rev" > "$dest/built-for"
EOS
    chmod 755 "$c_dir/hyprdecor/build.sh"
}

scenario() { # repo old new
    s_repo=$1
    printf '%s\n' "$2" > "$GIT_STATE/head"
    printf '%s\n' "$3" > "$GIT_STATE/remote-head"
    printf '%s\n' "$2" > "$s_repo/REVISION"
    export LERP_RICE_ROOT="$s_repo"
    export LERP_TEST_REPO="$s_repo"
    export LERP_FAKE_REVISION="$s_repo/REVISION"
}

reset_plugin() { # label
    rm -rf "$PLUGIN"
    mkdir -p "$PLUGIN"
    printf 'plugin-%s\n' "$1" > "$PLUGIN/hyprdecor.so"
    printf 'stamp-%s\n' "$1" > "$PLUGIN/built-for"
}

run_update() { # description [args...]
    r_desc=$1
    shift
    : > "$CALLS"
    if "$ROOT/bin/lerp-update" "$@" > "$OUT" 2>&1; then
        LAST_RC=0
        not_ok "$r_desc (unexpected success)" "$OUT"
    else
        LAST_RC=$?
        ok "$r_desc (exit $LAST_RC)"
    fi
}

run_update_ok() { # description [args...]
    r_desc=$1
    shift
    : > "$CALLS"
    if "$ROOT/bin/lerp-update" "$@" > "$OUT" 2>&1; then
        LAST_RC=0
        ok "$r_desc"
    else
        LAST_RC=$?
        not_ok "$r_desc (exit $LAST_RC)" "$OUT"
    fi
}

# ── --check is inert ────────────────────────────────────────────────────────

CHECK_REPO="$TMP/check-repo"
OLD=1111111111111111111111111111111111111111
NEW=2222222222222222222222222222222222222222
write_checkout "$CHECK_REPO"
scenario "$CHECK_REPO" "$OLD" "$NEW"
reset_plugin prior-check
rm -f "$XDG_STATE_HOME/lerp/update-state"

run_update_ok "update --check succeeds with a remote and upstream" --check
check_contains "check reports the upstream" "origin/main"
check_absent "check does not run install.sh" "install " "$CALLS"
check_absent "check does not build the plugin" "build rev=" "$CALLS"
check_file "check leaves the checkout revision unchanged" \
    "${LERP_FAKE_REVISION}" "$OLD"
check_file "check leaves hyprdecor.so unchanged" "$PLUGIN/hyprdecor.so" "plugin-prior-check"
check_file "check leaves built-for unchanged" "$PLUGIN/built-for" "stamp-prior-check"
if [ -e "$XDG_STATE_HOME/lerp/update-state" ]; then
    not_ok "check writes no update state"
else
    ok "check writes no update state"
fi
if [ -d "$XDG_STATE_HOME/lerp/backups" ]; then
    not_ok "check creates no backup"
else
    ok "check creates no backup"
fi

# ── success path ────────────────────────────────────────────────────────────

scenario "$CHECK_REPO" "$OLD" "$NEW"
reset_plugin prior-ok
rm -f "$XDG_STATE_HOME/lerp/update-state"
run_update_ok "update succeeds when the plugin rebuild succeeds" --no-restart --yes
check_contains "success installs the new revision" "install --skip-deps --no-start rev=$NEW" "$CALLS"
check_contains "success builds the plugin at the new revision" "build rev=$NEW" "$CALLS"
check_file "success moves the checkout to the new revision" \
    "${LERP_FAKE_REVISION}" "$NEW"
check_file "success installs the new hyprdecor.so" "$PLUGIN/hyprdecor.so" "plugin-$NEW"
check_file "success installs the new built-for" "$PLUGIN/built-for" "stamp-$NEW"
check_contains "success records the pre-update HEAD" "prev_head=$OLD" \
    "$XDG_STATE_HOME/lerp/update-state"
check_contains "success records the update reference" "ref=origin/main" \
    "$XDG_STATE_HOME/lerp/update-state"
check_absent "success does not record a rollback" "rolled_back_from=" \
    "$XDG_STATE_HOME/lerp/update-state"

# ── failed rebuild rolls back ───────────────────────────────────────────────

BAD_REPO="$TMP/bad-repo"
OLD_BAD=3333333333333333333333333333333333333333
BAD=4444444444444444444444444444444444444444
write_checkout "$BAD_REPO"
scenario "$BAD_REPO" "$OLD_BAD" "$BAD"
reset_plugin prior-good
export LERP_TEST_BAD_REV="$BAD"
# A previous update record that must survive the failed update.
mkdir -p "$XDG_STATE_HOME/lerp"
printf 'prev_head=%s\nprev_branch=main\nstamp=earlier\nref=origin/main\n' \
    "0000000000000000000000000000000000000000" > "$XDG_STATE_HOME/lerp/update-state"
state_before=$(cat "$XDG_STATE_HOME/lerp/update-state")

run_update "update fails when the plugin rebuild fails" --no-restart --yes
check_contains "failure names the plugin rebuild" "window plugin rebuild failed"
check_contains "failure announces the rollback" "rolling the checkout and the window plugin back"
check_contains "failure stops before migrating or restarting" "rolled back to $OLD_BAD"
check_contains "failure retries install at the previous revision" \
    "install --skip-deps --no-start rev=$OLD_BAD" "$CALLS"
check_file "failure restores the previous hyprdecor.so" "$PLUGIN/hyprdecor.so" "plugin-prior-good"
check_file "failure restores the previous built-for" "$PLUGIN/built-for" "stamp-prior-good"
check_file "failure restores the pre-update checkout revision" \
    "${LERP_FAKE_REVISION}" "$OLD_BAD"
check_file "failure preserves the earlier update record" \
    "$XDG_STATE_HOME/lerp/update-state" "$state_before"
unset LERP_TEST_BAD_REV

# Both attempts fail (for example the old sources no longer compile either):
# the checkout and plugin are still restored, and the failure is explicit.
export LERP_TEST_FAIL_ALL=1
run_update "update fails safely when the rollback rebuild also fails" --no-restart --yes
check_contains "double failure reports the failed rollback install" \
    "rollback reinstall also failed"
check_file "double failure still restores hyprdecor.so" "$PLUGIN/hyprdecor.so" "plugin-prior-good"
check_file "double failure still restores built-for" "$PLUGIN/built-for" "stamp-prior-good"
check_file "double failure still restores the checkout revision" \
    "${LERP_FAKE_REVISION}" "$OLD_BAD"
check_file "double failure keeps the earlier update record" \
    "$XDG_STATE_HOME/lerp/update-state" "$state_before"
unset LERP_TEST_FAIL_ALL

# --allow-dirty must never be punished with reset --hard: the plugin is
# restored, the checkout is left alone and --rollback stays available.
export LERP_TEST_FAIL_ALL=1
export LERP_FAKE_DIRTY=1
run_update "dirty update fails without resetting the tree" \
    --allow-dirty --no-restart --yes
check_contains "dirty failure refuses to reset" "refusing to reset the checkout"
check_contains "dirty failure points at --rollback" "run 'lerp-update --rollback'"
check_file "dirty failure leaves the new revision checked out" \
    "${LERP_FAKE_REVISION}" "$BAD"
check_file "dirty failure still restores hyprdecor.so" "$PLUGIN/hyprdecor.so" "plugin-prior-good"
check_file "dirty failure still restores built-for" "$PLUGIN/built-for" "stamp-prior-good"
check_contains "dirty failure records the rollback target" "prev_head=$OLD_BAD" \
    "$XDG_STATE_HOME/lerp/update-state"
unset LERP_FAKE_DIRTY
unset LERP_TEST_FAIL_ALL

# ── no side effects ─────────────────────────────────────────────────────────

if grep -q '^sudo ' "$CALLS"; then
    not_ok "no sudo was invoked" "$CALLS"
else
    ok "no sudo was invoked"
fi
if grep -Eq '^(hyprctl|notify-send) ' "$OUT" "$CALLS"; then
    not_ok "no compositor or notification command was invoked" "$CALLS"
else
    ok "no compositor or notification command was invoked"
fi
if grep -Eq 'https?://' "$CALLS" "$OUT"; then
    not_ok "no network URL was used" "$OUT"
else
    ok "no network URL was used"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
