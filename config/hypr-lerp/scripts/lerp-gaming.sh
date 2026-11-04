#!/bin/sh
set -eu

state="${XDG_RUNTIME_DIR:-/tmp}/lerp-gaming.state"

read_opt() { hyprctl getoption "$1" 2>/dev/null | awk 'NR == 1 { print $2; exit }'; }

to_bool() {
    case $1 in
        1|true) printf 'true' ;;
        *) printf 'false' ;;
    esac
}

set_effects() {
    hyprctl eval "hl.config({ decoration = { blur = { enabled = $1 }, shadow = { enabled = $2 } }, animations = { enabled = $3 } })" >/dev/null 2>&1 || true
}

case "${#}:${1:-}" in
    1:on)
        if [ ! -f "$state" ]; then
            printf 'blur=%s\nshadow=%s\nanim=%s\nprofile=%s\n' \
                "$(read_opt decoration:blur:enabled)" \
                "$(read_opt decoration:shadow:enabled)" \
                "$(read_opt animations:enabled)" \
                "$(powerprofilesctl get 2>/dev/null || true)" > "$state"
        fi
        set_effects false false false
        pkill -STOP -x mpvpaper 2>/dev/null || true
        powerprofilesctl set performance 2>/dev/null || true
        ;;
    1:off)
        [ -f "$state" ] || exit 0
        blur=1 shadow=1 anim=1 profile=
        while IFS='=' read -r key val || [ -n "$key" ]; do
            case $key in
                blur) blur=$val ;;
                shadow) shadow=$val ;;
                anim) anim=$val ;;
                profile) profile=$val ;;
            esac
        done < "$state"
        set_effects "$(to_bool "${blur:-1}")" "$(to_bool "${shadow:-1}")" "$(to_bool "${anim:-1}")"
        pkill -CONT -x mpvpaper 2>/dev/null || true
        if [ -n "$profile" ]; then powerprofilesctl set "$profile" 2>/dev/null || true; fi
        rm -f "$state"
        ;;
    1:status)
        if [ -f "$state" ]; then printf 'on\n'; else printf 'off\n'; fi
        ;;
    *)
        printf 'usage: %s on|off|status\n' "$0" >&2
        exit 2
        ;;
esac
