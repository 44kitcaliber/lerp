#!/bin/sh
# Behavioural test for displays.json loading in config/hypr/hyprland.lua.
set -eu

root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-hypr-displays.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
command -v lua >/dev/null 2>&1 || { echo "hypr-displays-lua: skipped (no lua)"; exit 0; }

mkdir -p "$tmp/config/hypr/conf.d" "$tmp/config/lerp" "$tmp/state" "$tmp/bin" "$tmp/home"
cp "$root/config/hypr/hyprland.lua" "$tmp/config/hypr/hyprland.lua"
cp "$root/config/hypr/lerp-paths.lua" "$tmp/config/hypr/lerp-paths.lua"
cp "$root/config/hypr/conf.d/00-monitors.lua" "$tmp/config/hypr/conf.d/00-monitors.lua"

# Minimal stub lerp.lua so hyprland.lua exercises its own display loader cleanly.
printf -- '-- stub\n' >"$tmp/config/hypr/lerp.lua"

cat >"$tmp/harness.lua" <<'LUA'
local calls = {}
local real_require = require
function require(mod)
    if mod:match("%*%.lua$") then
        local dir = mod:gsub("/%*%.lua$", "")
        dofile(dir .. "/00-monitors.lua")
        return
    end
    if mod:match("%.lua$") then
        dofile(mod)
        return
    end
    return real_require(mod)
end

hl = {
    dsp = {
        exec_cmd = function(s) return { kind = "exec", value = s } end,
        global = function(s) return { kind = "global", value = s } end,
    },
    version = function() return "0.57.0" end,
    get_loaded_plugins = function() return {} end,
    get_config = function() return nil end,
    on = function() end,
    env = function() end,
    exec_cmd = function() end,
    bind = function() end,
    config = function() end,
    layer_rule = function() end,
    monitor = function(tbl)
        calls[#calls + 1] = tbl
    end,
}

dofile(assert(arg[1]))
for _, c in ipairs(calls) do
    print(string.format("%s\t%s\t%s\t%s",
        tostring(c.output or ""), tostring(c.mode or ""),
        tostring(c.position or ""), tostring(c.scale or "")))
end
LUA

run_case() {
    HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/config" XDG_STATE_HOME="$tmp/state" \
        XDG_BIN_HOME="$tmp/bin" lua "$tmp/harness.lua" "$tmp/config/hypr/hyprland.lua"
}

fail() { printf 'hypr-displays-lua: FAIL: %s\n' "$1" >&2; exit 1; }

# 1. Missing displays.json leaves only the wildcard 00-monitors.lua rule.
out=$(run_case)
[ "$out" = "$(printf '\thighres\tauto\tauto')" ] || fail "missing displays.json produced unexpected rules: $out"

# 2. Valid displays.json applies saved outputs (fractional scale, keywords, fallbacks) and rejects invalid/current modes.
cat >"$tmp/config/lerp/displays.json" <<'JSON'
{
  "primary": "DP-1",
  "modes": {
    "DP-1": "2560x1440@143.9Hz",
    "DP-2": " preferred ",
    "DP-3": "current",
    "DP-4": "1920x1080@60",
    "DP-5": "not-a-mode",
    "DP-6": "1920x1080@60.00"
  },
  "geometry": {
    "DP-1": { "pos": "1920x0", "scale": 1.6 },
    "DP-4": { "pos": "bad-pos", "scale": 0 },
    "DP-6": { "pos": "-1920x-100", "scale": 1.25 }
  }
}
JSON

out=$(run_case)
expected=$(printf '\thighres\tauto\tauto\nDP-1\t2560x1440@143.90\t1920x0\t1.6\nDP-2\tpreferred\tauto\t1\nDP-4\t1920x1080@60.00\tauto\t1\nDP-6\t1920x1080@60.00\t-1920x-100\t1.25')
[ "$out" = "$expected" ] || fail "valid displays.json mismatch:
expected:
$expected
got:
$out"

# 3. Corrupt JSON or non-object JSON must never break hyprland.lua.
for bad_json in '{ broken' '[]' 'null' '42' ''; do
    printf '%s' "$bad_json" >"$tmp/config/lerp/displays.json"
    out=$(run_case)
    [ "$out" = "$(printf '\thighres\tauto\tauto')" ] || fail "bad JSON ($bad_json) produced unexpected rules: $out"
done

# 4. User block runs after saved displays so manual overrides still win.
cat >"$tmp/config/lerp/displays.json" <<'JSON'
{
  "modes": { "DP-1": "2560x1440@144.00" },
  "geometry": { "DP-1": { "pos": "0x0", "scale": 1.6 } }
}
JSON
printf '\nhl.monitor({ output = "DP-1", mode = "2560x1440@144", position = "0x0", scale = 1.25 })\n' \
    >>"$tmp/config/hypr/hyprland.lua"
out=$(run_case)
last=$(printf '%s\n' "$out" | tail -n 1)
[ "$last" = "$(printf 'DP-1\t2560x1440@144\t0x0\t1.25')" ] || fail "user block did not run after displays.json: $out"

echo "hypr-displays-lua: ok"
