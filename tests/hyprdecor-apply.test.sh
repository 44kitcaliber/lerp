#!/bin/sh
# Offline test for bin/hyprdecor-apply: after the window plugin is loaded
# asynchronously, the helper must send the full option payload (bars, layout,
# drag and the two app lists) through `hyprctl eval`, and it must fail loudly
# when the plugin/hyprctl does not accept a call. A fake hyprctl records each
# eval argument, so no compositor or plugin is needed.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
apply="$root/bin/hyprdecor-apply"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/hyprdecor-apply.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
mkdir -p "$tmp/bin" "$tmp/config/lerp" "$tmp/state"
calls="$tmp/hyprctl.calls"
sh_bin=$(command -v sh)

fail() {
    echo "$*" >&2
    exit 1
}

# Record every invocation; HYPRCTL_FAIL=fragment makes matching calls fail.
cat >"$tmp/bin/hyprctl" <<'SH'
#!/bin/sh
printf '%s' "$*" | tr '\n' ' ' >>"$HYPRCTL_CALLS"
printf '\n' >>"$HYPRCTL_CALLS"
if [ -n "${HYPRCTL_FAIL:-}" ]; then
    case "$*" in
        *"$HYPRCTL_FAIL"*) exit 1 ;;
    esac
fi
exit 0
SH
chmod +x "$tmp/bin/hyprctl"

run_apply() {
    HYPRCTL_CALLS="$calls" HYPRCTL_FAIL="${HYPRCTL_FAIL:-}" \
    XDG_CONFIG_HOME="$tmp/config" XDG_STATE_HOME="$tmp/state" \
    PATH="$tmp/bin:$PATH" "$sh_bin" "$apply"
}

# ── happy path: bars on (default) + both app lists ───────────────────────
printf '%s\n' 'foot' 'Alacritty' >"$tmp/config/lerp/titlebars-hidden"
printf '%s\n' 'mpv' >"$tmp/config/lerp/titlebars-forced"
: >"$calls"
run_apply

[ "$(wc -l <"$calls" | tr -d ' ')" -eq 3 ] \
    || fail "apply did not run the expected three hyprctl eval calls: $(cat "$calls")"
config_payload=$(sed -n '1p' "$calls")
case "$config_payload" in
    *'hl.config({ plugin = { hyprdecor = {'*) ;;
    *) fail "first eval is not the plugin windows config: $config_payload" ;;
esac
for fragment in \
    'bars = true' 'always = true' 'height = 28' \
    'font_family = "Inter"' 'font_size = 13' 'font_weight = 600' \
    'dark_text = "rgba(ffffffff)"' 'light_text = "rgba(000000ff)"'
do
    case "$config_payload" in
        *"$fragment"*) ;;
        *) fail "plugin config eval is missing: $fragment" ;;
    esac
done
case "$(sed -n '2p' "$calls")" in
    'eval hl.plugin.hyprdecor.hidden_for("foot,Alacritty")') ;;
    *) fail "hidden list was not applied: $(sed -n '2p' "$calls")" ;;
esac
case "$(sed -n '3p' "$calls")" in
    'eval hl.plugin.hyprdecor.forced_for("mpv")') ;;
    *) fail "forced list was not applied: $(sed -n '3p' "$calls")" ;;
esac

# ── title bars off is respected ──────────────────────────────────────────
printf '0\n' >"$tmp/state/hypr-titlebars"
: >"$calls"
run_apply
case "$(sed -n '1p' "$calls")" in
    *'bars = false'*) ;;
    *) fail "title-bar state 0 was not applied: $(sed -n '1p' "$calls")" ;;
esac
printf '1\n' >"$tmp/state/hypr-titlebars"

# ── Lua escaping stays inside the string literal ─────────────────────────
printf '%s\n' 'quote"and\backslash' >"$tmp/config/lerp/titlebars-hidden"
: >"$calls"
run_apply
case "$(sed -n '2p' "$calls")" in
    *'hidden_for("quote\"and\\backslash")'*) ;;
    *) fail "app-list escaping is broken: $(sed -n '2p' "$calls")" ;;
esac
printf '%s\n' 'foot' 'Alacritty' >"$tmp/config/lerp/titlebars-hidden"

# ── a rejected eval fails the helper (load/apply is retried next login) ──
: >"$calls"
if HYPRCTL_FAIL='hidden_for' run_apply; then
    fail "apply ignored a failed hidden_for eval"
fi
grep -q 'hidden_for' "$calls" || fail "apply never attempted the hidden list"
if grep -q 'forced_for' "$calls"; then
    fail "apply continued after a failed eval"
fi

: >"$calls"
if HYPRCTL_FAIL='hl.config' run_apply; then
    fail "apply ignored a failed plugin config eval"
fi
[ "$(wc -l <"$calls" | tr -d ' ')" -eq 1 ] \
    || fail "apply kept calling hyprctl after the config eval failed"

# ── a missing hyprctl is a hard failure, not a silent no-op ──────────────
mkdir -p "$tmp/empty-bin"
if XDG_CONFIG_HOME="$tmp/config" XDG_STATE_HOME="$tmp/state" \
    PATH="$tmp/empty-bin" "$sh_bin" "$apply"; then
    fail "apply succeeded without hyprctl"
fi

echo "hyprdecor-apply: ok"
