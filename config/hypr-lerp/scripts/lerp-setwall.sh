#!/bin/sh
# Apply a still wallpaper via awww or an animated video wallpaper via mpvpaper.
# Usage: lerp-setwall.sh <path> | --restore | --prepare <path>

cfg=${XDG_CONFIG_HOME:-$HOME/.config}
cache=${XDG_CACHE_HOME:-$HOME/.cache}/lerp
runtime=${XDG_RUNTIME_DIR:-/tmp}

case "$0" in
    */*) _self_dir=$(CDPATH='' cd -- "${0%/*}" && pwd) ;;
    *) _self_dir=$PWD ;;
esac
for _c in \
    "${XDG_DATA_HOME:-$HOME/.local/share}/lerp/lib/lerp-common.sh" \
    "$(CDPATH='' cd -- "$_self_dir/../../.." 2>/dev/null && pwd)/lib/lerp-common.sh"; do
    if [ -r "$_c" ]; then
        # shellcheck source=/dev/null
        . "$_c"
        break
    fi
done

marker_dir=$cfg/lerp
video_marker=$marker_dir/wallpaper-video
play_marker=$marker_dir/wallpaper-video-play
glass_marker=$marker_dir/wallpaper-video-glass
pidfile=$cache/wallsup.pid

frames_dir=$cache/frames
thumbs_dir=$cache/thumbs
anim_dir=$cache/anim

notify_error() {
    printf 'lerp-setwall: %s\n' "$1" >&2
    if command -v notify-send >/dev/null 2>&1; then
        notify-send -a Lerp Wallpaper "$1" >/dev/null 2>&1 || true
    fi
}

need_tool() {
    command -v "$1" >/dev/null 2>&1 && return 0
    notify_error "required tool is missing: $1"
    return 1
}

media_key() {
    ts=$(stat -c %Y -- "$1" 2>/dev/null) || ts=
    printf '%s:%s' "$1" "$ts" | md5sum | cut -c1-16
}

# First Intel render node (i915 or xe); never nvidia.
intel_render_node() {
    for node in /dev/dri/renderD*; do
        [ -e "$node" ] || continue
        driver=$(readlink -f "/sys/class/drm/$(basename "$node")/device/driver" 2>/dev/null)
        case "$(basename "$driver" 2>/dev/null)" in
            i915|xe) printf '%s\n' "$node"; return 0 ;;
        esac
    done
    return 1
}

target_width() {
    width=$(hyprctl -j monitors 2>/dev/null |
        jq -r '[.[] | (.width / .scale)] | max | floor' 2>/dev/null)
    case "$width" in
        ''|null|*[!0-9]*) width=1920 ;;
    esac
    [ "$width" -lt 1280 ] && width=1280
    printf '%s\n' "$width"
}

monitor_outputs() {
    outputs=$(hyprctl -j monitors 2>/dev/null | jq -r '.[].name // empty' 2>/dev/null)
    printf '%s\n' "${outputs:-ALL}"
}

awww_ready() {
    need_tool awww || return 1
    lerp_awww_wait 10 0.3
}

stop_video() {
    if [ -f "$pidfile" ]; then
        group=$(cat "$pidfile" 2>/dev/null)
        [ -n "$group" ] && kill -TERM "-$group" 2>/dev/null || true
        rm -f "$pidfile"
    fi
    pkill -CONT -x mpvpaper >/dev/null 2>&1 || true
    pkill -TERM -x mpvpaper >/dev/null 2>&1 || true
    n=0
    while [ "$n" -lt 5 ] && pgrep -x mpvpaper >/dev/null 2>&1; do
        sleep 0.1
        n=$((n + 1))
    done
    pkill -KILL -x mpvpaper >/dev/null 2>&1 || true
}

build_frame() {
    rm -f "$2"
    ffmpeg -loglevel error -y -ss 1 -i "$1" -frames:v 1 "$2" </dev/null >/dev/null ||
        ffmpeg -loglevel error -y -i "$1" -frames:v 1 "$2" </dev/null >/dev/null
}

build_playback() {
    tmp=$2.part.mp4
    rm -f "$tmp"
    if nice -n 15 ionice -c 3 ffmpeg -loglevel error -y -i "$1" -an \
        -vf "scale='min($3,iw)':-2:flags=lanczos" -r 30 \
        -c:v libx264 -pix_fmt yuv420p -preset faster -crf 21 -g 60 \
        -movflags +faststart "$tmp" </dev/null >/dev/null && mv "$tmp" "$2"; then
        return 0
    fi
    rm -f "$tmp"
    return 1
}

build_glass() {
    tmp=${2%.webp}.part.webp
    nice -n 15 ionice -c 3 ffmpeg -loglevel error -y -i "$1" -an \
        -r 15 -vf "scale=480:-2:flags=bilinear" -loop 0 -lossless 0 -q:v 45 \
        -compression_level 3 -c:v libwebp_anim "$tmp" </dev/null >/dev/null &&
        mv "$tmp" "$2"
}

start_watchdog() {
    setsid sh -c '
        src=$1
        playback=$2
        outputs=$3
        marker=$4
        pidfile=$5
        runtime=$6
        dev=$7
        printf "%s\n" "$$" > "$pidfile"
        child() {
            out=$1
            fails=0
            while [ "$fails" -lt 5 ]; do
                [ "$(cat "$marker" 2>/dev/null)" = "$src" ] || break
                started=$(date +%s)
                opts="no-audio loop-file=inf profile=fast panscan=1.0 hwdec=vaapi$dev vd-lavc-threads=2 framedrop=vo input-ipc-server=$runtime/lerp-mpv-$out.sock"
                mpvpaper -o "$opts" "$out" "$playback" </dev/null >/dev/null 2>&1
                [ "$(cat "$marker" 2>/dev/null)" = "$src" ] || break
                if [ $(($(date +%s) - started)) -lt 10 ]; then
                    fails=$((fails + 1))
                else
                    fails=0
                fi
                sleep 1
            done
        }
        for out in $outputs; do
            child "$out" &
        done
        wait
    ' sh "$1" "$2" "$3" "$video_marker" "$pidfile" \
        "$runtime" "$mpv_dev" </dev/null >/dev/null 2>&1 &
}

video_background() {
    src=$1
    outputs=$(monitor_outputs)
    key=$(media_key "$src")
    width=$(target_width)
    playback=$anim_dir/$key-$width.mp4
    if [ ! -s "$playback" ]; then
        build_playback "$src" "$playback" "$width" || playback=$src
    fi
    [ "$(cat "$video_marker" 2>/dev/null)" = "$src" ] || exit 0
    stop_video
    printf '%s\n' "$playback" >"$play_marker"
    start_watchdog "$src" "$playback" "$outputs"
    glass=$anim_dir/$(media_key "$playback")-glass.webp
    [ -s "$glass" ] || build_glass "$playback" "$glass"
    if [ "$(cat "$video_marker" 2>/dev/null)" = "$src" ] && [ -s "$glass" ]; then
        printf '%s\n' "$glass" >"$glass_marker"
    fi
}

apply_still() {
    rm -f "$video_marker" "$play_marker" "$glass_marker"
    stop_video
    awww_ready || return 1
    if awww img "$1" --transition-type grow --transition-duration 0.9 >/dev/null 2>&1; then
        printf '%s\n' "$1"
        return 0
    fi
    notify_error "awww could not apply $1"
    return 1
}

apply_video() {
    src=$1
    need_tool ffmpeg || return 1
    need_tool mpvpaper || return 1
    frame=$frames_dir/$(media_key "$src").png
    [ -s "$frame" ] || build_frame "$src" "$frame"
    printf '%s\n' "$src" >"$video_marker"
    awww_ready || return 1
    if [ ! -s "$frame" ] ||
        ! awww img "$frame" --transition-type grow --transition-duration 0.8 >/dev/null 2>&1; then
        notify_error "the video preview frame could not be applied"
    fi
    printf '%s\n' "$frame"
    video_background "$src" </dev/null >/dev/null 2>&1 &
    return 0
}

is_video() {
    case "$1" in
        *.[mM][pP]4|*.[wW][eE][bB][mM]|*.[mM][kK][vV]|*.[mM][oO][vV]|*.[mM]4[vV]) return 0 ;;
    esac
    return 1
}

prepare() {
    src=$1
    [ -f "$src" ] && is_video "$src" || return 0
    mkdir -p "$thumbs_dir" 2>/dev/null || true
    key=$(media_key "$src")
    thumb=$thumbs_dir/$key.jpg
    preview=$thumbs_dir/$key.webp
    frame=$frames_dir/$key.png
    [ -s "$thumb" ] || ffmpeg -loglevel error -y -ss 1 -i "$src" -frames:v 1 \
        -vf "scale=480:-2" "$thumb" </dev/null >/dev/null
    [ -s "$preview" ] || nice -n 15 ffmpeg -loglevel error -y -i "$src" -t 4 -an -r 12 \
        -vf "scale=360:-2:flags=lanczos" -loop 0 -lossless 0 -q:v 60 \
        -c:v libwebp_anim "$preview" </dev/null >/dev/null
    [ -s "$frame" ] || build_frame "$src" "$frame"
    width=$(target_width)
    playback=$anim_dir/$key-$width.mp4
    [ -s "$playback" ] || build_playback "$src" "$playback" "$width"
    glass_input=$playback
    [ -s "$playback" ] || glass_input=$src
    glass=$anim_dir/$(media_key "$glass_input")-glass.webp
    [ -s "$glass" ] || build_glass "$glass_input" "$glass"
}

apply_path() {
    if [ ! -f "$1" ]; then
        printf 'no such file: %s\n' "$1" >&2
        return 1
    fi
    if is_video "$1"; then
        apply_video "$1"
    else
        apply_still "$1"
    fi
}

restore() {
    [ -f "$video_marker" ] || return 0
    target=$(cat "$video_marker" 2>/dev/null)
    if [ ! -f "$target" ]; then
        rm -f "$video_marker"
        return 0
    fi
    apply_path "$target"
}

mkdir -p "$marker_dir" "$frames_dir" "$anim_dir" 2>/dev/null || true

mpv_dev=
node=$(intel_render_node) && [ -n "$node" ] && mpv_dev=" vaapi-device=$node"

case "${1:-}" in
    --restore) restore ;;
    --prepare) prepare "${2:-}"; exit 0 ;;
    *) apply_path "${1:-}" ;;
esac
