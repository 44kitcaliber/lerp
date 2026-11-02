#!/bin/sh
# Behavioural test for config/hypr/lerp.lua: temporary XDG tree, stub `hl`
# recording binds/dispatches/launches. No compositor, hyprctl, qs or wrapper run.
set -eu

root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-hypr-lerp.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
fail=0
bad() { printf 'FAIL: %s\n' "$*" >&2; fail=1; }
command -v lua >/dev/null 2>&1 || { echo "hypr-lerp-lua: skipped (no lua)"; exit 0; }
shquote() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

mkdir -p "$tmp/config/hypr" "$tmp/state" "$tmp/bin" "$tmp/home"
cp "$root/config/hypr/lerp.lua" "$tmp/config/hypr/lerp.lua"
cat >"$tmp/config/hypr/lerp-paths.lua" <<'LUA'
local home = os.getenv("HOME") or ""
local cfg = os.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
local bin = os.getenv("XDG_BIN_HOME") or (home .. "/.local/bin")
local p = {}
function p.config(rel) return cfg .. "/" .. rel end
function p.bin(name) return bin .. "/" .. name end
return p
LUA

cat >"$tmp/harness.lua" <<'LUA'
local rec = assert(os.getenv("REC"))
local mode = os.getenv("QUERY") or "absent"
local module = assert(arg[1])
local counts = { bind = 0, unbind = 0, launch = 0, dispatch = 0, query = 0 }
local function put(p, s)
    local f = assert(io.open(rec .. "/" .. p, "w"))
    f:write(s)
    f:close()
end
local ops = assert(io.open(rec .. "/ops", "w"))
local queries = assert(io.open(rec .. "/queries", "w"))
local phase, start_cb, binds = "load", nil, {}
local function flags(o)
    local t = {}
    for _, k in ipairs({ "locked", "repeating", "release", "non_consuming" }) do
        if o and o[k] then t[#t + 1] = k end
    end
    return table.concat(t, " ")
end
hl = { dsp = {} }
function hl.exec_cmd(s) counts.launch = counts.launch + 1; put("launch." .. counts.launch, s) end
function hl.on(e, f) assert(e == "hyprland.start" and not start_cb); start_cb = f end
function hl.dsp.global(n) return { kind = "global", value = n } end
function hl.dsp.exec_cmd(s) return { kind = "exec", value = s } end
function hl.bind(c, t, o)
    counts.bind = counts.bind + 1
    local kind, value = "fn", ""
    if type(t) ~= "function" then kind, value = t.kind, t.value end
    ops:write("bind\t" .. c .. "\t" .. kind .. "\t" .. flags(o) .. "\t" .. value .. "\n")
    binds[#binds + 1] = t
end
function hl.unbind(c) counts.unbind = counts.unbind + 1; ops:write("unbind\t" .. c .. "\n") end
function hl.dispatch(t) counts.dispatch = counts.dispatch + 1; ops:write("dispatch\t" .. t.kind .. "\t" .. t.value .. "\n") end
if mode ~= "absent" then
    assert(mode == "true" or mode == "false", "bad QUERY mode")
    local yes = mode == "true"
    hl.global_shortcut_registered = function(appid, name)
        counts.query = counts.query + 1
        queries:write(phase .. "\t" .. appid .. "\t" .. name .. "\n")
        return yes
    end
end
dofile(module)
put("phase-load", string.format("%d %d %d %d %d\n", counts.launch, counts.bind,
    counts.dispatch, counts.query, start_cb and 1 or 0))
phase = "start"
start_cb()
put("phase-start", string.format("%d %d\n", counts.launch, counts.dispatch))
phase = "pressed"
for _, t in ipairs(binds) do if type(t) == "function" then t() end end
put("phase-press", string.format("%d %d\n", counts.launch, counts.dispatch))
ops:close()
queries:close()
LUA

cat >"$tmp/shell-binds.tsv" <<'EOF'
SUPER + Z;global;;lerp:settings
SUPER + V;global;;lerp:clipboard
SUPER + period;global;;lerp:emoji
SUPER + Space;global;;lerp:spotlight
ALT + TAB;global;;lerp:switcher-next
ALT + SHIFT + TAB;global;;lerp:switcher-prev
CTRL + ALT + W;global;;lerp:wallpapers
PRINT;global;;lerp:screenshot-region
ALT_L;global;release non_consuming;lerp:switcher-commit
EOF
cat >"$tmp/hardware.tsv" <<'EOF'
XF86AudioRaiseVolume;hardware-volume-up;volumeUp;wpctl set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+;locked repeating
XF86AudioLowerVolume;hardware-volume-down;volumeDown;wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-;locked repeating
XF86AudioMute;hardware-mute;mute;wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle;locked
XF86AudioMicMute;hardware-mic-mute;micMute;wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle;locked
XF86MonBrightnessUp;hardware-brightness-up;brightnessUp;brightnessctl -q -c backlight set 5%+ 2>/dev/null || ddcutil setvcp 10 + 5;locked repeating
XF86MonBrightnessDown;hardware-brightness-down;brightnessDown;brightnessctl -q -n1 -c backlight set 5%- 2>/dev/null || ddcutil setvcp 10 - 5;locked repeating
XF86KbdBrightnessUp;hardware-keyboard-up;keyboardUp;brightnessctl -q -d '*kbd_backlight*' set 10%+;locked repeating
XF86KbdBrightnessDown;hardware-keyboard-down;keyboardDown;brightnessctl -q -d '*kbd_backlight*' set 10%-;locked repeating
EOF
cat >"$tmp/media.tsv" <<'EOF'
XF86AudioPlay;lerp:media-play-pause
XF86AudioPause;lerp:media-pause
XF86AudioNext;lerp:media-next
XF86AudioPrev;lerp:media-previous
EOF

want_log="$tmp/state/lerp/autostart.log"
rec=
run_mode() { # mode
    rec="$tmp/rec-$1"
    mkdir -p "$rec"
    if ! HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/config" XDG_STATE_HOME="$tmp/state" \
         XDG_BIN_HOME="$tmp/bin" REC="$rec" QUERY="$1" \
         lua "$tmp/harness.lua" "$tmp/config/hypr/lerp.lua" >"$rec/out" 2>"$rec/err"; then
        cat "$rec/err" >&2
        bad "mode $1: module failed to load/run"
        return 1
    fi
}
check_phases() { # mode
    read -r ll lb ld lq ls <"$rec/phase-load"
    [ "$ll" -eq 0 ] || bad "$1: load launched a service"
    [ "$lb" -eq 22 ] || bad "$1: load bound $lb chords, want 22"
    [ "$ld" -eq 0 ] || bad "$1: load dispatched"
    [ "$lq" -eq 0 ] || bad "$1: load queried registration"
    [ "$ls" -eq 1 ] || bad "$1: hyprland.start not registered"
    read -r sl sd <"$rec/phase-start"
    [ "$sl" -eq 5 ] || bad "$1: start fired $sl launches, want 5"
    [ "$sd" -eq 0 ] || bad "$1: start callback dispatched"
    read -r pl pd <"$rec/phase-press"
    [ "$pl" -eq 5 ] || bad "$1: presses launched a process"
    [ "$pd" -eq 8 ] || bad "$1: eight presses gave $pd dispatches"
}

check_launches() { # mode
    [ -f "$rec/launch.1" ] && [ -f "$rec/launch.5" ] || { bad "$1: missing launches"; return; }
    l1=$(cat "$rec/launch.1")
    case $l1 in
        "sh -c '"*) ;;
        *) bad "$1: launch 1 is not sh -c <wrapper>"; return ;;
    esac
    body=${l1#"sh -c '"}
    wrapper=${body%%"'"*}
    wq=$(shquote "$wrapper")
    for frag in 'mkdir -p "${1%/*}"' '/bin/sh -c "$2" 2>&1' \
        'autostart: %s failed (exit %s)' '>> "$1"' \
        'notify-send -a Lerp "Autostart: $0 failed" "$out"' 'exit "$code"'; do
        case $wrapper in *"$frag"*) ;; *) bad "$1: wrapper lacks: $frag" ;; esac
    done
    { printf '%s@%s@%s\n' 1 scale-fix "sh $(shquote "$tmp/bin/lerp-scale-fix")"
    printf '%s@%s@%s\n' 2 wallpaper-daemon "awww-daemon"
    printf '%s@%s@%s\n' 3 fcitx5 "command -v fcitx5 >/dev/null 2>&1 || exit 0; fcitx5 -d >/dev/null 2>&1"
    printf '%s@%s@%s\n' 4 sleep-lock-hook "sh $(shquote "$tmp/config/quickshell/LerpLock/enable-sleep-lock.sh")"
    printf '%s@%s@%s\n' 5 lerp-start "sh $(shquote "$tmp/bin/lerp-start")"
} >"$tmp/launches.tsv"
    while IFS='@' read -r n name cmd; do
        t=$(cat "$rec/launch.$n")
        case $t in "sh -c $wq "*) ;; *) bad "$1: launch $n wrapper differs"; continue ;; esac
        r=${t#"sh -c $wq "}
        case $r in "'$name'"*) ;; *) bad "$1: launch $n name is not $name"; continue ;; esac
        r=${r#"'$name'"}
        case $r in " '$want_log' "*) ;; *) bad "$1: launch $n log path differs"; continue ;; esac
        r=${r#" '$want_log' "}
        [ "$r" = "$(shquote "$cmd")" ] || bad "$1: launch $n command text differs"
    done <"$tmp/launches.tsv"
    [ "$(ls "$rec"/launch.* | wc -l)" -eq 5 ] || bad "$1: not exactly five launches"
}
check_binds() {
    { while IFS=';' read -r c k fl v; do printf '%s\t%s\t%s\t%s\n' "$c" "$k" "$fl" "$v"; done <"$tmp/shell-binds.tsv"
      printf 'SUPER + L\texec\t\tsh %s\n' "$(shquote "$tmp/config/quickshell/LerpLock/lock-via-ipc.sh")"
      while IFS=';' read -r c n a f fl; do printf '%s\tfn\t%s\t\n' "$c" "$fl"; done <"$tmp/hardware.tsv"
      while IFS=';' read -r c v; do printf '%s\tglobal\tlocked\t%s\n' "$c" "$v"; done <"$tmp/media.tsv"
    } >"$tmp/expected-binds"
    awk -F'\t' '$1 == "bind" { print $2 "\t" $3 "\t" $4 "\t" $5 }' "$rec/ops" >"$rec/binds"
    diff -u "$tmp/expected-binds" "$rec/binds" >"$rec/bind.diff" 2>&1 ||
        { cat "$rec/bind.diff" >&2; bad "chords, flags or targets differ"; }
    [ "$(awk -F'\t' '$1 == "unbind"' "$rec/ops" | wc -l)" -eq 12 ] || bad "want 12 unbinds"
    awk -F'\t' '
        { if ($1 == "bind" && $2 ~ /^XF86/ && prev != "unbind\t" $2) {
              print "no removal before " $2; b = 1 } prev = $0 }
        END { exit b }' "$rec/ops" >"$rec/ops.bad" 2>&1 ||
        { cat "$rec/ops.bad" >&2; bad "removal does not precede every hardware/media bind"; }
}
check_presses() { # mode
    : >"$tmp/want-dispatch"
    while IFS=';' read -r c name action fallback fl; do
        case $1 in
            absent) printf 'exec\t%s\n' "sh -c $(shquote "qs -c Lerp ipc call hardware $action >/dev/null 2>&1 || $fallback")" ;;
            true) printf 'global\t%s\n' "lerp:$name" ;;
            false) printf 'exec\t%s\n' "$fallback" ;;
        esac
    done <"$tmp/hardware.tsv" >>"$tmp/want-dispatch"
    awk -F'\t' '$1 == "dispatch" { print $2 "\t" $3 }' "$rec/ops" >"$rec/dispatches"
    diff -u "$tmp/want-dispatch" "$rec/dispatches" >"$rec/dispatch.diff" 2>&1 ||
        { cat "$rec/dispatch.diff" >&2; bad "$1: hardware press paths differ"; }
    if [ "$1" = absent ]; then
        [ ! -s "$rec/queries" ] || bad "absent: registration query must not exist"
    else
        [ "$(wc -l <"$rec/queries")" -eq 8 ] || bad "$1: query not run once per press"
        awk -F'\t' '$1 != "pressed" || $2 != "lerp" { b = 1 } END { exit b }' "$rec/queries" ||
            bad "$1: query ran at load or with wrong appid"
        cut -f3 "$rec/queries" >"$rec/query-names"
        cut -d';' -f2 "$tmp/hardware.tsv" >"$tmp/hw-names"
        cmp -s "$tmp/hw-names" "$rec/query-names" || bad "$1: query names differ"
    fi
}
if run_mode absent; then
    check_phases absent; check_launches absent; check_binds; check_presses absent
fi
for mode in true false; do
    if run_mode "$mode"; then
        check_phases "$mode"; check_launches "$mode"; check_presses "$mode"
    fi
done
[ ! -e "$tmp/state/lerp" ] || bad "load created the log directory"
[ "$fail" -eq 0 ] && echo "hypr-lerp-lua: ok"
exit "$fail"
