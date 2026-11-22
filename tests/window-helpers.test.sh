#!/bin/sh
# Behavioural harness for bin/dock-app-click and bin/hypr-titlebars.
#
# Fake hyprctl / hyprdecor-apply / lerp-reload / notify-send / pgrep run from
# a private PATH shim and log every argv. Fixtures and every write live under
# /tmp/lerp-window-helpers.*. No real compositor, shell, session, state file
# or notification is touched. Asserts argv, bytes and statuses, never source.
set -u
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH='' cd -- "$here/.." && pwd)
fixtures=$here/window-helpers-fixtures
dock=$root/bin/dock-app-click
titlebars=$root/bin/hypr-titlebars
sh_bin=$(command -v sh) || {
    echo "window-helpers: sh not found" >&2
    exit 1
}
for _b4_tool in "$dock" "$titlebars"; do
    [ -f "$_b4_tool" ] || {
        printf 'window-helpers: missing helper: %s\n' "$_b4_tool" >&2
        exit 1
    }
done
for _b4_tool in jq awk sed tr cmp od find grep wc; do
    command -v "$_b4_tool" >/dev/null 2>&1 || {
        printf 'window-helpers: missing test dependency: %s\n' "$_b4_tool" >&2
        exit 1
    }
done

tmp=$(mktemp -d /tmp/lerp-window-helpers.XXXXXX) || exit 1
trap 'rm -rf "$tmp"' EXIT INT TERM
b4_real_path=$PATH

B4_WORK=$tmp/work
mkdir -p "$B4_WORK"
. "$fixtures/helpers.sh"

b4_reset_knobs() {
    B4_HYPRCTL_CLIENTS_STATUS=0
    B4_HYPRCTL_ACTIVEWINDOW_STATUS=0
    B4_HYPRCTL_ACTIVEWORKSPACE_STATUS=0
    B4_HYPRCTL_GETOPTION_STATUS=0
    B4_HYPRCTL_DISPATCH_STATUS=0
    B4_HYPRCTL_DISPATCH_FAIL=
    B4_HYPRCTL_DISPATCH_FAIL_STATUS=1
    B4_APPLY_STATUS=0
    B4_RELOAD_STATUS=0
    B4_NOTIFY_STATUS=0
    B4_NOTIFY_STDOUT=
    export B4_HYPRCTL_CLIENTS_STATUS B4_HYPRCTL_ACTIVEWINDOW_STATUS
    export B4_HYPRCTL_ACTIVEWORKSPACE_STATUS B4_HYPRCTL_GETOPTION_STATUS
    export B4_HYPRCTL_DISPATCH_STATUS B4_HYPRCTL_DISPATCH_FAIL
    export B4_HYPRCTL_DISPATCH_FAIL_STATUS
    export B4_APPLY_STATUS B4_RELOAD_STATUS B4_NOTIFY_STATUS B4_NOTIFY_STDOUT
    unset B4_APPLY_SNAPSHOT
}

b4_clear_logs() {
    for _b4_tool in hyprctl hyprdecor-apply lerp-reload notify-send pgrep events; do
        : >"$B4_LOG/$_b4_tool.calls"
    done
}

b4_new_case() { # name
    B4_CASE=$tmp/$1
    B4_STATE=$B4_CASE/fixtures
    B4_LOG=$B4_CASE/log
    mkdir -p "$B4_CASE/bin" "$B4_CASE/fakehome" "$B4_CASE/xdg-state" "$B4_STATE" "$B4_LOG"
    cp "$fixtures/bin/"* "$B4_CASE/bin/"
    chmod 755 "$B4_CASE/bin/"*
    b4_clear_logs
    b4_reset_knobs
    export B4_CASE B4_STATE B4_LOG
    export HOME="$B4_CASE/fakehome"
    export XDG_STATE_HOME="$B4_CASE/xdg-state"
    export XDG_BIN_HOME="$B4_CASE/bin"
    export PATH="$B4_CASE/bin:$b4_real_path"
}

b4_seed_clients() { cp "$fixtures/json/$1" "$B4_STATE/clients.json"; }
b4_seed_active() { printf '%s\n' "$1" >"$B4_STATE/activewindow.address"; }
b4_seed_workspace() { printf '%s\n' "$1" >"$B4_STATE/activeworkspace.id"; }
b4_seed_bars() { printf '%s\n' "$1" >"$B4_STATE/getoption.out"; }

b4_do_dock() {
    if "$sh_bin" "$dock" "$@" >"$B4_CASE/out" 2>"$B4_CASE/err"; then
        B4_STATUS=0
    else
        B4_STATUS=$?
    fi
}

b4_do_titlebars() {
    if "$sh_bin" "$titlebars" "$@" >"$B4_CASE/out" 2>"$B4_CASE/err"; then
        B4_STATUS=0
    else
        B4_STATUS=$?
    fi
}

# ── dock-app-click ────────────────────────────────────────────────────────
# D1: complete dispatch argv, exactly one dispatch, ordered reads.

b4_new_case d1-native-active
b4_seed_clients clients-native-active.json
b4_seed_active 0xabc
b4_do_dock 0xABC
b4_assert_zero "D1 native active: exit status" "$B4_STATUS"
b4_assert_call_count "D1 native active: exactly three hyprctl calls" "$B4_LOG/hyprctl.calls" 3
b4_assert_call "D1 native active: read clients" "$B4_LOG/hyprctl.calls" 1 hyprctl clients -j
b4_assert_call "D1 native active: read activewindow" "$B4_LOG/hyprctl.calls" 2 hyprctl activewindow -j
b4_assert_call "D1 native active: one minimize argv" "$B4_LOG/hyprctl.calls" 3 hyprctl dispatch \
    'hl.dsp.window.minimize({ action = "set", window = "address:0xabc" })'
b4_assert_call_count "D1 native active: one dispatch" "$B4_LOG/events" 3
b4_assert_empty_file "D1 native active: stdout" "$B4_CASE/out"
b4_assert_empty_file "D1 native active: stderr" "$B4_CASE/err"

b4_new_case d1-native-minimized
b4_seed_clients clients-native-minimized.json
b4_seed_active 0xdef
b4_do_dock 0xABC
b4_assert_zero "D1 native minimized: exit status" "$B4_STATUS"
b4_assert_call_count "D1 native minimized: clients then dispatch" "$B4_LOG/hyprctl.calls" 2
b4_assert_call "D1 native minimized: read clients" "$B4_LOG/hyprctl.calls" 1 hyprctl clients -j
b4_assert_call "D1 native minimized: focus restore argv" "$B4_LOG/hyprctl.calls" 2 hyprctl dispatch \
    'hl.dsp.focus({ window = "address:0xabc" })'

b4_new_case d1-stock-special
b4_seed_clients clients-stock-special.json
b4_seed_active 0xdef
b4_seed_workspace 3
b4_do_dock 0xABC
b4_assert_zero "D1 stock special: exit status" "$B4_STATUS"
b4_assert_call_count "D1 stock special: clients, workspace, dispatch" "$B4_LOG/hyprctl.calls" 3
b4_assert_call "D1 stock special: read clients" "$B4_LOG/hyprctl.calls" 1 hyprctl clients -j
b4_assert_call "D1 stock special: read activeworkspace" "$B4_LOG/hyprctl.calls" 2 hyprctl activeworkspace -j
b4_assert_call "D1 stock special: return argv" "$B4_LOG/hyprctl.calls" 3 hyprctl dispatch \
    'hl.dsp.window.move({ workspace = 3, follow = true, window = "address:0xabc" })'

b4_new_case d1-stock-active
b4_seed_clients clients-stock-active.json
b4_seed_active 0xabc
b4_do_dock 0xABC
b4_assert_zero "D1 stock active: exit status" "$B4_STATUS"
b4_assert_call_count "D1 stock active: clients, activewindow, dispatch" "$B4_LOG/hyprctl.calls" 3
b4_assert_call "D1 stock active: hide argv" "$B4_LOG/hyprctl.calls" 3 hyprctl dispatch \
    'hl.dsp.window.move({ workspace = "special:minimized", follow = false, window = "address:0xabc" })'

# D2: missing/empty address is a true no-op.

b4_new_case d2-no-address
b4_seed_clients clients-native-active.json
b4_seed_active 0xabc
b4_do_dock
b4_assert_zero "D2 no arguments: exit 0" "$B4_STATUS"
b4_assert_no_calls "D2 no arguments: no compositor call" "$B4_LOG/hyprctl.calls"
b4_assert_empty_file "D2 no arguments: empty stdout" "$B4_CASE/out"
b4_assert_empty_file "D2 no arguments: empty stderr" "$B4_CASE/err"
b4_do_dock ""
b4_assert_zero "D2 empty address: exit 0" "$B4_STATUS"
b4_assert_no_calls "D2 empty address: no compositor call" "$B4_LOG/hyprctl.calls"
b4_assert_empty_file "D2 empty address: empty stdout" "$B4_CASE/out"
b4_do_dock "" ""
b4_assert_zero "D2 empty key and address: exit 0" "$B4_STATUS"
b4_assert_no_calls "D2 empty key and address: no compositor call" "$B4_LOG/hyprctl.calls"

# D3: extra arguments are ignored; legacy 2-arg form (<key> 0x...) still works.

b4_new_case d3-app-key
b4_seed_clients clients-native-active.json
b4_seed_active 0xabc
b4_do_dock 0xABC ignored extra
b4_assert_zero "D3 extra args: exit status" "$B4_STATUS"
b4_assert_call "D3 extra args: minimize argv" "$B4_LOG/hyprctl.calls" 3 hyprctl dispatch \
    'hl.dsp.window.minimize({ action = "set", window = "address:0xabc" })'
b4_clear_logs
b4_do_dock 'some app key' 0xABC
b4_assert_zero "D3 legacy two-arg form: exit status" "$B4_STATUS"
b4_assert_call_count "D3 legacy two-arg form: same three calls" "$B4_LOG/hyprctl.calls" 3
b4_assert_call "D3 legacy two-arg form: minimize argv" "$B4_LOG/hyprctl.calls" 3 hyprctl dispatch \
    'hl.dsp.window.minimize({ action = "set", window = "address:0xabc" })'

# D4: unknown address still dispatches one focus.

b4_new_case d4-unknown
b4_seed_clients clients-native-active.json
b4_seed_active 0xdef
b4_do_dock 0x999
b4_assert_zero "D4 unknown: exit status" "$B4_STATUS"
b4_assert_call_count "D4 unknown: clients, activewindow, dispatch" "$B4_LOG/hyprctl.calls" 3
b4_assert_call "D4 unknown: no existence check, focus argv" "$B4_LOG/hyprctl.calls" 3 hyprctl dispatch \
    'hl.dsp.focus({ window = "address:0x999" })'

# D5: ASCII-case matching and lowercase dispatch selector.

b4_new_case d5-case
b4_seed_clients clients-uppercase.json
b4_seed_active 0xdef
b4_do_dock 0xabc
b4_assert_zero "D5 lowercase input: exit status" "$B4_STATUS"
b4_assert_call "D5 lowercase input: lowercased selector" "$B4_LOG/hyprctl.calls" 3 hyprctl dispatch \
    'hl.dsp.focus({ window = "address:0xabc" })'
b4_clear_logs
b4_do_dock 0xAbC
b4_assert_zero "D5 mixed-case input: exit status" "$B4_STATUS"
b4_assert_call "D5 mixed-case input: lowercased selector" "$B4_LOG/hyprctl.calls" 3 hyprctl dispatch \
    'hl.dsp.focus({ window = "address:0xabc" })'

# D6: no 0x, whitespace and suffix input do not match; verbatim selector.

b4_new_case d6-not-matching
b4_seed_clients clients-native-active.json
b4_seed_active 0xdef
for _b4_raw in abc ' 0xabc' '0xabc ' 0xabcdef; do
    b4_clear_logs
    b4_do_dock "$_b4_raw"
    b4_assert_zero "D6 [$_b4_raw]: exit status" "$B4_STATUS"
    b4_assert_call_count "D6 [$_b4_raw]: no match path calls" "$B4_LOG/hyprctl.calls" 3
    b4_assert_call "D6 [$_b4_raw]: focus verbatim lowercased input" "$B4_LOG/hyprctl.calls" 3 \
        hyprctl dispatch "hl.dsp.focus({ window = \"address:$_b4_raw\" })"
done

# D7: active stock client with no minimized key moves to the special workspace.

b4_new_case d7-stock-active-absent
b4_seed_clients clients-stock-active.json
b4_seed_active 0xabc
b4_do_dock 0xABC
b4_assert_zero "D7 absent minimized: exit status" "$B4_STATUS"
b4_assert_call "D7 absent minimized: follow=false special move" "$B4_LOG/hyprctl.calls" 3 hyprctl dispatch \
    'hl.dsp.window.move({ workspace = "special:minimized", follow = false, window = "address:0xabc" })'

# D8: null or non-boolean minimized behaves like the stock/unknown state.

b4_new_case d8-unknown-minimized
for _b4_fixture in clients-null-minimized.json clients-string-minimized.json; do
    b4_clear_logs
    b4_seed_clients "$_b4_fixture"
    b4_seed_active 0xabc
    b4_do_dock 0xABC
    b4_assert_zero "D8 $_b4_fixture: exit status" "$B4_STATUS"
    b4_assert_call "D8 $_b4_fixture: stock special move" "$B4_LOG/hyprctl.calls" 3 hyprctl dispatch \
        'hl.dsp.window.move({ workspace = "special:minimized", follow = false, window = "address:0xabc" })'
done

# D9: minimized=true wins over special:minimized and over active.

b4_new_case d9-minimized-special
b4_seed_clients clients-minimized-special.json
b4_seed_active 0xabc
b4_do_dock 0xABC
b4_assert_zero "D9 minimized on special: exit status" "$B4_STATUS"
b4_assert_call_count "D9 minimized on special: no workspace read" "$B4_LOG/hyprctl.calls" 2
b4_assert_call "D9 minimized on special: focus, not move" "$B4_LOG/hyprctl.calls" 2 hyprctl dispatch \
    'hl.dsp.focus({ window = "address:0xabc" })'

# D10: stock special wins over active; follow=true to the active workspace.

b4_new_case d10-stock-special-active
b4_seed_clients clients-stock-special.json
b4_seed_active 0xabc
b4_seed_workspace 5
b4_do_dock 0xABC
b4_assert_zero "D10 stock special active: exit status" "$B4_STATUS"
b4_assert_call_count "D10 stock special active: no activewindow read" "$B4_LOG/hyprctl.calls" 3
b4_assert_call "D10 stock special active: workspace read" "$B4_LOG/hyprctl.calls" 2 hyprctl activeworkspace -j
b4_assert_call "D10 stock special active: return even while active" "$B4_LOG/hyprctl.calls" 3 \
    hyprctl dispatch 'hl.dsp.window.move({ workspace = 5, follow = true, window = "address:0xabc" })'

# D11: active workspace id is emitted verbatim, including negative ids.

b4_new_case d11-negative-workspace
b4_seed_clients clients-stock-special.json
b4_seed_active 0xdef
b4_seed_workspace -3
b4_do_dock 0xABC
b4_assert_zero "D11 negative workspace: exit status" "$B4_STATUS"
b4_assert_call "D11 negative workspace: unquoted -3" "$B4_LOG/hyprctl.calls" 3 hyprctl dispatch \
    'hl.dsp.window.move({ workspace = -3, follow = true, window = "address:0xabc" })'

# D12: dispatch failure propagates, with no retry or second dispatch.

b4_new_case d12-dispatch-fails
b4_seed_clients clients-native-minimized.json
b4_seed_active 0xdef
B4_HYPRCTL_DISPATCH_STATUS=7
b4_do_dock 0xABC
b4_assert_nonzero "D12 dispatch failure: nonzero status" "$B4_STATUS"
b4_assert_call_count "D12 dispatch failure: exactly one attempt" "$B4_LOG/hyprctl.calls" 2
b4_assert_call "D12 dispatch failure: focus attempted" "$B4_LOG/hyprctl.calls" 2 hyprctl dispatch \
    'hl.dsp.focus({ window = "address:0xabc" })'
b4_assert_empty_file "D12 dispatch failure: empty stdout" "$B4_CASE/out"

# D13: unreadable client data never produces a dispatch.

b4_new_case d13-malformed
b4_seed_clients clients-malformed.json
b4_seed_active 0xdef
b4_do_dock 0xabc
b4_assert_nonzero "D13 malformed JSON: nonzero status" "$B4_STATUS"
b4_assert_call_count "D13 malformed JSON: only the clients read" "$B4_LOG/hyprctl.calls" 1
b4_assert_call "D13 malformed JSON: no dispatch" "$B4_LOG/hyprctl.calls" 1 hyprctl clients -j
b4_assert_empty_file "D13 malformed JSON: empty stdout" "$B4_CASE/out"

b4_clear_logs
b4_seed_clients clients-empty.json
: >"$B4_STATE/activewindow.address"
b4_do_dock 0xabc
b4_assert_zero "D13 empty clients array: no-match focus succeeds" "$B4_STATUS"
b4_assert_call "D13 empty clients array: focus argv" "$B4_LOG/hyprctl.calls" 3 hyprctl dispatch \
    'hl.dsp.focus({ window = "address:0xabc" })'

b4_clear_logs
B4_HYPRCTL_CLIENTS_STATUS=1
: >"$B4_STATE/activewindow.address"
b4_do_dock 0xabc
b4_assert_zero "D13 failed clients read: treated as no match" "$B4_STATUS"
b4_assert_call "D13 failed clients read: one focus attempt" "$B4_LOG/hyprctl.calls" 3 hyprctl dispatch \
    'hl.dsp.focus({ window = "address:0xabc" })'
B4_HYPRCTL_CLIENTS_STATUS=0

# D14: no files, no other helper, no reload/eval.

b4_new_case d14-no-side-effects
b4_seed_clients clients-native-active.json
b4_seed_active 0xabc
touch "$B4_CASE/marker"
b4_do_dock 0xABC
b4_assert_zero "D14 side effects: exit status" "$B4_STATUS"
b4_assert_eq "D14 side effects: no files under HOME/XDG_STATE_HOME" "" \
    "$(find "$B4_CASE/fakehome" "$B4_CASE/xdg-state" -type f -newer "$B4_CASE/marker")"
b4_assert_absent "D14 side effects: no title-bar state write" "$B4_CASE/xdg-state/hypr-titlebars"
b4_assert_no_calls "D14 side effects: no apply" "$B4_LOG/hyprdecor-apply.calls"
b4_assert_no_calls "D14 side effects: no lerp-reload" "$B4_LOG/lerp-reload.calls"
b4_assert_no_calls "D14 side effects: no notification" "$B4_LOG/notify-send.calls"
b4_assert_no_calls "D14 side effects: no pgrep" "$B4_LOG/pgrep.calls"
b4_assert_no_match "D14 side effects: no hyprctl reload/eval" 'reload|eval' "$B4_LOG/hyprctl.calls"

# D15: helper-generated stdout is empty on success and on failure.

b4_new_case d15-output
b4_seed_clients clients-native-active.json
b4_seed_active 0xabc
b4_do_dock 0xABC
b4_assert_zero "D15 output success: exit status" "$B4_STATUS"
b4_assert_empty_file "D15 output success: empty stdout" "$B4_CASE/out"
b4_clear_logs
b4_seed_clients clients-native-minimized.json
B4_HYPRCTL_DISPATCH_STATUS=1
b4_do_dock 0xABC
b4_assert_nonzero "D15 output failure: nonzero status" "$B4_STATUS"
b4_assert_empty_file "D15 output failure: empty stdout" "$B4_CASE/out"

# D16: active address case folds to the target and minimizes.

b4_new_case d16-active-case
b4_seed_clients clients-uppercase.json
b4_seed_active 0xABC
b4_do_dock 0xabc
b4_assert_zero "D16 active case: exit status" "$B4_STATUS"
b4_assert_call_count "D16 active case: clients, activewindow, dispatch" "$B4_LOG/hyprctl.calls" 3
b4_assert_call "D16 active case: clients read" "$B4_LOG/hyprctl.calls" 1 hyprctl clients -j
b4_assert_call "D16 active case: activewindow read" "$B4_LOG/hyprctl.calls" 2 hyprctl activewindow -j
b4_assert_call "D16 active case: uppercase active still minimizes" "$B4_LOG/hyprctl.calls" 3 hyprctl dispatch \
    'hl.dsp.window.minimize({ action = "set", window = "address:0xabc" })'

# D17: malformed activewindow JSON aborts before any dispatch.

b4_new_case d17-activewindow-malformed
b4_seed_clients clients-native-active.json
cp "$fixtures/json/activewindow-malformed.json" "$B4_STATE/activewindow.json"
b4_do_dock 0xabc
b4_assert_nonzero "D17 malformed activewindow: nonzero status" "$B4_STATUS"
b4_assert_call_count "D17 malformed activewindow: clients and activewindow only" \
    "$B4_LOG/hyprctl.calls" 2
b4_assert_call "D17 malformed activewindow: clients read" "$B4_LOG/hyprctl.calls" 1 hyprctl clients -j
b4_assert_call "D17 malformed activewindow: activewindow read" "$B4_LOG/hyprctl.calls" 2 \
    hyprctl activewindow -j
b4_assert_empty_file "D17 malformed activewindow: empty stdout" "$B4_CASE/out"

# D18: malformed activeworkspace JSON aborts before any dispatch.

b4_new_case d18-activeworkspace-malformed
b4_seed_clients clients-stock-special.json
cp "$fixtures/json/activeworkspace-malformed.json" "$B4_STATE/activeworkspace.json"
b4_do_dock 0xabc
b4_assert_nonzero "D18 malformed activeworkspace: nonzero status" "$B4_STATUS"
b4_assert_call_count "D18 malformed activeworkspace: clients and activeworkspace only" \
    "$B4_LOG/hyprctl.calls" 2
b4_assert_call "D18 malformed activeworkspace: clients read" "$B4_LOG/hyprctl.calls" 1 \
    hyprctl clients -j
b4_assert_call "D18 malformed activeworkspace: activeworkspace read" "$B4_LOG/hyprctl.calls" 2 \
    hyprctl activeworkspace -j
b4_assert_empty_file "D18 malformed activeworkspace: empty stdout" "$B4_CASE/out"

# D19: missing sed aborts before any dispatch.

b4_new_case d19-missing-sed
b4_seed_clients clients-native-active.json
b4_seed_active 0xabc
mkdir -p "$B4_CASE/minbin"
ln -s "$(command -v jq)" "$B4_CASE/minbin/jq"
ln -s "$(command -v tr)" "$B4_CASE/minbin/tr"
b4_saved_path=$PATH
PATH=$B4_CASE/bin:$B4_CASE/minbin
b4_do_dock 0xabc
PATH=$b4_saved_path
export PATH
b4_assert_nonzero "D19 missing sed: nonzero status" "$B4_STATUS"
b4_assert_call_count "D19 missing sed: only the clients read" "$B4_LOG/hyprctl.calls" 1
b4_assert_call "D19 missing sed: clients read" "$B4_LOG/hyprctl.calls" 1 hyprctl clients -j
b4_assert_empty_file "D19 missing sed: empty stdout" "$B4_CASE/out"

# ── hypr-titlebars ───────────────────────────────────────────────────────
# T1: exactly one textual getoption read, no -j.

b4_new_case t1-read
b4_seed_bars "bool: false"
b4_do_titlebars
b4_assert_zero "T1 read: exit status" "$B4_STATUS"
b4_assert_call_count "T1 read: one hyprctl call" "$B4_LOG/hyprctl.calls" 1
b4_assert_call "T1 read: exact getoption argv, no -j" "$B4_LOG/hyprctl.calls" 1 \
    hyprctl getoption plugin:hyprdecor:bars
b4_assert_state "T1 read: false persists 1" "$B4_CASE/xdg-state/hypr-titlebars" 1
b4_assert_empty_file "T1 read: no helper-generated stdout" "$B4_CASE/out"

# T2: true hides, writes 0, applies once, no reload, notifies hidden.

b4_new_case t2-hide
b4_seed_bars "bool: true"
b4_do_titlebars
b4_assert_zero "T2 hide: exit status" "$B4_STATUS"
b4_assert_state "T2 hide: state is exactly 0 newline" "$B4_CASE/xdg-state/hypr-titlebars" 0
b4_assert_call_count "T2 hide: apply once" "$B4_LOG/hyprdecor-apply.calls" 1
b4_assert_call "T2 hide: apply has no argv" "$B4_LOG/hyprdecor-apply.calls" 1 hyprdecor-apply
b4_assert_no_calls "T2 hide: no lerp-reload" "$B4_LOG/lerp-reload.calls"
b4_assert_call_count "T2 hide: notify once" "$B4_LOG/notify-send.calls" 1
b4_assert_call "T2 hide: exact notification argv" "$B4_LOG/notify-send.calls" 1 \
    notify-send -a Windows "Window title bars" hidden
b4_assert_call_count "T2 hide: read, apply, notify order" "$B4_LOG/events" 3
b4_assert_call "T2 hide: event 1 read" "$B4_LOG/events" 1 hyprctl getoption plugin:hyprdecor:bars
b4_assert_call "T2 hide: event 2 apply" "$B4_LOG/events" 2 hyprdecor-apply
b4_assert_call "T2 hide: event 3 notify" "$B4_LOG/events" 3 \
    notify-send -a Windows "Window title bars" hidden

# T3: false shows, writes 1, notifies shown.

b4_new_case t3-show
b4_seed_bars "bool: false"
b4_do_titlebars
b4_assert_zero "T3 show: exit status" "$B4_STATUS"
b4_assert_state "T3 show: state is exactly 1 newline" "$B4_CASE/xdg-state/hypr-titlebars" 1
b4_assert_call "T3 show: notification body shown" "$B4_LOG/notify-send.calls" 1 \
    notify-send -a Windows "Window title bars" shown

# T4: absent/unknown/failed/unparsable option counts as not shown.

b4_new_case t4-unreadable
rm -f "$B4_STATE/getoption.out"
b4_do_titlebars
b4_assert_zero "T4 absent option: exit status" "$B4_STATUS"
b4_assert_state "T4 absent option: writes 1" "$B4_CASE/xdg-state/hypr-titlebars" 1
b4_assert_call "T4 absent option: notifies shown" "$B4_LOG/notify-send.calls" 1 \
    notify-send -a Windows "Window title bars" shown

b4_clear_logs
b4_seed_bars "bool: true"
B4_HYPRCTL_GETOPTION_STATUS=1
b4_do_titlebars
b4_assert_zero "T4 failed read: exit status" "$B4_STATUS"
b4_assert_state "T4 failed read: writes 1" "$B4_CASE/xdg-state/hypr-titlebars" 1
b4_assert_call "T4 failed read: notifies shown" "$B4_LOG/notify-send.calls" 1 \
    notify-send -a Windows "Window title bars" shown

b4_clear_logs
B4_HYPRCTL_GETOPTION_STATUS=0
b4_seed_bars "option plugin:hyprdecor:bars does not exist"
b4_do_titlebars
b4_assert_state "T4 unknown option: writes 1" "$B4_CASE/xdg-state/hypr-titlebars" 1
b4_assert_call "T4 unknown option: notifies shown" "$B4_LOG/notify-send.calls" 1 \
    notify-send -a Windows "Window title bars" shown

b4_clear_logs
b4_seed_bars "bool:"
b4_do_titlebars
b4_assert_state "T4 unparsable bool: writes 1" "$B4_CASE/xdg-state/hypr-titlebars" 1
b4_assert_call "T4 unparsable bool: notifies shown" "$B4_LOG/notify-send.calls" 1 \
    notify-send -a Windows "Window title bars" shown

# T5: missing state directory is created recursively.

b4_new_case t5-create-state
b4_seed_bars "bool: true"
rm -rf "$B4_CASE/xdg-state"
b4_do_titlebars
b4_assert_zero "T5 create state: exit status" "$B4_STATUS"
b4_assert_dir "T5 create state: directory created" "$B4_CASE/xdg-state"
b4_assert_state "T5 create state: exact bytes" "$B4_CASE/xdg-state/hypr-titlebars" 0

# T6: the apply helper observes the new state, proving state-before-apply.

b4_new_case t6-state-before-apply
b4_seed_bars "bool: true"
B4_APPLY_SNAPSHOT=$B4_CASE/apply.snapshot
export B4_APPLY_SNAPSHOT
b4_do_titlebars
b4_assert_zero "T6 ordering: exit status" "$B4_STATUS"
b4_assert_state "T6 ordering: live state is 0" "$B4_CASE/xdg-state/hypr-titlebars" 0
b4_assert_state "T6 ordering: apply saw 0 at call time" "$B4_CASE/apply.snapshot" 0
b4_assert_call "T6 ordering: apply event precedes notify" "$B4_LOG/events" 2 hyprdecor-apply

# T7: apply failure plus executable lerp-reload falls back, exit 0, notify.

b4_new_case t7-fallback
b4_seed_bars "bool: true"
B4_APPLY_STATUS=1
b4_do_titlebars
b4_assert_zero "T7 fallback: exit 0" "$B4_STATUS"
b4_assert_state "T7 fallback: state still written" "$B4_CASE/xdg-state/hypr-titlebars" 0
b4_assert_call_count "T7 fallback: apply once" "$B4_LOG/hyprdecor-apply.calls" 1
b4_assert_call_count "T7 fallback: reload once" "$B4_LOG/lerp-reload.calls" 1
b4_assert_call "T7 fallback: reload has no argv" "$B4_LOG/lerp-reload.calls" 1 lerp-reload
b4_assert_call "T7 fallback: notification still sent" "$B4_LOG/notify-send.calls" 1 \
    notify-send -a Windows "Window title bars" hidden
b4_assert_call "T7 fallback: apply then reload" "$B4_LOG/events" 3 lerp-reload

# T8: apply failure without lerp-reload refuses exactly, exit 1, no notify.

b4_new_case t8-refusal
b4_seed_bars "bool: true"
B4_APPLY_STATUS=1
rm "$B4_CASE/bin/lerp-reload"
b4_do_titlebars
b4_assert_nonzero "T8 refusal: nonzero status" "$B4_STATUS"
b4_assert_state "T8 refusal: state already updated" "$B4_CASE/xdg-state/hypr-titlebars" 0
b4_assert_text "T8 refusal: exact stderr line" \
    'hypr-titlebars: cannot apply title-bar state; install lerp-reload' "$B4_CASE/err"
b4_assert_no_calls "T8 refusal: no notification" "$B4_LOG/notify-send.calls"
b4_assert_call_count "T8 refusal: read and apply only" "$B4_LOG/events" 2

# T9: non-executable lerp-reload takes the same refusal path.

b4_new_case t9-non-exec
b4_seed_bars "bool: true"
B4_APPLY_STATUS=1
chmod 644 "$B4_CASE/bin/lerp-reload"
b4_do_titlebars
b4_assert_nonzero "T9 non-exec: nonzero status" "$B4_STATUS"
b4_assert_state "T9 non-exec: state already updated" "$B4_CASE/xdg-state/hypr-titlebars" 0
b4_assert_text "T9 non-exec: exact stderr line" \
    'hypr-titlebars: cannot apply title-bar state; install lerp-reload' "$B4_CASE/err"
b4_assert_no_calls "T9 non-exec: reload not run" "$B4_LOG/lerp-reload.calls"
b4_assert_no_calls "T9 non-exec: no notification" "$B4_LOG/notify-send.calls"

# T10: a failing reload is ignored; exit 0 and notification still happen.

b4_new_case t10-reload-fails
b4_seed_bars "bool: false"
B4_APPLY_STATUS=1
B4_RELOAD_STATUS=9
b4_do_titlebars
b4_assert_zero "T10 reload failure: exit 0" "$B4_STATUS"
b4_assert_state "T10 reload failure: state 1" "$B4_CASE/xdg-state/hypr-titlebars" 1
b4_assert_call_count "T10 reload failure: reload once" "$B4_LOG/lerp-reload.calls" 1
b4_assert_call "T10 reload failure: notify shown" "$B4_LOG/notify-send.calls" 1 \
    notify-send -a Windows "Window title bars" shown

# T11: missing apply executable is a failed apply, so fallback runs.

b4_new_case t11-apply-missing
b4_seed_bars "bool: true"
rm "$B4_CASE/bin/hyprdecor-apply"
b4_do_titlebars
b4_assert_zero "T11 apply missing: exit 0 via fallback" "$B4_STATUS"
b4_assert_state "T11 apply missing: state 0" "$B4_CASE/xdg-state/hypr-titlebars" 0
b4_assert_no_calls "T11 apply missing: no apply call" "$B4_LOG/hyprdecor-apply.calls"
b4_assert_call_count "T11 apply missing: reload once" "$B4_LOG/lerp-reload.calls" 1
b4_assert_call "T11 apply missing: notify hidden" "$B4_LOG/notify-send.calls" 1 \
    notify-send -a Windows "Window title bars" hidden

# T12: exact notify argv already asserted; missing/failing notify keeps exit.

b4_new_case t12-notify
b4_seed_bars "bool: true"
rm "$B4_CASE/bin/notify-send"
b4_do_titlebars
b4_assert_zero "T12 notify missing: exit 0" "$B4_STATUS"
b4_assert_state "T12 notify missing: state 0" "$B4_CASE/xdg-state/hypr-titlebars" 0
b4_assert_no_calls "T12 notify missing: no notify call" "$B4_LOG/notify-send.calls"
cp "$fixtures/bin/notify-send" "$B4_CASE/bin/notify-send"
chmod 755 "$B4_CASE/bin/notify-send"
b4_clear_logs
b4_seed_bars "bool: false"
B4_NOTIFY_STATUS=5
B4_NOTIFY_STDOUT=notify-noise
b4_do_titlebars
b4_assert_zero "T12 notify failure: exit 0" "$B4_STATUS"
b4_assert_state "T12 notify failure: state 1" "$B4_CASE/xdg-state/hypr-titlebars" 1
b4_assert_call "T12 notify failure: argv still attempted" "$B4_LOG/notify-send.calls" 1 \
    notify-send -a Windows "Window title bars" shown
b4_assert_text "T12 notify stdout: only the tool's own output" notify-noise "$B4_CASE/out"

# T13: extra arguments are ignored; repeated calls flip with the live value.

b4_new_case t13-toggle
b4_seed_bars "bool: true"
b4_do_titlebars --help extra 'two words'
b4_assert_zero "T13 extra args: exit status" "$B4_STATUS"
b4_assert_state "T13 extra args: toggled to 0" "$B4_CASE/xdg-state/hypr-titlebars" 0
b4_assert_call "T13 extra args: notify hidden" "$B4_LOG/notify-send.calls" 1 \
    notify-send -a Windows "Window title bars" hidden
b4_clear_logs
b4_seed_bars "bool: false"
b4_do_titlebars
b4_assert_zero "T13 second toggle: exit status" "$B4_STATUS"
b4_assert_state "T13 second toggle: toggled to 1" "$B4_CASE/xdg-state/hypr-titlebars" 1
b4_assert_call "T13 second toggle: notify shown" "$B4_LOG/notify-send.calls" 1 \
    notify-send -a Windows "Window title bars" shown

# T14: no hyprctl reload/eval, including on the fallback path.

b4_new_case t14-no-reload
b4_seed_bars "bool: true"
B4_APPLY_STATUS=1
b4_do_titlebars
b4_assert_zero "T14 no reload: fallback succeeds" "$B4_STATUS"
b4_assert_call_count "T14 no reload: only the option read" "$B4_LOG/hyprctl.calls" 1
b4_assert_no_match "T14 no reload: no reload/eval argv" 'reload|eval' "$B4_LOG/hyprctl.calls"

# T15: XDG_STATE_HOME/XDG_BIN_HOME defaults under a temporary HOME.

b4_new_case t15-default-paths
mkdir -p "$B4_CASE/fakehome/.local/bin"
cp "$fixtures/bin/"* "$B4_CASE/fakehome/.local/bin/"
chmod 755 "$B4_CASE/fakehome/.local/bin/"*
export HOME="$B4_CASE/fakehome"
export XDG_STATE_HOME=
export XDG_BIN_HOME=
export PATH="$HOME/.local/bin:$b4_real_path"
b4_seed_bars "bool: true"
b4_do_titlebars
b4_assert_zero "T15 defaults: exit status" "$B4_STATUS"
b4_assert_state "T15 defaults: state under HOME/.local/state" \
    "$HOME/.local/state/hypr-titlebars" 0
b4_assert_call_count "T15 defaults: apply from HOME/.local/bin" \
    "$B4_LOG/hyprdecor-apply.calls" 1
b4_assert_call "T15 defaults: notify hidden" "$B4_LOG/notify-send.calls" 1 \
    notify-send -a Windows "Window title bars" hidden

# T16: read/write failures are nonzero; helper stdout is empty.

b4_new_case t16-failures
b4_seed_bars "bool: true"
b4_saved_path=$PATH
PATH=$B4_CASE/bin
b4_do_titlebars
PATH=$b4_saved_path
export PATH
b4_assert_nonzero "T16 missing awk: nonzero status" "$B4_STATUS"
b4_assert_absent "T16 missing awk: no state write" "$B4_CASE/xdg-state/hypr-titlebars"
b4_assert_no_calls "T16 missing awk: no apply" "$B4_LOG/hyprdecor-apply.calls"
b4_assert_no_calls "T16 missing awk: no notification" "$B4_LOG/notify-send.calls"
b4_clear_logs
printf 'blocked\n' >"$B4_CASE/blocked"
b4_saved_state=$XDG_STATE_HOME
XDG_STATE_HOME=$B4_CASE/blocked
export XDG_STATE_HOME
b4_do_titlebars
XDG_STATE_HOME=$b4_saved_state
export XDG_STATE_HOME
b4_assert_nonzero "T16 unwritable state: nonzero status" "$B4_STATUS"
b4_assert_absent "T16 unwritable state: no state file" "$B4_CASE/blocked/hypr-titlebars"
b4_assert_no_calls "T16 unwritable state: no apply" "$B4_LOG/hyprdecor-apply.calls"
b4_assert_no_calls "T16 unwritable state: no notification" "$B4_LOG/notify-send.calls"

if [ "$b4_failed" -ne 0 ]; then
    printf 'window-helpers: %s assertions passed, %s failed\n' "$b4_passed" "$b4_failed" >&2
    exit 1
fi
printf 'window-helpers: %s assertions passed\n' "$b4_passed"
