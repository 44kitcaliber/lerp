#!/bin/sh
# The repo hyprland.lua adds the alpha-mask Liquid layer rule only when the
# compositor exposes decoration.lerp_liquid. Verify the same file parses on the
# installed old build and the new build, and that the capability probe is true
# only on the new build. --verify-config never starts a compositor.
set -eu

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
# "Old" is the pinned fallback build (the last build without lerp_liquid).
old=${HYPRLAND_OLD:-$(ls -d "${XDG_DATA_HOME:-$HOME/.local/share}"/lerp/hyprland-fallback-*/bin/Hyprland 2>/dev/null | head -n1)}
new=${HYPRLAND_NEW:-$root/../hyprlerp/build-lerp-test/Hyprland}
[ -x "$new" ] || { echo "hypr-liquid-guard: new Hyprland missing; skipped"; exit 0; }
[ -x "$old" ] || { echo "hypr-liquid-guard: old Hyprland missing; skipped"; exit 0; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-hypr-guard.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/hypr" "$tmp/bin"
cp -a "$root/config/hypr/." "$tmp/hypr/"
# Conf parsing runs this one command; keep it out of the real desktop settings.
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/gsettings"
chmod +x "$tmp/bin/gsettings"

run() { # build config
    XDG_CONFIG_HOME="$tmp" PATH="$tmp/bin:$PATH" timeout 30 "$1" --verify-config --config "$2" 2>&1
}

probe_old="$tmp/probe-old.lua"
probe_new="$tmp/probe-new.lua"
cat > "$probe_old" <<'LUA'
assert(hl.get_config("decoration.lerp_liquid.enabled") == nil, "old build unexpectedly has lerp_liquid")
LUA
cat > "$probe_new" <<'LUA'
assert(hl.get_config("decoration.lerp_liquid.enabled") ~= nil, "new build is missing lerp_liquid")
LUA

fail=0
for pair in "old:$old" "new:$new"; do
    name=${pair%%:*}; bin=${pair#*:}
    out=$(run "$bin" "$tmp/hypr/hyprland.lua") || { echo "FAIL $name main config"; echo "$out" | tail -20; fail=1; continue; }
    printf '%s\n' "$out" | grep -q 'config ok' || { echo "FAIL $name main config did not report ok"; fail=1; }
    probe="$tmp/probe-$name.lua"
    out=$(run "$bin" "$probe") || { echo "FAIL $name capability probe did not parse"; echo "$out" | tail -20; fail=1; continue; }
    printf '%s\n' "$out" | grep -q 'config ok' || { echo "FAIL $name capability probe did not report ok"; fail=1; }
done

[ "$fail" -eq 0 ] && echo "hypr-liquid-guard: ok"
exit "$fail"
