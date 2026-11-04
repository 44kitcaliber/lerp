#!/bin/sh
# Behaviour test for config/hypr-lerp/scripts/lerp-setwall.sh.
#
# Every case runs under env -i with a temporary XDG tree and a private PATH.
# awww, awww-daemon, mpvpaper, hyprctl, ffmpeg, notify-send, pgrep, pkill,
# setsid, nice, ionice, date and sleep are fakes in $T/bin; the fake process
# tools only look at PIDs recorded by the fake mpvpaper. No live wallpaper,
# compositor, notification or process is touched.
set -u

root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
script=$root/config/hypr-lerp/scripts/lerp-setwall.sh

base=${TMPDIR:-/tmp}
T=$(mktemp -d "$base/lerp-setwall.XXXXXX") || {
    echo "hypr-lerp-setwall: cannot create temporary directory" >&2
    exit 1
}

total=0
failures=0
ok() { total=$((total + 1)); printf 'ok %d - %s\n' "$total" "$1"; }
nok() { total=$((total + 1)); failures=$((failures + 1)); printf 'not ok %d - %s\n' "$total" "$1"; }
check() { desc=$1; shift; if "$@"; then ok "$desc"; else nok "$desc"; fi; }
eq() { [ "$1" = "$2" ]; }
neq() { [ "$1" != "$2" ]; }
exists() { [ -e "$1" ]; }
absent() { [ ! -e "$1" ]; }
nonempty() { [ -s "$1" ]; }
empty() { [ ! -s "$1" ]; }
has() { grep -qF -- "$2" "$1" 2>/dev/null; }
hasnt() { ! grep -qF -- "$2" "$1" 2>/dev/null; }
same() { cmp -s "$1" "$2"; }
marker_is() { [ "$(cat "$1" 2>/dev/null)" = "$2" ]; }
group_alive() { kill -0 "-$1" 2>/dev/null; }
group_gone() { ! group_alive "$1"; }

wait_until() {
    n=0
    while [ "$n" -lt 120 ]; do
        if "$@"; then return 0; fi
        sleep 0.05
        n=$((n + 1))
    done
    return 1
}

media_key() {
    printf '%s:%s' "$1" "$(stat -c %Y "$1" 2>/dev/null)" | md5sum | cut -c1-16
}

cleanup_procs() {
    if [ -f "$T/rec/procs" ]; then
        while IFS= read -r p; do
            [ -n "$p" ] && kill -KILL "$p" 2>/dev/null
        done <"$T/rec/procs"
        : >"$T/rec/procs"
    fi
}

cleanup() {
    rm -f "$T/config/lerp/wallpaper-video" 2>/dev/null
    rm -f "$T/config/lerp/wallpaper-video-play" 2>/dev/null
    rm -f "$T/config/lerp/wallpaper-video-glass" 2>/dev/null
    : >"$T/rec/no_spawn" 2>/dev/null || true
    cleanup_procs
    rm -rf "$T"
}
trap cleanup EXIT HUP INT TERM

# --------------------------------------------------------------------------
# Private tool directory
# --------------------------------------------------------------------------
mkdir -p "$T/bin" "$T/rec"

resolve() {
    c=$(command -v "$1" 2>/dev/null) || true
    case "$c" in
        /*) printf '%s\n' "$c"; return 0 ;;
    esac
    for d in /usr/bin /bin /usr/local/bin; do
        if [ -x "$d/$1" ]; then printf '%s\n' "$d/$1"; return 0; fi
    done
    return 1
}

for tool in sh cat cut md5sum stat mkdir rm mv basename readlink kill; do
    src=$(resolve "$tool") || {
        echo "hypr-lerp-setwall: required test tool missing: $tool" >&2
        exit 1
    }
    ln -s "$src" "$T/bin/$tool"
done
ln -s "$(resolve sleep)" "$T/bin/sleep.real"
ln -s "$(resolve date)" "$T/bin/date.real"
ln -s "$(resolve setsid)" "$T/bin/setsid.real"
jq_real=$(resolve jq) || {
    echo "hypr-lerp-setwall: jq is required" >&2
    exit 1
}
ln -s "$jq_real" "$T/bin/jq.real"

mkfake() {
    name=$1
    cat >"$T/bin/$name" <<'SH'
#!/bin/sh
SH
    cat >>"$T/bin/$name"
    sed "s#@T@#$T#g" "$T/bin/$name" >"$T/bin/$name.tmp"
    mv "$T/bin/$name.tmp" "$T/bin/$name"
    chmod +x "$T/bin/$name"
}

mkfake awww <<'SH'
rec=@T@/rec
line=awww
for a in "$@"; do line="$line|$a"; done
printf '%s\n' "$line" >>"$rec/awww.log"
case "${1:-}" in
    query)
        [ -e "$rec/awww_down" ] && exit 1
        printf 'currently displaying: image: %s\n' "$(cat "$rec/query_image" 2>/dev/null)"
        exit 0
        ;;
    img)
        [ -e "$rec/awww_fail" ] && exit 1
        printf '%s\n' "${2:-}" >"$rec/query_image"
        exit 0
        ;;
esac
exit 0
SH

mkfake awww-daemon <<'SH'
rec=@T@/rec
printf 'start\n' >>"$rec/daemon.log"
printf '%s\n' "$$" >"$rec/daemon.pid"
rm -f "$rec/awww_down"
exit 0
SH

mkfake mpvpaper <<'SH'
rec=@T@/rec
[ -e "$rec/no_spawn" ] && exit 0
line=mpvpaper
for a in "$@"; do line="$line|$a"; done
printf '%s\n' "$line" >>"$rec/mpvpaper.log"
printf '%s\n' "$$" >>"$rec/procs"
[ -e "$rec/mpv_exit" ] && exit 0
exec @T@/bin/sleep.real 60
SH

mkfake pgrep <<'SH'
rec=@T@/rec
name=
while [ $# -gt 0 ]; do
    case "$1" in
        -x) shift; name=${1:-} ;;
        -*) ;;
        *) name=$1 ;;
    esac
    shift
done
found=0
if [ "$name" = awww-daemon ]; then
    p=$(cat "$rec/daemon.pid" 2>/dev/null)
    if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
        printf '%s\n' "$p"
        found=1
    fi
elif [ "$name" = mpvpaper ] && [ -f "$rec/procs" ]; then
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        if kill -0 "$p" 2>/dev/null; then
            printf '%s\n' "$p"
            found=1
        fi
    done <"$rec/procs"
fi
[ "$found" -eq 1 ] || exit 1
exit 0
SH

mkfake pkill <<'SH'
rec=@T@/rec
sig=TERM
name=
while [ $# -gt 0 ]; do
    case "$1" in
        -CONT) sig=CONT ;;
        -TERM) sig=TERM ;;
        -KILL) sig=KILL ;;
        -x) shift; name=${1:-} ;;
        -*) ;;
        *) name=$1 ;;
    esac
    shift
done
printf '%s|%s\n' "$sig" "$name" >>"$rec/pkill.log"
[ "$name" = mpvpaper ] || exit 1
[ -f "$rec/procs" ] || exit 1
found=0
: >"$rec/procs.new"
while IFS= read -r p; do
    [ -n "$p" ] || continue
    if kill -0 "$p" 2>/dev/null; then
        kill -"$sig" "$p" 2>/dev/null && found=1
        if [ "$sig" = CONT ]; then
            printf '%s\n' "$p" >>"$rec/procs.new"
        fi
    fi
done <"$rec/procs"
mv "$rec/procs.new" "$rec/procs"
[ "$found" -eq 1 ] || exit 1
exit 0
SH

mkfake setsid <<'SH'
exec @T@/bin/setsid.real "$@"
SH

mkfake nice <<'SH'
if [ "${1:-}" = "-n" ]; then shift 2; fi
exec "$@"
SH

mkfake ionice <<'SH'
if [ "${1:-}" = "-c" ]; then shift 2; fi
exec "$@"
SH

mkfake date <<'SH'
rec=@T@/rec
if [ "${1:-}" = "+%s" ]; then
    n=$(cat "$rec/date_counter" 2>/dev/null)
    [ -n "$n" ] || n=1000000
    n=$((n + 1))
    printf '%s\n' "$n" >"$rec/date_counter"
    printf '%s\n' "$n"
    exit 0
fi
exec @T@/bin/date.real "$@"
SH

mkfake sleep <<'SH'
rec=@T@/rec
printf '%s\n' "$*" >>"$rec/sleep.log"
[ -e "$rec/real_sleep" ] && exec @T@/bin/sleep.real "$@"
exit 0
SH

mkfake hyprctl <<'SH'
rec=@T@/rec
printf 'hyprctl|%s\n' "$*" >>"$rec/hyprctl.log"
if [ "${1:-}" = "-j" ] && [ "${2:-}" = "monitors" ]; then
    [ -e "$rec/hyprctl_fail" ] && exit 1
    if [ -f "$rec/monitors.json" ]; then
        cat "$rec/monitors.json"
    else
        printf '[]\n'
    fi
    exit 0
fi
exit 0
SH

mkfake jq <<'SH'
rec=@T@/rec
[ -e "$rec/jq_fail" ] && exit 3
exec @T@/bin/jq.real "$@"
SH

mkfake ffmpeg <<'SH'
rec=@T@/rec
line=ffmpeg
last=
for a in "$@"; do
    line="$line|$a"
    last=$a
done
printf '%s\n' "$line" >>"$rec/ffmpeg.log"
[ -e "$rec/ffmpeg_fail_all" ] && exit 1
if [ -e "$rec/ffmpeg_fail_playback" ]; then
    for a in "$@"; do
        [ "$a" = "libx264" ] && exit 1
    done
fi
if [ -e "$rec/ffmpeg_fail_seek" ]; then
    for a in "$@"; do
        [ "$a" = "-ss" ] && exit 1
    done
fi
[ -n "$last" ] && printf 'fake media\n' >"$last"
exit 0
SH

mkfake magick <<'SH'
rec=@T@/rec
line=magick
last=
for a in "$@"; do
    line="$line|$a"
    last=$a
done
printf '%s\n' "$line" >>"$rec/magick.log"
[ -n "$last" ] && printf 'fake media\n' >"$last"
exit 0
SH

mkfake notify-send <<'SH'
rec=@T@/rec
line=notify-send
for a in "$@"; do line="$line|$a"; done
printf '%s\n' "$line" >>"$rec/notify.log"
[ -e "$rec/notify_fail" ] && exit 1
exit 0
SH

# --------------------------------------------------------------------------
# State and invocation helpers
# --------------------------------------------------------------------------
cache=$T/cache/lerp

reset_all() {
    rm -f "$T/config/lerp/wallpaper-video" 2>/dev/null
    rm -f "$T/config/lerp/wallpaper-video-play" 2>/dev/null
    rm -f "$T/config/lerp/wallpaper-video-glass" 2>/dev/null
    : >"$T/rec/no_spawn" 2>/dev/null || true
    cleanup_procs
    rm -rf "$T/config" "$T/cache" "$T/run" "$T/data" "$T/home" "$T/media"
    rm -rf "$T/rec"
    mkdir -p "$T/home" "$T/config" "$T/cache" "$T/run" "$T/data" "$T/tmp" "$T/media" "$T/rec"
    : >"$T/rec/procs"
    for log in awww mpvpaper pkill daemon ffmpeg magick notify hyprctl sleep date_counter; do
        : >"$T/rec/$log.log"
    done
    rm -f "$T/rec/date_counter"
}

set_monitors() { printf '%s\n' "$1" >"$T/rec/monitors.json"; }
hide_tool() { mv "$T/bin/$1" "$T/hidden.$1"; }
show_tool() { mv "$T/hidden.$1" "$T/bin/$1"; }

run_setwall() {
    env -i \
        HOME="$T/home" \
        XDG_CONFIG_HOME="$T/config" \
        XDG_CACHE_HOME="$T/cache" \
        XDG_RUNTIME_DIR="$T/run" \
        XDG_DATA_HOME="$T/data" \
        TMPDIR="$T/tmp" \
        TZ=UTC LC_ALL=C \
        PATH="$T/bin" \
        sh "$script" "$@"
}

out_file=$T/out
err_file=$T/err
run_capture() {
    run_setwall "$@" >"$out_file" 2>"$err_file"
    status=$?
}

expect_stdout() { printf '%s\n' "$1" >"$T/expected"; same "$out_file" "$T/expected"; }
expect_stderr() { printf '%s\n' "$1" >"$T/expected"; same "$err_file" "$T/expected"; }

make_video() {
    printf 'video\n' >"$1"
}

has_width() {
    for f in "$1"/*-"$2".mp4; do
        [ -f "$f" ] && return 0
    done
    return 1
}

# --------------------------------------------------------------------------
# 1. Still picture, success
# --------------------------------------------------------------------------
reset_all
mkdir -p "$T/config/lerp"
printf x >"$T/config/lerp/wallpaper-video"
printf x >"$T/config/lerp/wallpaper-video-play"
printf x >"$T/config/lerp/wallpaper-video-glass"
pic=$T/media/picture.png
printf 'picture\n' >"$pic"
run_capture "$pic"
check "still: status 0" eq "$status" 0
check "still: stdout is the picture path" expect_stdout "$pic"
check "still: stderr empty" empty "$err_file"
check "still: source marker removed" absent "$T/config/lerp/wallpaper-video"
check "still: play marker removed" absent "$T/config/lerp/wallpaper-video-play"
check "still: glass marker removed" absent "$T/config/lerp/wallpaper-video-glass"
check "still: awww img args" has "$T/rec/awww.log" "awww|img|$pic|--transition-type|grow|--transition-duration|0.9"
check "still: no ffmpeg" empty "$T/rec/ffmpeg.log"
check "still: no magick" empty "$T/rec/magick.log"
check "still: no mpvpaper" empty "$T/rec/mpvpaper.log"
check "still: no notification" empty "$T/rec/notify.log"

# --------------------------------------------------------------------------
# 1b. Extension classification is case-insensitive
# --------------------------------------------------------------------------
reset_all
pic=$T/media/photo.GIF
printf 'picture\n' >"$pic"
run_capture "$pic"
check "uppercase picture: status 0" eq "$status" 0
check "uppercase picture: no ffmpeg" empty "$T/rec/ffmpeg.log"

reset_all
video=$T/media/CLIP.MP4
make_video "$video"
run_capture --prepare "$video"
check "uppercase video: status 0" eq "$status" 0
check "uppercase video: cache built" has_width "$cache/anim" 1920

# --------------------------------------------------------------------------
# 2. Still picture, apply failure and notification
# --------------------------------------------------------------------------
reset_all
: >"$T/rec/awww_fail"
pic=$T/media/broken.png
printf 'picture\n' >"$pic"
run_capture "$pic"
check "still failure: status 1" eq "$status" 1
check "still failure: stdout empty" empty "$out_file"
check "still failure: stderr message" expect_stderr "lerp-setwall: awww could not apply $pic"
check "still failure: notification args" has "$T/rec/notify.log" "notify-send|-a|Lerp|Wallpaper|awww could not apply $pic"

# --------------------------------------------------------------------------
# 3. Missing path, zero arguments, unknown option, directory
# --------------------------------------------------------------------------
reset_all
run_capture
check "zero args: status 1" eq "$status" 1
check "zero args: stdout empty" empty "$out_file"
check "zero args: stderr line" expect_stderr "no such file: "
check "zero args: no notification" empty "$T/rec/notify.log"
check "zero args: no awww" empty "$T/rec/awww.log"
check "zero args: no daemon" empty "$T/rec/daemon.log"

reset_all
missing=$T/media/absent.png
run_capture "$missing"
check "missing path: status 1" eq "$status" 1
check "missing path: stderr line" expect_stderr "no such file: $missing"
check "missing path: no notification" empty "$T/rec/notify.log"

reset_all
run_capture --bogus
check "unknown option: status 1" eq "$status" 1
check "unknown option: stderr line" expect_stderr "no such file: --bogus"

reset_all
run_capture "$T/media"
check "directory: status 1" eq "$status" 1
check "directory: stderr line" expect_stderr "no such file: $T/media"

# --------------------------------------------------------------------------
# 4. Missing awww for a picture: markers and playback are cleaned first
# --------------------------------------------------------------------------
reset_all
mkdir -p "$T/config/lerp"
printf x >"$T/config/lerp/wallpaper-video"
printf x >"$T/config/lerp/wallpaper-video-play"
printf x >"$T/config/lerp/wallpaper-video-glass"
pic=$T/media/picture.jpg
printf 'picture\n' >"$pic"
hide_tool awww
run_capture "$pic"
hide_status=$status
show_tool awww
check "missing awww: status 1" eq "$hide_status" 1
check "missing awww: stderr message" expect_stderr "lerp-setwall: required tool is missing: awww"
check "missing awww: source marker removed" absent "$T/config/lerp/wallpaper-video"
check "missing awww: play marker removed" absent "$T/config/lerp/wallpaper-video-play"
check "missing awww: glass marker removed" absent "$T/config/lerp/wallpaper-video-glass"
check "missing awww: pkill attempted" nonempty "$T/rec/pkill.log"

# --------------------------------------------------------------------------
# 5. Video, success, playback and mpvpaper option string
# --------------------------------------------------------------------------
reset_all
set_monitors '[{"name":"DP-1","width":1920,"scale":1}]'
video=$T/media/clip.mp4
make_video "$video"
key=$(media_key "$video")
frame=$cache/frames/$key.png
run_capture "$video"
check "video: status 0" eq "$status" 0
check "video: stdout is frame path" expect_stdout "$frame"
check "video: frame non-empty" nonempty "$frame"
check "video: source marker" marker_is "$T/config/lerp/wallpaper-video" "$video"
check "video: awww frame transition" has "$T/rec/awww.log" "awww|img|$frame|--transition-type|grow|--transition-duration|0.8"
check "video: ffmpeg made the frame" has "$T/rec/ffmpeg.log" "$frame"
play=$cache/anim/$key-1920.mp4
check "video: play marker appears" wait_until marker_is "$T/config/lerp/wallpaper-video-play" "$play"
check "video: playback file non-empty" nonempty "$play"
check "video: mpvpaper started" wait_until nonempty "$T/rec/mpvpaper.log"
check "video: mpvpaper has -o" has "$T/rec/mpvpaper.log" "mpvpaper|-o|"
check "video: mpvpaper socket" has "$T/rec/mpvpaper.log" "input-ipc-server=$T/run/lerp-mpv-DP-1.sock"
check "video: mpvpaper output" has "$T/rec/mpvpaper.log" "|DP-1|$play"
check "video: mpvpaper fixed options" has "$T/rec/mpvpaper.log" "no-audio loop-file=inf profile=fast panscan=1.0 hwdec=vaapi"
check "video: mpvpaper remaining options" has "$T/rec/mpvpaper.log" "vd-lavc-threads=2 framedrop=vo"
check "video: watchdog pid file" nonempty "$cache/wallsup.pid"
group=$(cat "$cache/wallsup.pid")
check "video: watchdog group alive" group_alive "$group"

# --------------------------------------------------------------------------
# 6. Video, first frame seek fails: retry without -ss
# --------------------------------------------------------------------------
reset_all
set_monitors '[{"name":"DP-1","width":1920,"scale":1}]'
: >"$T/rec/ffmpeg_fail_seek"
video=$T/media/seek.mp4
make_video "$video"
key=$(media_key "$video")
frame=$cache/frames/$key.png
run_capture "$video"
check "seek fallback: status 0" eq "$status" 0
check "seek fallback: stdout frame" expect_stdout "$frame"
check "seek fallback: frame exists" nonempty "$frame"
sed -n '1p' "$T/rec/ffmpeg.log" >"$T/line1"
sed -n '2p' "$T/rec/ffmpeg.log" >"$T/line2"
check "seek fallback: first attempt had -ss" has "$T/line1" "|-ss|"
check "seek fallback: second attempt had no -ss" hasnt "$T/line2" "|-ss|"
check "seek fallback: second attempt wrote the frame" has "$T/line2" "$frame"

# --------------------------------------------------------------------------
# 7. Video with ffmpeg or mpvpaper missing
# --------------------------------------------------------------------------
reset_all
video=$T/media/no-ffmpeg.mp4
make_video "$video"
hide_tool ffmpeg
run_capture "$video"
hide_status=$status
show_tool ffmpeg
check "missing ffmpeg: status 1" eq "$hide_status" 1
check "missing ffmpeg: stderr" expect_stderr "lerp-setwall: required tool is missing: ffmpeg"
check "missing ffmpeg: no marker" absent "$T/config/lerp/wallpaper-video"
check "missing ffmpeg: notification body" has "$T/rec/notify.log" "notify-send|-a|Lerp|Wallpaper|required tool is missing: ffmpeg"

reset_all
video=$T/media/no-mpvpaper.webm
make_video "$video"
hide_tool mpvpaper
run_capture "$video"
hide_status=$status
show_tool mpvpaper
check "missing mpvpaper: status 1" eq "$hide_status" 1
check "missing mpvpaper: stderr" expect_stderr "lerp-setwall: required tool is missing: mpvpaper"
check "missing mpvpaper: no marker" absent "$T/config/lerp/wallpaper-video"

reset_all
set_monitors '[{"name":"DP-1","width":1920,"scale":1}]'
video=$T/media/no-awww.mp4
make_video "$video"
key=$(media_key "$video")
frame=$cache/frames/$key.png
hide_tool awww
run_capture "$video"
hide_status=$status
show_tool awww
check "missing awww video: status 1" eq "$hide_status" 1
check "missing awww video: stdout empty" empty "$out_file"
check "missing awww video: frame cached" nonempty "$frame"
check "missing awww video: source marker kept" marker_is "$T/config/lerp/wallpaper-video" "$video"
check "missing awww video: no playback started" empty "$T/rec/mpvpaper.log"

# --------------------------------------------------------------------------
# 8. Restore with no marker
# --------------------------------------------------------------------------
reset_all
run_capture --restore
check "restore no-op: status 0" eq "$status" 0
check "restore no-op: stdout empty" empty "$out_file"
check "restore no-op: stderr empty" empty "$err_file"
check "restore no-op: no awww" empty "$T/rec/awww.log"
check "restore no-op: no mpvpaper" empty "$T/rec/mpvpaper.log"
check "restore no-op: no daemon" empty "$T/rec/daemon.log"

# --------------------------------------------------------------------------
# 9. Restore with a missing target
# --------------------------------------------------------------------------
reset_all
mkdir -p "$T/config/lerp"
printf '%s\n' "$T/media/gone.mp4" >"$T/config/lerp/wallpaper-video"
printf 'old play\n' >"$T/config/lerp/wallpaper-video-play"
printf 'old glass\n' >"$T/config/lerp/wallpaper-video-glass"
run_capture --restore
check "restore missing: status 0" eq "$status" 0
check "restore missing: stdout empty" empty "$out_file"
check "restore missing: stderr empty" empty "$err_file"
check "restore missing: source marker removed" absent "$T/config/lerp/wallpaper-video"
check "restore missing: play marker kept" exists "$T/config/lerp/wallpaper-video-play"
check "restore missing: glass marker kept" exists "$T/config/lerp/wallpaper-video-glass"
check "restore missing: no apply" empty "$T/rec/awww.log"

reset_all
mkdir -p "$T/config/lerp"
printf '\n' >"$T/config/lerp/wallpaper-video"
run_capture --restore
check "restore empty marker: status 0" eq "$status" 0
check "restore empty marker: removed" absent "$T/config/lerp/wallpaper-video"

# --------------------------------------------------------------------------
# 10. --prepare video, cache reuse, and mtime key change
# --------------------------------------------------------------------------
reset_all
set_monitors '[{"name":"DP-1","width":2560,"scale":1}]'
video=$T/media/prepare.mp4
make_video "$video"
key=$(media_key "$video")
frame=$cache/frames/$key.png
thumb=$cache/thumbs/$key.jpg
preview=$cache/thumbs/$key.webp
play=$cache/anim/$key-2560.mp4
run_capture --prepare "$video"
check "prepare: status 0" eq "$status" 0
check "prepare: stdout empty" empty "$out_file"
check "prepare: thumb exists" nonempty "$thumb"
check "prepare: preview exists" nonempty "$preview"
check "prepare: frame exists" nonempty "$frame"
check "prepare: playback exists" nonempty "$play"
glass_key=$(media_key "$play")
glass=$cache/anim/$glass_key-glass.webp
check "prepare: glass exists" nonempty "$glass"
check "prepare: preview quality" has "$T/rec/ffmpeg.log" "-lossless|0|-q:v|60"
check "prepare: glass quality" has "$T/rec/ffmpeg.log" "-lossless|0|-q:v|45|-compression_level|3"
check "prepare: five encoders" eq "$(wc -l <"$T/rec/ffmpeg.log")" 5
check "prepare: no awww" empty "$T/rec/awww.log"
check "prepare: no mpvpaper" empty "$T/rec/mpvpaper.log"
check "prepare: no source marker" absent "$T/config/lerp/wallpaper-video"

run_capture --prepare "$video"
check "prepare reuse: status 0" eq "$status" 0
check "prepare reuse: no extra encoders" eq "$(wc -l <"$T/rec/ffmpeg.log")" 5

touch -t 203001010101 "$video"
newkey=$(media_key "$video")
newframe=$cache/frames/$newkey.png
newpreview=$cache/thumbs/$newkey.webp
check "prepare mtime: key changed" neq "$newkey" "$key"
run_capture --prepare "$video"
check "prepare mtime: status 0" eq "$status" 0
check "prepare mtime: new frame" nonempty "$newframe"
check "prepare mtime: new preview" nonempty "$newpreview"
check "prepare mtime: old frame kept" nonempty "$frame"
check "prepare mtime: old preview kept" nonempty "$preview"
check "prepare mtime: two encoder sets" eq "$(wc -l <"$T/rec/ffmpeg.log")" 10

# --------------------------------------------------------------------------
# 10b. --prepare glass falls back to the source when playback encoding fails
# --------------------------------------------------------------------------
reset_all
set_monitors '[{"name":"DP-1","width":2560,"scale":1}]'
: >"$T/rec/ffmpeg_fail_playback"
video=$T/media/prepare-source-glass.mp4
make_video "$video"
key=$(media_key "$video")
play=$cache/anim/$key-2560.mp4
glass=$cache/anim/$key-glass.webp
run_capture --prepare "$video"
check "prepare fallback: status 0" eq "$status" 0
check "prepare fallback: stdout empty" empty "$out_file"
check "prepare fallback: playback absent" absent "$play"
check "prepare fallback: source-key glass" nonempty "$glass"
grep -F -- "-glass.part.webp" "$T/rec/ffmpeg.log" >"$T/glass.line"
check "prepare fallback: glass encoder ran" nonempty "$T/glass.line"
check "prepare fallback: glass input is source" has "$T/glass.line" "|$video|"
check "prepare fallback: glass input is not missing playback" hasnt "$T/glass.line" "$play"
check "prepare fallback: glass quality" has "$T/glass.line" "-lossless|0|-q:v|45|-compression_level|3"

# --------------------------------------------------------------------------
# 11. --prepare no-ops
# --------------------------------------------------------------------------
reset_all
pic=$T/media/prepare.png
printf 'picture\n' >"$pic"
run_capture --prepare "$pic"
check "prepare picture: status 0" eq "$status" 0
check "prepare picture: silent" empty "$out_file"
check "prepare picture: no encoder" empty "$T/rec/ffmpeg.log"
check "prepare picture: no awww" empty "$T/rec/awww.log"
check "prepare picture: no mpvpaper" empty "$T/rec/mpvpaper.log"
check "prepare picture: no hyprctl" empty "$T/rec/hyprctl.log"

reset_all
run_capture --prepare "$T/media/missing.mp4"
check "prepare missing video: status 0" eq "$status" 0
check "prepare missing video: silent" empty "$out_file"
check "prepare missing video: no encoder" empty "$T/rec/ffmpeg.log"
check "prepare missing video: no hyprctl" empty "$T/rec/hyprctl.log"

reset_all
run_capture --prepare
check "prepare no argument: status 0" eq "$status" 0
check "prepare no argument: silent" empty "$out_file"
check "prepare no argument: no encoder" empty "$T/rec/ffmpeg.log"
check "prepare no argument: no hyprctl" empty "$T/rec/hyprctl.log"

reset_all
video=$T/media/prepare-no-ffmpeg.mp4
make_video "$video"
hide_tool ffmpeg
run_capture --prepare "$video"
hide_status=$status
show_tool ffmpeg
check "prepare without ffmpeg: status 0" eq "$hide_status" 0
check "prepare without ffmpeg: stdout empty" empty "$out_file"
check "prepare without ffmpeg: no source marker" absent "$T/config/lerp/wallpaper-video"

# --------------------------------------------------------------------------
# 12. Target width rules
# --------------------------------------------------------------------------
width_case() {
    wdesc=$1
    json=$2
    mode=$3
    expected=$4
    reset_all
    set_monitors "$json"
    [ "$mode" = hyprctl ] && : >"$T/rec/hyprctl_fail"
    [ "$mode" = jq ] && : >"$T/rec/jq_fail"
    video=$T/media/width.mp4
    make_video "$video"
    run_capture --prepare "$video"
    check "$wdesc: status 0" eq "$status" 0
    check "$wdesc: width $expected" has_width "$cache/anim" "$expected"
}

width_case "width max over scale" '[{"name":"DP-1","width":3840,"scale":2},{"name":"HDMI-A-1","width":1920,"scale":1}]' none 1920
width_case "width empty monitors" '[]' none 1920
width_case "width hyprctl failure" '[]' hyprctl 1920
width_case "width jq failure" '[]' jq 1920
width_case "width below floor" '[{"name":"eDP-1","width":1024,"scale":1}]' none 1280
width_case "width at floor" '[{"name":"eDP-1","width":1280,"scale":1}]' none 1280

# --------------------------------------------------------------------------
# 13. No monitor names: one ALL playback and socket
# --------------------------------------------------------------------------
reset_all
set_monitors '[{"width":1920,"scale":1}]'
video=$T/media/all.mp4
make_video "$video"
key=$(media_key "$video")
run_capture "$video"
check "ALL: status 0" eq "$status" 0
play=$cache/anim/$key-1920.mp4
check "ALL: play marker" wait_until marker_is "$T/config/lerp/wallpaper-video-play" "$play"
check "ALL: mpvpaper started" wait_until nonempty "$T/rec/mpvpaper.log"
check "ALL: single output" has "$T/rec/mpvpaper.log" "|ALL|$play"
check "ALL: socket name" has "$T/rec/mpvpaper.log" "lerp-mpv-ALL.sock"

# --------------------------------------------------------------------------
# 14. Video replacement stops the old watchdog and rewrites the play marker
# --------------------------------------------------------------------------
reset_all
set_monitors '[{"name":"DP-1","width":1920,"scale":1}]'
video_a=$T/media/a.mp4
video_b=$T/media/b.mkv
make_video "$video_a"
make_video "$video_b"
run_capture "$video_a"
check "replace A: status 0" eq "$status" 0
key_a=$(media_key "$video_a")
play_a=$cache/anim/$key_a-1920.mp4
check "replace A: play marker" wait_until marker_is "$T/config/lerp/wallpaper-video-play" "$play_a"
check "replace A: mpvpaper" wait_until nonempty "$T/rec/mpvpaper.log"
run_capture "$video_b"
check "replace B: status 0" eq "$status" 0
key_b=$(media_key "$video_b")
play_b=$cache/anim/$key_b-1920.mp4
check "replace B: source marker" marker_is "$T/config/lerp/wallpaper-video" "$video_b"
check "replace B: play marker" wait_until marker_is "$T/config/lerp/wallpaper-video-play" "$play_b"
check "replace B: playback exists" nonempty "$play_b"
check "replace B: watchdog stopped twice" [ "$(grep -cF 'TERM|mpvpaper' "$T/rec/pkill.log")" -ge 2 ]
glass_b=$cache/anim/$(media_key "$play_b")-glass.webp
check "replace B: glass marker" wait_until marker_is "$T/config/lerp/wallpaper-video-glass" "$glass_b"

# --------------------------------------------------------------------------
# 15. Video to picture removes every marker and stops playback
# --------------------------------------------------------------------------
reset_all
set_monitors '[{"name":"DP-1","width":1920,"scale":1}]'
video=$T/media/playing.mp4
make_video "$video"
run_capture "$video"
check "to picture: video started" wait_until nonempty "$T/rec/mpvpaper.log"
key=$(media_key "$video")
play=$cache/anim/$key-1920.mp4
check "to picture: play marker" wait_until marker_is "$T/config/lerp/wallpaper-video-play" "$play"
glass=$cache/anim/$(media_key "$play")-glass.webp
check "to picture: glass marker" wait_until marker_is "$T/config/lerp/wallpaper-video-glass" "$glass"
group=$(cat "$cache/wallsup.pid")
check "to picture: watchdog group alive" group_alive "$group"
pic=$T/media/after.png
printf 'picture\n' >"$pic"
run_capture "$pic"
check "to picture: status 0" eq "$status" 0
check "to picture: stdout picture" expect_stdout "$pic"
check "to picture: source marker removed" absent "$T/config/lerp/wallpaper-video"
check "to picture: play marker removed" absent "$T/config/lerp/wallpaper-video-play"
check "to picture: glass marker removed" absent "$T/config/lerp/wallpaper-video-glass"
check "to picture: pid file removed" absent "$cache/wallsup.pid"
check "to picture: watchdog group terminated" wait_until group_gone "$group"
check "to picture: CONT recorded" has "$T/rec/pkill.log" "CONT|mpvpaper"
check "to picture: TERM recorded" has "$T/rec/pkill.log" "TERM|mpvpaper"
check "to picture: KILL recorded" has "$T/rec/pkill.log" "KILL|mpvpaper"
check "to picture: picture applied" has "$T/rec/awww.log" "awww|img|$pic|--transition-type|grow|--transition-duration|0.9"
check "to picture: cached playback kept" nonempty "$play"
check "to picture: cached glass kept" nonempty "$glass"

# --------------------------------------------------------------------------
# 16. Notification absent or failing
# --------------------------------------------------------------------------
reset_all
pic=$T/media/notify.png
printf 'picture\n' >"$pic"
: >"$T/rec/awww_fail"
: >"$T/rec/notify_fail"
run_capture "$pic"
check "notify failure: status 1" eq "$status" 1
check "notify failure: stderr unchanged" expect_stderr "lerp-setwall: awww could not apply $pic"

reset_all
pic=$T/media/notify-absent.png
printf 'picture\n' >"$pic"
: >"$T/rec/awww_fail"
hide_tool notify-send
run_capture "$pic"
hide_status=$status
show_tool notify-send
check "notify absent: status 1" eq "$hide_status" 1
check "notify absent: stderr unchanged" expect_stderr "lerp-setwall: awww could not apply $pic"
check "notify absent: no notifier log" empty "$T/rec/notify.log"

# --------------------------------------------------------------------------
if [ "$failures" -eq 0 ]; then
    printf 'hypr-lerp-setwall: ok (%d assertions)\n' "$total"
    exit 0
fi
printf 'hypr-lerp-setwall: %d of %d assertions failed\n' "$failures" "$total" >&2
exit 1
