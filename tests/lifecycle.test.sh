#!/bin/sh
# Offline lifecycle tests for the session, bootstrap, setup, update and release
# helpers.
#
# The suite uses a temporary HOME/XDG tree and fake command shims. It never uses
# sudo, never starts a real service, never runs hyprctl and never touches the
# network: the update tests point the remote at a path that does not exist and
# only use --check/--dry-run.
#
#   sh tests/lifecycle.test.sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-lifecycle.XXXXXX")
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

check_matches() { # description regex [file]
    t_desc=$1
    t_re=$2
    t_file=${3:-$OUT}
    if grep -Eq -- "$t_re" "$t_file"; then
        ok "$t_desc"
    else
        not_ok "$t_desc (pattern: $t_re)" "$t_file"
    fi
}

run_ok() { # description command...
    t_desc=$1
    shift
    if "$@" >"$OUT" 2>&1; then
        ok "$t_desc"
    else
        not_ok "$t_desc" "$OUT"
    fi
}

run_fail() { # description command...
    t_desc=$1
    shift
    if "$@" >"$OUT" 2>&1; then
        not_ok "$t_desc (unexpected success)" "$OUT"
    else
        ok "$t_desc"
    fi
}

# ── isolated HOME/XDG and shims ─────────────────────────────────────────────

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

OUT="$TMP/output"
CALLS="$TMP/calls.log"
export LERP_TEST_CALLS="$CALLS"
: > "$CALLS"

SHIMS="$TMP/shims"
MINBIN="$TMP/minbin"
FULLBIN="$TMP/fullbin"
mkdir -p "$SHIMS" "$MINBIN" "$FULLBIN"

cat > "$SHIMS/sudo" <<'SHIM'
#!/bin/sh
printf 'sudo %s\n' "$*" >> "${LERP_TEST_CALLS:-/dev/null}"
exit 99
SHIM

cat > "$SHIMS/systemctl" <<'SHIM'
#!/bin/sh
printf 'systemctl %s\n' "$*" >> "${LERP_TEST_CALLS:-/dev/null}"
case "${1:-}" in
    --user)
        shift
        case "${1:-}" in
            show-environment) exit 1 ;;
            is-active | is-enabled) exit 3 ;;
            *) exit 99 ;;
        esac
        ;;
    is-active | is-enabled) exit 3 ;;
    *) exit 0 ;;
esac
SHIM

cat > "$SHIMS/hyprctl" <<'SHIM'
#!/bin/sh
printf 'hyprctl %s\n' "$*" >> "${LERP_TEST_CALLS:-/dev/null}"
exit 1
SHIM

cat > "$SHIMS/localectl" <<'SHIM'
#!/bin/sh
printf 'localectl %s\n' "$*" >> "${LERP_TEST_CALLS:-/dev/null}"
exit 99
SHIM

cat > "$SHIMS/timedatectl" <<'SHIM'
#!/bin/sh
printf 'timedatectl %s\n' "$*" >> "${LERP_TEST_CALLS:-/dev/null}"
exit 99
SHIM

cat > "$SHIMS/lerp-theme" <<'SHIM'
#!/bin/sh
printf 'lerp-theme %s\n' "$*" >> "${LERP_TEST_CALLS:-/dev/null}"
exit 0
SHIM

chmod 755 "$SHIMS"/*

for cmd in pipewire pipewire-pulse wireplumber gnome-keyring-daemon \
    xdg-desktop-portal xdg-desktop-portal-hyprland xdg-desktop-portal-gtk; do
    printf '#!/bin/sh\nexit 0\n' > "$FULLBIN/$cmd"
    chmod 755 "$FULLBIN/$cmd"
done

PATH="$SHIMS:$PATH"
export PATH

# ── --help for every new command ────────────────────────────────────────────

for name in session bootstrap setup update; do
    run_ok "bin/lerp-$name --help" "$ROOT/bin/lerp-$name" --help
    check_contains "bin/lerp-$name --help prints usage" "Usage:"
done
run_ok "scripts/release.sh --help" "$ROOT/scripts/release.sh" --help
check_contains "scripts/release.sh --help prints usage" "Usage:"

# ── session entry ───────────────────────────────────────────────────────────

SESSION="$ROOT/applications/lerp-session.desktop"
if [ -f "$SESSION" ]; then
    ok "session entry exists"
else
    not_ok "session entry exists" "/dev/null"
fi
check_contains "session entry has [Desktop Entry]" "[Desktop Entry]" "$SESSION"
check_matches "session entry is an application" '^Type=Application$' "$SESSION"
check_matches "session entry is named Lerp" '^Name=Lerp$' "$SESSION"
check_matches "session entry sets DesktopNames=Hyprland" '^DesktopNames=Hyprland$' "$SESSION"
check_matches "session entry has TryExec=Hyprland" '^TryExec=Hyprland$' "$SESSION"
check_contains "session entry uses UWSM" \
    "uwsm start -e -D Hyprland hyprland.desktop" "$SESSION"
check_contains "session entry falls back to Hyprland" "exec Hyprland" "$SESSION"
if grep -Eq '^Terminal=true$' "$SESSION"; then
    not_ok "session entry does not request a terminal" "$SESSION"
else
    ok "session entry does not request a terminal"
fi
# Validate the embedded shell command rather than relying on
# desktop-file-validate, which rejects DesktopNames. Avoid double quotes in
# Exec= since GDM wraps it in `"%s"` when invoking gdm-wayland-session.
t_exec=$(sed -n 's/^Exec=//p' "$SESSION")
case "$t_exec" in
    *'\"'*|*'"'*)
        not_ok "session Exec has no double quotes (GDM compatibility)" "$SESSION"
        ;;
    *)
        ok "session Exec has no double quotes (GDM compatibility)"
        ;;
esac
case "$t_exec" in
    "sh -c '"*"'") ;;
    *)
        not_ok "session Exec uses the expected sh -c '...' form" "$SESSION"
        t_exec=""
        ;;
esac
if [ -n "$t_exec" ]; then
    t_cmd=$(printf '%s\n' "$t_exec" | sed -e "s/^sh -c '//" -e "s/'$//")
    printf '%s\n' "$t_cmd" > "$TMP/session-exec.sh"
    if sh -n "$TMP/session-exec.sh"; then
        ok "session Exec is a valid shell command"
    else
        not_ok "session Exec is a valid shell command"
    fi
fi

run_ok "bin/lerp-session --dry-run" "$ROOT/bin/lerp-session" --dry-run
check_contains "session dry-run mentions uwsm" "uwsm start"
check_contains "session dry-run mentions Hyprland fallback" "Hyprland"

# ── bootstrap without services ──────────────────────────────────────────────

if env PATH="$MINBIN" /bin/sh "$ROOT/bin/lerp-bootstrap" --check >"$OUT" 2>&1; then
    not_ok "bootstrap --check fails with no critical pieces" "$OUT"
else
    ok "bootstrap --check fails with no critical pieces"
fi
check_contains "bootstrap --check reports missing pieces" "missing"

# Every critical binary present; no systemd user manager in this environment.
if env PATH="$FULLBIN" /bin/sh "$ROOT/bin/lerp-bootstrap" --check >"$OUT" 2>&1; then
    ok "bootstrap --check passes when critical pieces are present"
else
    not_ok "bootstrap --check passes when critical pieces are present" "$OUT"
fi
check_contains "bootstrap --check reports critical pieces present" "Critical pieces present"

run_ok "bootstrap --dry-run (user only)" \
    "$ROOT/bin/lerp-bootstrap" --dry-run --user-only
check_contains "bootstrap dry-run completes without changes" "Dry run complete"

run_ok "bootstrap --system --dry-run prints the sudo command" \
    "$ROOT/bin/lerp-bootstrap" --system --dry-run --yes
check_contains "bootstrap system dry-run prints NetworkManager" \
    "sudo systemctl enable --now NetworkManager.service"

run_ok "bootstrap --packages --dry-run prints the package command" \
    "$ROOT/bin/lerp-bootstrap" --packages --dry-run --yes
check_contains "bootstrap package dry-run prints pacman" \
    "would: sudo pacman -S --needed pipewire wireplumber"

# ── bootstrap portal paths: pkg-config prefix and XDG_DATA_DIRS ─────────────
# The portal binaries live outside PATH in this fake prefix; pkg-config reports
# it. The portal descriptors are then served from the prefix datadir or from
# XDG_DATA_DIRS, never from a hardcoded /usr/share.
PORTALBIN="$TMP/portallib"
PORTAL_PREFIX="$TMP/portal-prefix"
mkdir -p "$PORTALBIN" "$PORTAL_PREFIX/libexec" \
    "$PORTAL_PREFIX/share/xdg-desktop-portal/portals" \
    "$TMP/xdg-share/xdg-desktop-portal/portals" "$TMP/empty-share"
for cmd in pipewire pipewire-pulse wireplumber gnome-keyring-daemon; do
    cp "$FULLBIN/$cmd" "$PORTALBIN/$cmd"
done
for cmd in xdg-desktop-portal xdg-desktop-portal-hyprland xdg-desktop-portal-gtk; do
    printf '#!/bin/sh\nexit 0\n' > "$PORTAL_PREFIX/libexec/$cmd"
    chmod 755 "$PORTAL_PREFIX/libexec/$cmd"
done
: > "$PORTAL_PREFIX/share/xdg-desktop-portal/portals/hyprland.portal"
: > "$TMP/xdg-share/xdg-desktop-portal/portals/hyprland.portal"
cat > "$PORTALBIN/pkg-config" <<'SHIM'
#!/bin/sh
case "$*" in
    *--variable=libexecdir*) [ -n "${FAKE_PORTAL_LIBEXEC:-}" ] && printf '%s\n' "$FAKE_PORTAL_LIBEXEC" ;;
    *--variable=libdir*) [ -n "${FAKE_PORTAL_LIB:-}" ] && printf '%s\n' "$FAKE_PORTAL_LIB" ;;
    *--variable=datadir*) [ -n "${FAKE_PORTAL_DATADIR:-}" ] && printf '%s\n' "$FAKE_PORTAL_DATADIR" ;;
esac
exit 0
SHIM
chmod 755 "$PORTALBIN/pkg-config"

run_ok "bootstrap finds portal binaries through a pkg-config prefix" \
    env PATH="$PORTALBIN:$SHIMS:/usr/bin:/bin" \
    XDG_DATA_DIRS="$TMP/empty-share" \
    FAKE_PORTAL_LIBEXEC="$PORTAL_PREFIX/libexec" \
    FAKE_PORTAL_DATADIR="$PORTAL_PREFIX/share" \
    "$ROOT/bin/lerp-bootstrap" --check
check_contains "bootstrap reads the prefix portal descriptor" "hyprland.portal"

run_ok "bootstrap honours XDG_DATA_DIRS for portal descriptors" \
    env PATH="$PORTALBIN:$SHIMS:/usr/bin:/bin" \
    XDG_DATA_DIRS="$TMP/xdg-share" \
    FAKE_PORTAL_LIBEXEC="$PORTAL_PREFIX/libexec" \
    FAKE_PORTAL_DATADIR="" \
    "$ROOT/bin/lerp-bootstrap" --check
check_contains "bootstrap reads an XDG_DATA_DIRS portal descriptor" "hyprland.portal"

run_ok "bootstrap does not fall back to /usr/share when XDG_DATA_DIRS is set" \
    env PATH="$PORTALBIN:$SHIMS:/usr/bin:/bin" \
    XDG_DATA_DIRS="$TMP/empty-share" \
    FAKE_PORTAL_LIBEXEC="$PORTAL_PREFIX/libexec" \
    FAKE_PORTAL_DATADIR="" \
    "$ROOT/bin/lerp-bootstrap" --check
check_contains "bootstrap reports a missing XDG-only descriptor" \
    "hyprland.portal not found"

# ── installer plan ──────────────────────────────────────────────────────────

run_ok "install --dry-run is noninteractive and writes nothing" \
    "$ROOT/install.sh" --dry-run --skip-deps --skip-build --no-start
check_contains "install dry-run plans the UI module link" "would link"
check_contains "install dry-run reports no files changed" "no files were changed"

# ── first-run setup ─────────────────────────────────────────────────────────

run_ok "setup --dry-run is noninteractive with --yes" \
    "$ROOT/bin/lerp-setup" --dry-run --yes
check_contains "setup dry-run plans install" "install.sh --no-start"
check_contains "setup dry-run plans bootstrap --user-only" "lerp-bootstrap --user-only"
check_contains "setup dry-run does not create state" "Dry run complete"

run_ok "setup --dry-run prints root-only keyboard/timezone commands" \
    "$ROOT/bin/lerp-setup" --dry-run --yes --keyboard us --timezone UTC
check_contains "setup prints localectl command" "sudo localectl set-x11-keymap us"
check_contains "setup prints timedatectl command" "sudo timedatectl set-timezone UTC"

run_ok "setup --dry-run uses a theme engine when present" \
    "$ROOT/bin/lerp-setup" --dry-run --yes --skip-install --skip-bootstrap \
    --theme testtheme
check_contains "setup would apply the requested theme" "apply testtheme"

run_ok "setup --yes executes with install/bootstrap skipped" \
    "$ROOT/bin/lerp-setup" --yes --skip-install --skip-bootstrap --skip-theme --no-start
check_contains "setup real run reports skipped install" "Install: skipped (--skip-install)"
check_contains "setup real run reports skipped bootstrap" "Bootstrap: skipped (--skip-bootstrap)"

if [ -d "$XDG_CONFIG_HOME/quickshell" ] || [ -d "$XDG_STATE_HOME/lerp" ]; then
    not_ok "setup dry-run wrote no state"
else
    ok "setup dry-run wrote no state"
fi

# ── update preflight and dry run ────────────────────────────────────────────

if command -v git >/dev/null 2>&1; then
    REPO="$TMP/repo"
    REMOTE="$TMP/remote.git"
    mkdir -p "$REPO"
    git -C "$REPO" init -q
    git -C "$REPO" config user.name "Lifecycle Test"
    git -C "$REPO" config user.email "lifecycle@example.invalid"
    git -C "$REPO" config commit.gpgsign false
    git -C "$REPO" config tag.gpgsign false
    printf 'manifest_version = 1\n\n[rice]\nversion = "0.0.0"\n' > "$REPO/manifest.toml"
    cat > "$REPO/install.sh" <<'EOS'
#!/bin/sh
printf 'install %s\n' "$*" >> "${LERP_TEST_CALLS:-/dev/null}"
EOS
    chmod 755 "$REPO/install.sh"
    git -C "$REPO" add manifest.toml install.sh
    git -C "$REPO" commit -qm "test fixture"
    git -C "$REPO" branch -M main

    run_fail "update --check without a remote fails" \
        env LERP_RICE_ROOT="$REPO" "$ROOT/bin/lerp-update" --check
    check_contains "update failure explains the missing remote" "no git remote"

    git init -q --bare "$REMOTE"
    git -C "$REPO" remote add origin "$REMOTE"
    git -C "$REPO" push -q -u origin main
    # Point the URL at a path that does not exist. --check/--dry-run must not
    # fetch; a real fetch would fail here, which keeps the suite offline.
    git -C "$REPO" remote set-url origin "$TMP/missing.git"

    run_ok "update --check passes with a configured remote and upstream" \
        env LERP_RICE_ROOT="$REPO" "$ROOT/bin/lerp-update" --check
    check_contains "update check reports the upstream" "origin/main"

    mkdir -p "$TMP/failgit"
    real_git=$(command -v git)
    cat > "$TMP/failgit/git" <<'SHIM'
#!/bin/sh
if [ "${3:-}" = status ]; then exit 1; fi
exec "$REAL_GIT" "$@"
SHIM
    chmod +x "$TMP/failgit/git"
    run_fail "update refuses an unreadable checkout status" \
        env PATH="$TMP/failgit:$PATH" REAL_GIT="$real_git" LERP_RICE_ROOT="$REPO" "$ROOT/bin/lerp-update" --check
    check_contains "update reports the status failure" "cannot inspect checkout status"

    mkdir -p "$XDG_CONFIG_HOME/lerp"
    printf '{}\n' > "$XDG_CONFIG_HOME/lerp/config.json"
    head_before=$(git -C "$REPO" rev-parse HEAD)
    run_ok "update --dry-run prints the plan without fetching" \
        env LERP_RICE_ROOT="$REPO" "$ROOT/bin/lerp-update" --dry-run
    check_contains "update dry-run plans the config backup" "would back up"
    check_contains "update dry-run prints fetch" "fetch --prune origin"
    check_contains "update dry-run prints fast-forward pull" "pull --ff-only"
    check_contains "update dry-run prints install" "install.sh --skip-deps --no-start"
    check_contains "update dry-run prints restart path" "lerp-reload"
    head_after=$(git -C "$REPO" rev-parse HEAD)
    if [ "$head_before" = "$head_after" ]; then
        ok "update dry-run leaves HEAD unchanged"
    else
        not_ok "update dry-run leaves HEAD unchanged"
    fi
    if [ -d "$XDG_STATE_HOME/lerp/backups" ]; then
        not_ok "update dry-run creates no backup"
    else
        ok "update dry-run creates no backup"
    fi
    if [ -f "$XDG_STATE_HOME/lerp/update-state" ]; then
        not_ok "update dry-run writes no update state"
    else
        ok "update dry-run writes no update state"
    fi

    run_fail "update --rollback without recorded state fails" \
        env LERP_RICE_ROOT="$REPO" "$ROOT/bin/lerp-update" --rollback --yes
    check_contains "rollback failure explains the missing record" "no previous update"

    # Rollback to a recorded HEAD, offline: create a second local commit and
    # write the same state file the updater writes after a pull.
    previous_head=$(git -C "$REPO" rev-parse HEAD)
    git -C "$REPO" commit -q --allow-empty -m "second"
    mkdir -p "$XDG_STATE_HOME/lerp"
    printf 'prev_head=%s\nprev_branch=main\nstamp=test\nref=origin/main\n' \
        "$previous_head" > "$XDG_STATE_HOME/lerp/update-state"
    run_ok "update --rollback resets and reinstalls" \
        env LERP_RICE_ROOT="$REPO" "$ROOT/bin/lerp-update" \
        --rollback --yes --no-restart
    check_contains "rollback reports the restored HEAD" "Rolled back"
    rolled_head=$(git -C "$REPO" rev-parse HEAD)
    if [ "$rolled_head" = "$previous_head" ]; then
        ok "rollback restored the recorded HEAD"
    else
        not_ok "rollback restored the recorded HEAD"
    fi
    check_contains "rollback reruns install.sh" "install --skip-deps --no-start" "$CALLS"
    check_contains "rollback records the result" "rolled_back_to=" \
        "$XDG_STATE_HOME/lerp/update-state"

    run_fail "update rejects --ref with --branch" \
        env LERP_RICE_ROOT="$REPO" "$ROOT/bin/lerp-update" \
        --ref main --branch main --dry-run
    check_contains "update explains the --ref/--branch conflict" "mutually exclusive"

    # ── release ─────────────────────────────────────────────────────────────

    run_ok "release --dry-run builds no artefacts" \
        env LERP_RICE_ROOT="$REPO" "$ROOT/scripts/release.sh" --dry-run
    check_contains "release dry-run prints git archive" "git -C $REPO archive"
    check_contains "release dry-run prints SHA256SUMS" "SHA256SUMS"
    if [ -d "$REPO/dist" ]; then
        not_ok "release dry-run writes no dist"
    else
        ok "release dry-run writes no dist"
    fi

    run_ok "release --tag --dry-run names the tag" \
        env LERP_RICE_ROOT="$REPO" "$ROOT/scripts/release.sh" --tag v0.0.0 --dry-run
    check_contains "release dry-run prints the tag" "tag:     v0.0.0"

    run_fail "release --checksums without artefacts fails" \
        env LERP_RICE_ROOT="$REPO" "$ROOT/scripts/release.sh" --checksums --dry-run
    check_contains "checksums failure explains the missing tarball" "no dist"

    # A dirty tree is rejected before a release build.
    printf 'dirty\n' >> "$REPO/manifest.toml"
    run_fail "release refuses a dirty tree" \
        env LERP_RICE_ROOT="$REPO" "$ROOT/scripts/release.sh" --dry-run
    git -C "$REPO" checkout -- manifest.toml
else
    printf 'skip - git not found; update/release tests not run\n'
fi

# ── no real side effects ────────────────────────────────────────────────────

if grep -q '^sudo ' "$CALLS"; then
    not_ok "no sudo was invoked" "$CALLS"
else
    ok "no sudo was invoked"
fi
if grep -Eq '^systemctl .* (enable|start|restart|stop)( |$)' "$CALLS"; then
    not_ok "no service was enabled or started" "$CALLS"
else
    ok "no service was enabled or started"
fi
if grep -q '^hyprctl ' "$CALLS"; then
    not_ok "no hyprctl was invoked" "$CALLS"
else
    ok "no hyprctl was invoked"
fi
if grep -Eq '^(localectl|timedatectl) ' "$CALLS"; then
    not_ok "no system default was changed" "$CALLS"
else
    ok "no system default was changed"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
