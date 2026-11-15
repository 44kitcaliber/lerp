#!/bin/sh
# Sandboxed tests for bin/lerp-reload (and bin/lerp-start LERP_NAME fallback).
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
BASE=$(CDPATH='' cd -- "$ROOT/../base" 2>/dev/null && pwd || true)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-reload-suite.XXXXXX")
PROC_TABLE=$TMP/proc.table
: > "$PROC_TABLE"

PASS=0
FAIL=0

ok() {
    PASS=$((PASS + 1))
    printf 'ok %d - %s\n' "$PASS" "$1"
}

not_ok() {
    FAIL=$((FAIL + 1))
    printf 'not ok %d - %s\n' "$((PASS + FAIL))" "$1" >&2
    if [ "$#" -gt 1 ] && [ -f "$2" ]; then
        sed 's/^/    /' "$2" >&2
    fi
}

cleanup_procs() {
    if [ -f "$PROC_TABLE" ]; then
        while IFS='|' read -r pid _rest; do
            [ -n "$pid" ] || continue
            kill -KILL "$pid" 2>/dev/null || :
        done < "$PROC_TABLE"
        while IFS='|' read -r pid _rest; do
            [ -n "$pid" ] || continue
            wait "$pid" 2>/dev/null || :
        done < "$PROC_TABLE"
    fi
    : > "$PROC_TABLE"
}

cleanup() {
    cleanup_procs
    rm -rf "$TMP"
}
trap cleanup EXIT INT TERM

is_live_pid() {
    p=$1
    kill -0 "$p" 2>/dev/null || return 1
    [ -r "/proc/$p/stat" ] || return 1
    case "$(cat "/proc/$p/stat" 2>/dev/null || :)" in
        *") Z "*) return 1 ;;
    esac
    return 0
}

wait_for_file() {
    wf=$1
    wi=0
    while [ ! -s "$wf" ] && [ "$wi" -lt 200 ]; do
        wi=$((wi + 1))
        /bin/sleep 0.01
    done
    [ -s "$wf" ]
}

export HOME="$TMP/home"
export XDG_CONFIG_HOME="$TMP/config"
export XDG_DATA_HOME="$TMP/data"
export XDG_STATE_HOME="$TMP/state"
export XDG_BIN_HOME="$TMP/xdg-bin"
export XDG_CACHE_HOME="$TMP/cache"
export XDG_RUNTIME_DIR="$TMP/runtime"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" \
    "$XDG_BIN_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR" "$TMP/bin" "$TMP/sandbox-bin"
chmod 700 "$XDG_RUNTIME_DIR"
unset HYPRLAND_INSTANCE_SIGNATURE 2>/dev/null || true

export PROC_TABLE
export EVENTS="$TMP/events.log"
export CALLS="$TMP/calls.log"
export RELAUNCH_LOG="$TMP/relaunch.log"

# Fake binaries first on PATH; never touch real qs, hyprctl, pgrep, or /run/user.
cat > "$TMP/bin/pgrep" <<'EOF'
#!/bin/sh
set -eu
uid=""
pattern=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -u) uid=$2; shift 2 ;;
        -f) pattern=$2; shift 2 ;;
        *) shift ;;
    esac
done

matched=""
while IFS='|' read -r pid cmdline; do
    [ -n "$pid" ] || continue
    kill -0 "$pid" 2>/dev/null || continue
    [ -r "/proc/$pid/stat" ] || continue
    case "$(cat "/proc/$pid/stat" 2>/dev/null || :)" in
        *") Z "*) continue ;;
    esac
    if printf '%s\n' "$cmdline" | grep -Eq -- "$pattern"; then
        matched="${matched:+$matched }$pid"
    fi
done < "$PROC_TABLE"

if [ -n "${CALLS:-}" ]; then
    printf 'pgrep|%s|%s\n' "$pattern" "$matched" >> "$CALLS"
fi

if [ -n "$matched" ]; then
    for pid in $matched; do
        printf '%s\n' "$pid"
    done
    exit 0
fi
exit 1
EOF

cat > "$TMP/bin/sleep" <<'EOF'
#!/bin/sh
if [ -n "${CALLS:-}" ]; then
    printf 'sleep|%s\n' "$*" >> "$CALLS"
fi
if [ -n "${FAIL_SLEEP_ON:-}" ] && [ "${1:-}" = "$FAIL_SLEEP_ON" ]; then
    exit 1
fi
/bin/sleep 0.01
EOF

cat > "$TMP/bin/setsid" <<'EOF'
#!/bin/sh
if [ -n "${CALLS:-}" ]; then
    printf 'setsid|%s\n' "$*" >> "$CALLS"
fi
exec "$@"
EOF

cat > "$TMP/bin/hyprctl" <<'EOF'
#!/bin/sh
if [ -n "${CALLS:-}" ]; then
    printf 'hyprctl|%s\n' "$*" >> "$CALLS"
fi
case "$*" in
    version) exit "${FAKE_HYPRCTL_VERSION:-1}" ;;
    reload|"reload config-only") exit "${FAKE_HYPRCTL_RELOAD:-0}" ;;
    *) exit 2 ;;
esac
EOF

# Sandbox-only fake qs and fake supervisor (lerp-start).
cat > "$TMP/sandbox-bin/qs" <<'EOF'
#!/bin/sh
if [ "${FAKE_QS_IGNORE_TERM:-0}" = 1 ]; then
    trap '' TERM
else
    trap 'printf "qs:term:%s\n" "$$" >> "$EVENTS"; exit 0' TERM
fi
printf 'qs:start:%s:%s\n' "$$" "$*" >> "$EVENTS"
i=0
while [ "$i" -lt 2000 ]; do
    i=$((i + 1))
    /bin/sleep 0.02
done
EOF

cat > "$TMP/sandbox-bin/lerp-start" <<'EOF'
#!/bin/sh
cfg=${1:-Lerp}
if [ "${FAKE_SUP_IGNORE_TERM:-0}" = 1 ]; then
    trap '' TERM
else
    trap 'printf "sup:term:%s\n" "$$" >> "$EVENTS"; exit 0' TERM
fi
printf 'sup:start:%s:%s\n' "$$" "$cfg" >> "$EVENTS"
while :; do
    "$TMP_ROOT/sandbox-bin/qs" -c "$cfg" &
    qpid=$!
    printf '%s|%s/sandbox-bin/qs -c %s\n' "$qpid" "$TMP_ROOT" "$cfg" >> "$PROC_TABLE"
    printf '%s\n' "$qpid" > "$TMP_ROOT/last_qs.pid"
    set +e
    wait "$qpid"
    rc=$?
    set -e
    case "$rc" in
        0|130|143) exit 0 ;;
    esac
    printf 'sup:respawn:%s:%s\n' "$$" "$rc" >> "$EVENTS"
    /bin/sleep 0.02
done
EOF

cat > "$TMP/xdg-bin/lerp-start" <<'EOF'
#!/bin/sh
printf 'relaunch:%s\n' "$*" >> "$RELAUNCH_LOG"
EOF

chmod 755 "$TMP/bin/"* "$TMP/sandbox-bin/"* "$TMP/xdg-bin/lerp-start"

export PATH="$TMP/bin:$PATH"
export TMP_ROOT="$TMP"

reset_case() {
    cleanup_procs
    : > "$EVENTS"
    : > "$CALLS"
    rm -f "$RELAUNCH_LOG" "$TMP/last_qs.pid" "$TMP/out" "$TMP/err"
    unset FAIL_SLEEP_ON 2>/dev/null || true
    unset HYPRLAND_INSTANCE_SIGNATURE 2>/dev/null || true
    rm -rf "$XDG_RUNTIME_DIR/hypr"
}

start_fake_supervisor() {
    cfg=${1:-Lerp}
    sh "$TMP/sandbox-bin/lerp-start" "$cfg" &
    sup_pid=$!
    printf '%s|sh %s/sandbox-bin/lerp-start %s\n' "$sup_pid" "$TMP" "$cfg" >> "$PROC_TABLE"
    wait_for_file "$TMP/last_qs.pid" || {
        echo "fake supervisor failed to spawn qs" >&2
        exit 1
    }
    qs_pid=$(cat "$TMP/last_qs.pid")
}

start_fake_qs() {
    cfg=${1:-Lerp}
    "$TMP/sandbox-bin/qs" -c "$cfg" &
    qs_pid=$!
    printf '%s|%s/sandbox-bin/qs -c %s\n' "$qs_pid" "$TMP" "$cfg" >> "$PROC_TABLE"
    /bin/sleep 0.03
}

# ── (a) Unreachable Hyprland IPC aborts without stopping shell/supervisor ────

reset_case
FAKE_HYPRCTL_VERSION=1
FAKE_SUP_IGNORE_TERM=0
FAKE_QS_IGNORE_TERM=0
export FAKE_HYPRCTL_VERSION FAKE_SUP_IGNORE_TERM FAKE_QS_IGNORE_TERM LERP_NAME=Lerp
start_fake_supervisor Lerp

if "$ROOT/bin/lerp-reload" >"$TMP/out" 2>"$TMP/err"; then
    not_ok "unreachable IPC exits non-zero" "$TMP/out"
else
    ok "unreachable IPC exits non-zero"
fi

if grep -q 'Hyprland IPC is not reachable' "$TMP/out"; then
    ok "unreachable IPC explains failure"
else
    not_ok "unreachable IPC explains failure" "$TMP/out"
fi

if is_live_pid "$sup_pid" && is_live_pid "$qs_pid"; then
    ok "unreachable IPC leaves supervisor and shell running"
else
    not_ok "unreachable IPC leaves supervisor and shell running" "$EVENTS"
fi

if [ ! -e "$RELAUNCH_LOG" ]; then
    ok "unreachable IPC does not relaunch"
else
    not_ok "unreachable IPC does not relaunch" "$RELAUNCH_LOG"
fi

# ── (b) LERP_NAME=Custom passes Custom to lerp-start and targets Custom only ─

reset_case
FAKE_HYPRCTL_VERSION=0
FAKE_HYPRCTL_RELOAD=0
export FAKE_HYPRCTL_VERSION FAKE_HYPRCTL_RELOAD LERP_NAME=Custom
start_fake_qs Custom
custom_pid=$qs_pid
start_fake_qs Lerp
decoy_pid=$qs_pid

if "$ROOT/bin/lerp-reload" >"$TMP/out" 2>"$TMP/err"; then
    ok "LERP_NAME=Custom reload succeeds"
else
    not_ok "LERP_NAME=Custom reload succeeds" "$TMP/out"
fi

if ! is_live_pid "$custom_pid" && is_live_pid "$decoy_pid"; then
    ok "LERP_NAME=Custom stops Custom shell without touching Lerp"
else
    not_ok "LERP_NAME=Custom stops Custom shell without touching Lerp" "$EVENTS"
fi

if wait_for_file "$RELAUNCH_LOG" && grep -qx 'relaunch:Custom' "$RELAUNCH_LOG"; then
    ok "lerp-reload passes Custom to lerp-start"
else
    not_ok "lerp-reload passes Custom to lerp-start" "$RELAUNCH_LOG"
fi

# Also verify bin/lerp-start honors LERP_NAME when called with no positional arg.
reset_case
mkdir -p "$TMP/ls-bin" "$XDG_DATA_HOME/lerp/qml/SettingsCore"
touch "$XDG_DATA_HOME/lerp/qml/SettingsCore/qmldir"
cat > "$TMP/ls-bin/qs" <<'EOF'
#!/bin/sh
printf 'ls-qs:%s\n' "$*" >> "$TMP_ROOT/ls-qs.log"
exit 0
EOF
cat > "$TMP/ls-bin/pgrep" <<'EOF'
#!/bin/sh
exit 1
EOF
cat > "$TMP/ls-bin/hyprctl" <<'EOF'
#!/bin/sh
exit 1
EOF
cat > "$TMP/ls-bin/dbus-update-activation-environment" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$TMP/ls-bin/sleep" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 755 "$TMP/ls-bin/"*

python3 -c '
import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(sys.argv[1])
s.listen(1)
import time
time.sleep(5)
' "$XDG_RUNTIME_DIR/wayland-test" &
ws_pid=$!
printf '%s|python3 wayland-test\n' "$ws_pid" >> "$PROC_TABLE"
wi=0
while [ ! -S "$XDG_RUNTIME_DIR/wayland-test" ] && [ "$wi" -lt 100 ]; do
    wi=$((wi + 1))
    /bin/sleep 0.01
done

if env XDG_BIN_HOME="$TMP/ls-bin" WAYLAND_DISPLAY="$XDG_RUNTIME_DIR/wayland-test" \
    LERP_NAME=Custom "$ROOT/bin/lerp-start" >"$TMP/out" 2>"$TMP/err"; then
    if grep -qx 'ls-qs:-c Custom' "$TMP/ls-qs.log"; then
        ok "bin/lerp-start falls back to LERP_NAME=Custom"
    else
        not_ok "bin/lerp-start falls back to LERP_NAME=Custom" "$TMP/ls-qs.log"
    fi
else
    not_ok "bin/lerp-start falls back to LERP_NAME=Custom" "$TMP/err"
fi

# ── (c1) Stop order: supervisor stopped & gone before qs is signaled ────────

reset_case
FAKE_HYPRCTL_VERSION=0
FAKE_HYPRCTL_RELOAD=0
FAKE_SUP_IGNORE_TERM=0
FAKE_QS_IGNORE_TERM=0
export FAKE_HYPRCTL_VERSION FAKE_HYPRCTL_RELOAD FAKE_SUP_IGNORE_TERM FAKE_QS_IGNORE_TERM LERP_NAME=Lerp
start_fake_supervisor Lerp

if "$ROOT/bin/lerp-reload" >"$TMP/out" 2>"$TMP/err"; then
    ok "normal reload with running supervisor and shell succeeds"
else
    not_ok "normal reload with running supervisor and shell succeeds" "$TMP/out"
fi

if ! is_live_pid "$sup_pid" && ! is_live_pid "$qs_pid"; then
    ok "supervisor and shell both stopped"
else
    not_ok "supervisor and shell both stopped" "$EVENTS"
fi

if ! grep -q '^sup:respawn:' "$EVENTS"; then
    ok "no respawn during normal reload"
else
    not_ok "no respawn during normal reload" "$EVENTS"
fi

order_ok=0
sup_term_line=$(grep -n '^sup:term:' "$EVENTS" | head -n 1 | cut -d: -f1 || true)
qs_term_line=$(grep -n '^qs:term:' "$EVENTS" | head -n 1 | cut -d: -f1 || true)
first_qs_pgrep=$(grep -nE '^pgrep\|.*\(qs\|quickshell\)' "$CALLS" | head -n 1 | cut -d: -f1 || true)
last_sup_pgrep=$(grep -nE '^pgrep\|.*lerp-start' "$CALLS" | tail -n 1 | cut -d: -f1 || true)
if [ -n "$sup_term_line" ] && [ -n "$qs_term_line" ] && [ "$sup_term_line" -lt "$qs_term_line" ] \
    && [ -n "$last_sup_pgrep" ] && [ -n "$first_qs_pgrep" ] && [ "$last_sup_pgrep" -lt "$first_qs_pgrep" ]; then
    order_ok=1
fi
if [ "$order_ok" = 1 ]; then
    ok "supervisor stopped and polled empty before shell queried or signaled"
else
    not_ok "supervisor stopped and polled empty before shell queried or signaled" "$CALLS"
fi

# ── (c2) SIGKILL escalation on both supervisor & qs: no respawn race ────────

reset_case
FAKE_HYPRCTL_VERSION=0
FAKE_HYPRCTL_RELOAD=0
FAKE_SUP_IGNORE_TERM=1
FAKE_QS_IGNORE_TERM=1
export FAKE_HYPRCTL_VERSION FAKE_HYPRCTL_RELOAD FAKE_SUP_IGNORE_TERM FAKE_QS_IGNORE_TERM LERP_NAME=Lerp
start_fake_supervisor Lerp

if "$ROOT/bin/lerp-reload" >"$TMP/out" 2>"$TMP/err"; then
    ok "reload succeeds when supervisor and shell ignore TERM"
else
    not_ok "reload succeeds when supervisor and shell ignore TERM" "$TMP/out"
fi

if ! is_live_pid "$sup_pid" && ! is_live_pid "$qs_pid"; then
    ok "SIGKILL stops unresponsive supervisor and shell"
else
    not_ok "SIGKILL stops unresponsive supervisor and shell" "$TMP/out"
fi

if grep -q 'supervisor did not stop; killing it' "$TMP/out" \
    && grep -q 'shell did not stop; killing it' "$TMP/out"; then
    ok "KILL escalation logged for supervisor and shell"
else
    not_ok "KILL escalation logged for supervisor and shell" "$TMP/out"
fi

if ! grep -q '^sup:respawn:' "$EVENTS"; then
    ok "supervisor killed before qs SIGKILL prevents respawn race"
else
    not_ok "supervisor killed before qs SIGKILL prevents respawn race" "$EVENTS"
fi

last_sup_empty=$(grep -nE '^pgrep\|.*lerp-start.*\|$' "$CALLS" | tail -n 1 | cut -d: -f1 || true)
first_qs_pgrep=$(grep -nE '^pgrep\|.*\(qs\|quickshell\)' "$CALLS" | head -n 1 | cut -d: -f1 || true)
if [ -n "$last_sup_empty" ] && [ -n "$first_qs_pgrep" ] && [ "$last_sup_empty" -lt "$first_qs_pgrep" ]; then
    ok "supervisor polled empty before qs SIGKILL fallback"
else
    not_ok "supervisor polled empty before qs SIGKILL fallback" "$CALLS"
fi

if wait_for_file "$RELAUNCH_LOG" && grep -qx 'relaunch:Lerp' "$RELAUNCH_LOG"; then
    ok "fresh shell launched after SIGKILL cleanup"
else
    not_ok "fresh shell launched after SIGKILL cleanup" "$RELAUNCH_LOG"
fi

# ── (d) Unexpected failure after stopping shell relaunches via EXIT trap ─────

reset_case
FAKE_HYPRCTL_VERSION=0
FAKE_HYPRCTL_RELOAD=0
FAKE_QS_IGNORE_TERM=0
FAIL_SLEEP_ON=0.5
export FAKE_HYPRCTL_VERSION FAKE_HYPRCTL_RELOAD FAKE_QS_IGNORE_TERM FAIL_SLEEP_ON LERP_NAME=Lerp
start_fake_qs Lerp

if "$ROOT/bin/lerp-reload" >"$TMP/out" 2>"$TMP/err"; then
    not_ok "unexpected failure after stop exits non-zero" "$TMP/out"
else
    ok "unexpected failure after stop exits non-zero"
fi

if wait_for_file "$RELAUNCH_LOG" && grep -qx 'relaunch:Lerp' "$RELAUNCH_LOG"; then
    ok "EXIT trap relaunches shell on unexpected mid-reload failure"
else
    not_ok "EXIT trap relaunches shell on unexpected mid-reload failure" "$RELAUNCH_LOG"
fi

# ── (e) Differential check against base snapshot ($B) ───────────────────────

if [ -n "$BASE" ] && [ -f "$BASE/bin/lerp-reload" ]; then
    diff_case() {
        desc=$1
        shift
        reset_case
        set +e
        "$@" "$ROOT/bin/lerp-reload" >"$TMP/w.out" 2>"$TMP/w.err"
        w_rc=$?
        set -e

        reset_case
        set +e
        "$@" "$BASE/bin/lerp-reload" >"$TMP/b.out" 2>"$TMP/b.err"
        b_rc=$?
        set -e

        if [ "$w_rc" = "$b_rc" ] && cmp -s "$TMP/w.out" "$TMP/b.out" && cmp -s "$TMP/w.err" "$TMP/b.err"; then
            ok "diff vs base: $desc"
        else
            printf '    work rc=%s base rc=%s\n' "$w_rc" "$b_rc" >&2
            not_ok "diff vs base: $desc" "$TMP/w.out"
        fi
    }

    run_arg() {
        arg=$1
        script=$2
        "$script" "$arg"
    }

    run_two() {
        a1=$1; a2=$2; script=$3
        "$script" "$a1" "$a2"
    }

    run_no_hyprctl() {
        script=$1
        env PATH="$TMP/no-hyprctl" "$script"
    }

    mkdir -p "$TMP/no-hyprctl"
    for tool in sh id pgrep sleep setsid date mkdir basename grep; do
        tpath=$(command -v "$tool" 2>/dev/null || true)
        [ -n "$tpath" ] && ln -sf "$tpath" "$TMP/no-hyprctl/$tool"
    done

    export FAKE_HYPRCTL_VERSION=0 FAKE_HYPRCTL_RELOAD=0 LERP_NAME=Lerp
    diff_case "--dry-run (Lerp)" run_arg --dry-run
    LERP_NAME=Custom diff_case "--dry-run (Custom)" run_arg --dry-run
    export LERP_NAME=Lerp
    diff_case "--full --dry-run" run_two --full --dry-run
    diff_case "-h usage" run_arg -h
    diff_case "missing hyprctl" run_no_hyprctl
    diff_case "normal reload (no running processes)" sh
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
