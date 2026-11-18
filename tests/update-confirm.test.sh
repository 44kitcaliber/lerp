#!/bin/sh
# Offline sandbox test for bin/lerp-update incoming diff summary and confirmation:
#
#   sh tests/update-confirm.test.sh
#
# Everything runs in a temporary HOME/XDG tree with a local bare git remote and
# fake install.sh / lerp-migrate scripts. No network, no sudo, no real ~/.config.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-update-confirm.XXXXXX")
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

check_eq() { # description actual expected
    if [ "$2" = "$3" ]; then
        ok "$1"
    else
        not_ok "$1 (got: $2, expected: $3)"
    fi
}

# ── isolated HOME/XDG and fake binaries ─────────────────────────────────────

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

export GIT_AUTHOR_NAME="Test User"
export GIT_AUTHOR_EMAIL="test@example.com"
export GIT_COMMITTER_NAME="Test User"
export GIT_COMMITTER_EMAIL="test@example.com"

OUT="$TMP/output"
CALLS="$TMP/calls.log"
: > "$CALLS"
export LERP_TEST_CALLS="$CALLS"

SHIMS="$TMP/shims"
mkdir -p "$SHIMS"
cat > "$SHIMS/pgrep" <<'EOS'
#!/bin/sh
exit 1
EOS
chmod 755 "$SHIMS/pgrep"
PATH="$SHIMS:$PATH"
export PATH

mkdir -p "$XDG_CONFIG_HOME/lerp"
printf '{"theme":"dark"}\n' > "$XDG_CONFIG_HOME/lerp/config.json"

mkdir -p "$XDG_CONFIG_HOME/quickshell/Lerp/tools"

# ── local bare remote and checkout ──────────────────────────────────────────

REMOTE="$TMP/remote.git"
SEED="$TMP/seed"
REPO="$TMP/checkout"

git init -q --bare "$REMOTE"
git clone -q "$REMOTE" "$SEED"
git -C "$SEED" checkout -q -b main

mkdir -p "$SEED/config/quickshell/Lerp/migrations"
printf 'version = "1.0.0"\n' > "$SEED/manifest.toml"
printf 'initial\n' > "$SEED/README.md"
printf '{"v":1}\n' > "$SEED/config/quickshell/Lerp/migrations/001.json"
cat > "$SEED/install.sh" <<'EOS'
#!/bin/sh
printf 'install %s\n' "$*" >> "${LERP_TEST_CALLS:-/dev/null}"
exit 0
EOS
chmod 755 "$SEED/install.sh"

git -C "$SEED" add manifest.toml README.md install.sh config/quickshell/Lerp/migrations/001.json
git -C "$SEED" commit -qm "initial commit"
git -C "$SEED" push -q -u origin main
git -C "$REMOTE" symbolic-ref HEAD refs/heads/main

git clone -q "$REMOTE" "$REPO"
export LERP_RICE_ROOT="$REPO"

run_pty() { # reply_line [args...]
    r_reply=$1
    shift
    : > "$CALLS"
    python3 - "$r_reply" "$OUT" "$ROOT/bin/lerp-update" "$@" <<'PY'
import os, pty, select, subprocess, sys

reply = sys.argv[1].encode()
out_path = sys.argv[2]
cmd = sys.argv[3:]

master, slave = pty.openpty()
proc = subprocess.Popen(
    cmd,
    stdin=slave,
    stdout=slave,
    stderr=slave,
    close_fds=True,
    start_new_session=True,
)
os.close(slave)

buf = bytearray()
sent = False
while True:
    rlist, _, _ = select.select([master], [], [], 0.2)
    if master in rlist:
        try:
            chunk = os.read(master, 4096)
        except OSError:
            chunk = b""
        if not chunk:
            break
        buf.extend(chunk)
        if not sent and b"Apply update? [y/N]" in buf:
            os.write(master, reply + b"\n")
            sent = True
    elif proc.poll() is not None:
        break

os.close(master)
rc = proc.wait()
with open(out_path, "wb") as f:
    f.write(buf)
sys.exit(rc)
PY
}

# ── (a) already up-to-date exits 0 with no backup or install ────────────────

: > "$CALLS"
if "$ROOT/bin/lerp-update" --no-restart < /dev/null > "$OUT" 2>&1; then
    ok "up-to-date exits 0 without --yes"
else
    not_ok "up-to-date exits 0 without --yes (exit $?)" "$OUT"
fi
check_contains "up-to-date reports current status" "Already up to date"
check_absent "up-to-date does not run install.sh" "install " "$CALLS"
if [ -d "$XDG_STATE_HOME/lerp/backups" ]; then
    not_ok "up-to-date creates no backup directory"
else
    ok "up-to-date creates no backup directory"
fi
if [ -e "$XDG_STATE_HOME/lerp/update-state" ]; then
    not_ok "up-to-date writes no update-state"
else
    ok "up-to-date writes no update-state"
fi

# ── push an incoming update touching install.sh, manifest.toml, migrations/ ─

OLD_SHA=$(git -C "$REPO" rev-parse HEAD)
printf 'version = "1.1.0"\n' > "$SEED/manifest.toml"
printf '{"v":2}\n' > "$SEED/config/quickshell/Lerp/migrations/002.json"
cat > "$SEED/install.sh" <<'EOS'
#!/bin/sh
printf 'install %s v2\n' "$*" >> "${LERP_TEST_CALLS:-/dev/null}"
exit 0
EOS
chmod 755 "$SEED/install.sh"
git -C "$SEED" add manifest.toml install.sh config/quickshell/Lerp/migrations/002.json
git -C "$SEED" commit -qm "feat: update installer and migrations"
git -C "$SEED" push -q origin main
NEW_SHA=$(git -C "$SEED" rev-parse HEAD)

# ── (b) non-TTY without --yes prints summary, refuses merge/install, fails ──

: > "$CALLS"
if "$ROOT/bin/lerp-update" --no-restart < /dev/null > "$OUT" 2>&1; then
    not_ok "non-TTY without --yes fails (unexpected success)" "$OUT"
else
    ok "non-TTY without --yes exits non-zero"
fi
check_contains "non-TTY prints incoming commit summary" "feat: update installer and migrations"
check_contains "non-TTY prints diff stat for install.sh" "install.sh"
check_contains "non-TTY calls out install.sh, manifest.toml" "install.sh, manifest.toml"
check_contains "non-TTY tells caller to pass --yes" "--yes"
check_eq "non-TTY leaves checkout HEAD unchanged" "$(git -C "$REPO" rev-parse HEAD)" "$OLD_SHA"
check_absent "non-TTY without --yes does not run install.sh" "install " "$CALLS"
if [ -d "$XDG_STATE_HOME/lerp/backups" ]; then
    not_ok "non-TTY without --yes creates no backup"
else
    ok "non-TTY without --yes creates no backup"
fi

# ── (d1) TTY answering 'n' aborts cleanly without merging or backing up ─────

if run_pty "n" --no-restart; then
    not_ok "TTY answering n aborts with non-zero exit" "$OUT"
else
    ok "TTY answering n aborts cleanly"
fi
check_contains "TTY prompts Apply update? [y/N]" "Apply update? [y/N]"
check_contains "TTY abort prints incoming commit" "feat: update installer and migrations"
check_contains "TTY abort reports cancellation" "Update aborted"
check_eq "TTY answering n leaves checkout HEAD unchanged" "$(git -C "$REPO" rev-parse HEAD)" "$OLD_SHA"
check_absent "TTY answering n does not run install.sh" "install " "$CALLS"
if [ -d "$XDG_STATE_HOME/lerp/backups" ]; then
    not_ok "TTY answering n creates no backup"
else
    ok "TTY answering n creates no backup"
fi

# ── (d2) TTY answering 'y' proceeds and applies update ──────────────────────

if run_pty "y" --no-restart; then
    ok "TTY answering y exits 0"
else
    not_ok "TTY answering y exits 0 (exit $?)" "$OUT"
fi
check_contains "TTY y prompts Apply update? [y/N]" "Apply update? [y/N]"
check_contains "TTY y reports updated HEAD" "Updated to $NEW_SHA"
check_eq "TTY y advances checkout HEAD" "$(git -C "$REPO" rev-parse HEAD)" "$NEW_SHA"
check_contains "TTY y runs install.sh" "install --skip-deps --no-start v2" "$CALLS"
check_contains "TTY y records prev_head" "prev_head=$OLD_SHA" "$XDG_STATE_HOME/lerp/update-state"
if [ -d "$XDG_STATE_HOME/lerp/backups" ]; then
    ok "TTY y creates config backup"
else
    not_ok "TTY y creates config backup"
fi

# ── (c) non-TTY with --yes prints summary, merges, and runs install.sh ──────

printf 'updated docs\n' >> "$SEED/README.md"
git -C "$SEED" add README.md
git -C "$SEED" commit -qm "docs: update readme"
git -C "$SEED" push -q origin main
NEW2_SHA=$(git -C "$SEED" rev-parse HEAD)

: > "$CALLS"
if "$ROOT/bin/lerp-update" --no-restart --yes < /dev/null > "$OUT" 2>&1; then
    ok "non-TTY with --yes exits 0"
else
    not_ok "non-TTY with --yes exits 0 (exit $?)" "$OUT"
fi
check_contains "non-TTY --yes prints incoming commit" "docs: update readme"
check_contains "non-TTY --yes prints diff stat" "README.md"
check_absent "non-TTY --yes omits sensitive-file notice when unchanged" "Notice: incoming update modifies"
check_contains "non-TTY --yes reports updated HEAD" "Updated to $NEW2_SHA"
check_eq "non-TTY --yes advances checkout HEAD" "$(git -C "$REPO" rev-parse HEAD)" "$NEW2_SHA"
check_contains "non-TTY --yes runs install.sh" "install --skip-deps --no-start v2" "$CALLS"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
