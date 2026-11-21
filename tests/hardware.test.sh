#!/bin/sh
# Offline hardware-helper tests: fake brightnessctl/sensors and a temporary
# sysfs root. No real backlight, battery, fan or /sys access is required.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(CDPATH= cd -- "$here/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-hardware.XXXXXX")
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

fails=0
ok() { printf 'ok: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1" >&2; fails=$((fails + 1)); }
contains() {
    case "$1" in
        *"$2"*) return 0 ;;
        *) return 1 ;;
    esac
}
expect_contains() {
    if contains "$1" "$2"; then ok "$3"; else fail "$3 (missing: $2)"; fi
}
mkdir -p "$tmp/bin" "$tmp/brightness" "$tmp/sysroot/sys/class/thermal/thermal_zone0" \
    "$tmp/sysroot/sys/class/hwmon/hwmon0" "$tmp/batroot/sys/class/power_supply/BAT0" \
    "$tmp/unsupported/sys/class/power_supply/BAT1" "$tmp/nobat/sys/class/power_supply"
printf '%s\n' 40 > "$tmp/brightness/current"

cat > "$tmp/bin/brightnessctl" <<'SH'
#!/bin/sh
state=${BRIGHTNESS_STATE:?}
if [ -f "$state/none" ]; then exit 1; fi
dev=''
cmd=''
val=''
listed=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        -d) dev=${2:-}; shift 2 ;;
        -l) listed=1; shift ;;
        -q|-n1|-c) shift ;;
        get|max) cmd=$1; shift ;;
        set) cmd=set; val=${2:-}; shift 2 ;;
        info) cmd=info; shift ;;
        *) shift ;;
    esac
done
if [ "$listed" = 1 ]; then
    printf '%s\n' "Available devices:"
    printf '%s\n' "Device 'platform::kbd_backlight' of class 'leds':"
    exit 0
fi
case "$dev" in
    leds:*) exit 1 ;;
esac
if [ "$dev" = "*kbd_backlight*" ] && [ -f "$state/no_wildcard" ]; then
    exit 1
fi
cur=$(cat "$state/current" 2>/dev/null || printf '%s\n' 40)
case "$cmd" in
    get) printf '%s\n' "$cur" ;;
    max) printf '%s\n' 100 ;;
    set)
        case "$val" in
            *%+) n=${val%\%+}; cur=$((cur + n)) ;;
            *%-) n=${val%\%-}; cur=$((cur - n)) ;;
            *%) n=${val%\%}; cur=$n ;;
            *) cur=$val ;;
        esac
        [ "$cur" -lt 0 ] && cur=0
        [ "$cur" -gt 100 ] && cur=100
        printf '%s\n' "$cur" > "$state/current"
        printf '%s\n' "$cur"
        ;;
    info) printf 'Current brightness: %s (%s%%)\n' "$cur" "$cur" ;;
    *) exit 1 ;;
esac
SH

cat > "$tmp/bin/sensors" <<'SH'
#!/bin/sh
if [ "${SENSORS_FAIL:-0}" = 1 ]; then exit 1; fi
case "${1:-}" in
    -j)
        printf '%s\n' '{"coretemp-isa-0000":{"Package id 0":{"temp1_input":42.0}}}'
        ;;
    *)
        printf '%s\n' "coretemp-isa-0000"
        printf '%s\n' "Package id 0:  +42.0C"
        ;;
esac
SH
chmod +x "$tmp/bin/brightnessctl" "$tmp/bin/sensors"
export PATH="$tmp/bin:$PATH"
export BRIGHTNESS_STATE="$tmp/brightness"

printf '%s\n' 42000 > "$tmp/sysroot/sys/class/thermal/thermal_zone0/temp"
printf '%s\n' x86_pkg_temp > "$tmp/sysroot/sys/class/thermal/thermal_zone0/type"
printf '%s\n' 1200 > "$tmp/sysroot/sys/class/hwmon/hwmon0/fan1_input"

# ── help ──────────────────────────────────────────────────────────────────
for helper in lerp-brightness-keyboard lerp-sensors lerp-battery; do
    if "$repo/bin/$helper" --help >/dev/null 2>&1; then
        ok "$helper --help"
    else
        fail "$helper --help"
    fi
done

# ── keyboard backlight ────────────────────────────────────────────────────
out=$("$repo/bin/lerp-brightness-keyboard" get)
expect_contains "$out" "40%" "brightness get"

out=$("$repo/bin/lerp-brightness-keyboard" up 10)
expect_contains "$out" "50%" "brightness up 10"
if [ "$(cat "$tmp/brightness/current")" = 50 ]; then
    ok "brightness state after up"
else
    fail "brightness state after up"
fi

out=$("$repo/bin/lerp-brightness-keyboard" down 5)
expect_contains "$out" "45%" "brightness down 5"

out=$("$repo/bin/lerp-brightness-keyboard" set 80)
expect_contains "$out" "80%" "brightness set 80"

: > "$tmp/brightness/no_wildcard"
out=$("$repo/bin/lerp-brightness-keyboard" get)
expect_contains "$out" "80%" "brightness discovery through brightnessctl -l"
rm -f "$tmp/brightness/no_wildcard"

: > "$tmp/brightness/none"
if out=$("$repo/bin/lerp-brightness-keyboard" get 2>&1); then
    fail "brightness without a device should fail"
else
    expect_contains "$out" "no keyboard backlight" "brightness missing device message"
fi
rm -f "$tmp/brightness/none"

# ── sensors ───────────────────────────────────────────────────────────────
out=$(LERP_SYSFS_ROOT="$tmp/sysroot" SENSORS_FAIL=1 "$repo/bin/lerp-sensors" json)
if printf '%s' "$out" | jq -e . >/dev/null 2>&1; then
    ok "sensors json is valid JSON"
else
    fail "sensors json is not valid JSON"
fi
expect_contains "$out" '"temp_c":42.0' "sensors json thermal fallback"
expect_contains "$out" '"hwmon0_fan1":1200' "sensors json fan fallback"

out=$(LERP_SYSFS_ROOT="$tmp/sysroot" SENSORS_FAIL=1 "$repo/bin/lerp-sensors" status)
expect_contains "$out" "x86_pkg_temp" "sensors status thermal fallback"
expect_contains "$out" "1200 RPM" "sensors status fan fallback"

out=$(SENSORS_FAIL=0 "$repo/bin/lerp-sensors" json)
expect_contains "$out" '"coretemp-isa-0000"' "sensors json prefers lm_sensors"

# ── battery ───────────────────────────────────────────────────────────────
printf '%s\n' 72 > "$tmp/batroot/sys/class/power_supply/BAT0/capacity"
printf '%s\n' Discharging > "$tmp/batroot/sys/class/power_supply/BAT0/status"
printf '%s\n' 12000000 > "$tmp/batroot/sys/class/power_supply/BAT0/power_now"
printf '%s\n' 80 > "$tmp/batroot/sys/class/power_supply/BAT0/charge_control_end_threshold"

out=$(LERP_SYSFS_ROOT="$tmp/batroot" "$repo/bin/lerp-battery" status)
expect_contains "$out" "BAT0: 72%" "battery status percentage"
expect_contains "$out" "(Discharging)" "battery status state"
expect_contains "$out" "12 W" "battery status power"

out=$(LERP_SYSFS_ROOT="$tmp/batroot" "$repo/bin/lerp-battery" threshold)
expect_contains "$out" "BAT0: 80%" "battery threshold read"

out=$(LERP_SYSFS_ROOT="$tmp/batroot" "$repo/bin/lerp-battery" threshold 55)
expect_contains "$out" "BAT0: 55%" "battery threshold write"
if [ "$(cat "$tmp/batroot/sys/class/power_supply/BAT0/charge_control_end_threshold")" = 55 ]; then
    ok "battery threshold persisted"
else
    fail "battery threshold persisted"
fi

if LERP_SYSFS_ROOT="$tmp/batroot" "$repo/bin/lerp-battery" threshold 150 >/dev/null 2>&1; then
    fail "battery threshold rejects >100"
else
    ok "battery threshold rejects >100"
fi

if out=$(LERP_SYSFS_ROOT="$tmp/unsupported" "$repo/bin/lerp-battery" threshold 2>&1); then
    fail "battery threshold should report unsupported"
else
    expect_contains "$out" "charge_control_end_threshold" "battery unsupported vendor path"
fi

if LERP_SYSFS_ROOT="$tmp/nobat" "$repo/bin/lerp-battery" status >/dev/null 2>&1; then
    fail "battery status should fail without a battery"
else
    ok "battery status without a battery"
fi

if [ "$fails" -ne 0 ]; then
    printf '%s\n' "hardware: $fails failure(s)" >&2
    exit 1
fi
printf '%s\n' "hardware: ok"
