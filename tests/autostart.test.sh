#!/bin/sh
# Hyprland autostart: every service still starts, and the first failure is
# logged/shown instead of silently swallowed.
#
# The real config/hypr/lerp.lua is loaded with a fake `hl` API. Each
# captured hl.exec_cmd is then executed with a fake XDG_BIN_HOME, so this proves
# both the Lua wiring and the shell runner. No compositor, no real services.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo=$(CDPATH='' cd -- "$here/.." && pwd)

lua=""
for candidate in lua lua5.4 lua5.3 luajit; do
    if command -v "$candidate" >/dev/null 2>&1; then lua=$candidate; break; fi
done
[ -n "$lua" ] || { echo "autostart: Lua interpreter is required" >&2; exit 1; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-autostart.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM

export HOME="$tmp/home"
export XDG_CONFIG_HOME="$tmp/config"
export XDG_STATE_HOME="$tmp/state"
export XDG_BIN_HOME="$tmp/bin"
export XDG_DATA_HOME="$tmp/data"
export XDG_CACHE_HOME="$tmp/cache"
mkdir -p "$HOME" "$XDG_CONFIG_HOME/hypr" "$XDG_STATE_HOME" "$XDG_BIN_HOME" \
    "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$XDG_CONFIG_HOME/quickshell/LerpLock"

cp "$repo/config/hypr/lerp-paths.lua" "$XDG_CONFIG_HOME/hypr/lerp-paths.lua"

marker="$tmp/ran"
notify_log="$tmp/notify.log"
cat >"$XDG_BIN_HOME/lerp-scale-fix" <<'SH'
#!/bin/sh
echo "scale fix failed" >&2
exit 2
SH
cat >"$XDG_BIN_HOME/lerp-start" <<SH
#!/bin/sh
echo "lerp-start" >> "$marker"
exit 0
SH
cat >"$XDG_BIN_HOME/awww-daemon" <<SH
#!/bin/sh
echo "awww-daemon" >> "$marker"
exit 0
SH
cat >"$XDG_BIN_HOME/notify-send" <<SH
#!/bin/sh
printf '%s\n' "\$*" >> "$notify_log"
exit 0
SH
cat >"$XDG_CONFIG_HOME/quickshell/LerpLock/enable-sleep-lock.sh" <<SH
#!/bin/sh
echo "sleep-lock" >> "$marker"
exit 0
SH
chmod 755 "$XDG_BIN_HOME"/* "$XDG_CONFIG_HOME/quickshell/LerpLock/enable-sleep-lock.sh"
: >"$marker"
: >"$notify_log"

# Captured startup commands may only see the fixtures and the launcher tools.
# In particular, a real fcitx5 on the host must stay invisible to the runner.
for tool in sh mkdir date; do
    ln -s "$(command -v "$tool")" "$XDG_BIN_HOME/$tool"
done

commands="$tmp/commands"
mkdir -p "$commands"
cat >"$tmp/driver.lua" <<'LUA'
local captured = {}
local handlers = {}
hl = {
    on = function(name, fn) handlers[name] = fn end,
    exec_cmd = function(command) captured[#captured + 1] = command end,
    bind = function() end,
    unbind = function() end,
    dsp = {
        exec_cmd = function(command) return command end,
        global = function(name) return name end,
    },
}
dofile(arg[1])
assert(handlers["hyprland.start"], "lerp.lua did not register hyprland.start")
handlers["hyprland.start"]()
assert(#captured == 5, "expected five independent autostart commands, got " .. #captured)
for index, command in ipairs(captured) do
    assert(command:match("^sh %-c "), "autostart command is not wrapped: " .. command)
    local file = assert(io.open(string.format("%s/cmd.%d", arg[2], index), "w"))
    file:write(command)
    file:close()
end
LUA

"$lua" "$tmp/driver.lua" "$repo/config/hypr/lerp.lua" "$commands"

# One numbered file per command keeps a multi-line wrapper in one record; run
# each exactly as Hyprland would hand it to a shell.
for command_file in "$commands"/cmd.*; do
    PATH="$XDG_BIN_HOME" sh -c "$(cat "$command_file")" || true
done

fail=0
check() {
    if eval "$2"; then
        printf 'ok - %s\n' "$1"
    else
        printf 'not ok - %s\n' "$1" >&2
        fail=1
    fi
}

check_fixed() {
    if grep -Fq -- "$2" "$3"; then
        printf 'ok - %s\n' "$1"
    else
        printf 'not ok - %s\n' "$1" >&2
        fail=1
    fi
}

log="$XDG_STATE_HOME/lerp/autostart.log"
check "autostart log is written" "[ -f \"$log\" ]"
check "first failure is logged with its command" \
    "grep -q 'autostart: scale-fix failed (exit 2)' \"$log\""
check "failure output is preserved" "grep -q 'scale fix failed' \"$log\""
check "failure is reported with notify-send" \
    "grep -q 'Autostart: scale-fix failed' \"$notify_log\""
check "services after the failure still start" "grep -q lerp-start \"$marker\""
check "the wallpaper daemon still starts" "grep -q awww-daemon \"$marker\""
check "the sleep-lock hook still runs" "grep -q sleep-lock \"$marker\""
check "a missing optional fcitx5 is not a failure" "! grep -q fcitx5 \"$log\""

# Source invariants: the wrapper is still one detached command per service.
lua_file="$repo/config/hypr/lerp.lua"
check "autostart helper exists" "grep -q 'local function autostart' \"$lua_file\""
check "autostart uses a state log" \
    "grep -q 'autostart_log = state_home' \"$lua_file\""
check_fixed "autostart logs to the shell log" '>> "$1"' "$lua_file"
check "autostart never waits for the whole list" \
    "! grep -Eq 'os\\.execute|io\\.popen' \"$lua_file\""

[ "$fail" -eq 0 ] || exit 1
echo "autostart: ok"
