#!/bin/sh
# Behaviour checks for lerp-wallpause.sh and lerp-make-sounds.
#
# Everything runs through env -i in a throw-away XDG tree with fake tools on
# PATH. No real mpvpaper, socket, or audio tool is ever reached.

set -u

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
PAUSE=$ROOT/config/hypr-lerp/scripts/lerp-wallpause.sh
SOUNDS=$ROOT/config/hypr-lerp/scripts/lerp-make-sounds

BASE=${TMPDIR:-/tmp/lerp-test}
[ -d "$BASE" ] || BASE=/tmp
T=$(mktemp -d "$BASE/lerp-small-scripts.XXXXXX") || exit 1
trap 'rm -rf "$T"' 0 1 2 15

P=0
F=0
S=0
ok() { P=$((P + 1)); printf 'ok %d - %s\n' "$P" "$1"; }
no() {
    F=$((F + 1)); printf 'not ok %d - %s\n' "$((P + F))" "$1"
    if [ "$#" -gt 1 ] && [ -f "$2" ]; then sed 's/^/    /' "$2" >&2; fi
}
st() { if [ "$S" -eq "$2" ]; then ok "$1"; else no "$1 (status $S, wanted $2)"; fi; }
eq() { if cmp -s "$2" "$3"; then ok "$1"; else no "$1 (content differs)"; fi; }
has() { if grep -Fq -- "$2" "$3" 2>/dev/null; then ok "$1"; else no "$1 (missing: $2)" "$3"; fi; }
hasnt() { if grep -Fq -- "$2" "$3" 2>/dev/null; then no "$1 (found: $2)" "$3"; else ok "$1"; fi; }
hasre() { if grep -Eq -- "$2" "$3" 2>/dev/null; then ok "$1"; else no "$1 (missing pattern: $2)" "$3"; fi; }
empty() { if [ -s "$2" ]; then no "$1 (not empty)" "$2"; else ok "$1"; fi; }
lines() { if [ -f "$1" ]; then grep -c . "$1" 2>/dev/null || :; else printf '0\n'; fi; }
queries() { if [ -f "$T/rec/awww.log" ]; then grep -c '^query' "$T/rec/awww.log" 2>/dev/null || :; else printf '0\n'; fi; }
imgs() { { grep '^img ' "$T/rec/awww.log" 2>/dev/null || :; } >"$T/imgs"; }
before() { # name file first-pattern second-pattern
    a=$(grep -n -E -- "$3" "$2" 2>/dev/null | head -n 1 | cut -d: -f1)
    b=$(grep -n -E -- "$4" "$2" 2>/dev/null | head -n 1 | cut -d: -f1)
    if [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; then ok "$1"; else no "$1 ($3 line '$a' not before $4 line '$b')"; fi
}

mkdir -p "$T/home" "$T/config/lerp" "$T/cache" "$T/run" "$T/data" "$T/tmp" \
         "$T/bin" "$T/sys" "$T/rec" "$T/state" "$T/wall" "$T/dev" "$T/repo"

# A deliberately small system path: no wallpaper, audio, notification or IPC
# tool can leak in from the caller.
for c in sh env basename dirname readlink sed grep head cut tr cat mkdir rm mv \
         stat md5sum jq seq timeout setsid kill awk od cmp chmod ln touch sleep \
         date python3; do
    p=$(command -v "$c" 2>/dev/null) && ln -s "$p" "$T/sys/$c"
done

put() { sed "s|@T@|$T|g" >"$1"; chmod 0755 "$1"; }

put "$T/bin/awww" <<'EOF'
#!/bin/sh
T=@T@
printf '%s\n' "awww $*" >> "$T/rec/all.log"
printf '%s\n' "$*" >> "$T/rec/awww.log"
case "${1-}" in
  query)
    if [ -f "$T/state/late-ready" ] && [ ! -s "$T/state/daemon-pid" ]; then exit 1; fi
    [ -f "$T/state/query" ] || exit 1
    cat "$T/state/query"
    ;;
  img)
    [ -f "$T/state/awww-img-fail" ] && exit 1
    exit 0
    ;;
esac
exit 0
EOF

put "$T/bin/awww-daemon" <<'EOF'
#!/bin/sh
T=@T@
printf '%s\n' "awww-daemon $*" >> "$T/rec/all.log"
printf '%s\n' "awww-daemon $*" >> "$T/rec/awww-daemon.log"
printf '%s\n' "$$" > "$T/state/daemon-pid"
exit 0
EOF

put "$T/bin/pgrep" <<'EOF'
#!/bin/sh
T=@T@
printf '%s\n' "pgrep $*" >> "$T/rec/all.log"
printf '%s\n' "$*" >> "$T/rec/pgrep.log"
case "${1-} ${2-}" in
  '-x mpvpaper') [ -s "$T/state/mpvpaper" ] ;;
  '-x awww-daemon') [ -s "$T/state/daemon-pid" ] ;;
  *) exit 1 ;;
esac
EOF

put "$T/bin/pkill" <<'EOF'
#!/bin/sh
T=@T@
printf '%s\n' "pkill $*" >> "$T/rec/all.log"
printf '%s\n' "$*" >> "$T/rec/pkill.log"
for a in "$@"; do
    if [ "$a" = mpvpaper ]; then
        case " $* " in
          *' -TERM '*|*' -KILL '*) : > "$T/state/mpvpaper" ;;
        esac
    fi
done
exit 0
EOF

put "$T/bin/mpvpaper" <<'EOF'
#!/bin/sh
T=@T@
printf '%s\n' "mpvpaper $*" >> "$T/rec/all.log"
exit 0
EOF

put "$T/bin/date" <<'EOF'
#!/bin/sh
T=@T@
printf '%s\n' "date $*" >> "$T/rec/all.log"
case "${1-}" in
  +%-H) printf '%s\n' "${FAKE_HOUR:-12}" ;;
  +%-M) printf '%s\n' "${FAKE_MIN:-0}" ;;
  +%s) printf '%s\n' "${FAKE_EPOCH:-1000000000}" ;;
  *) /bin/date "$@" ;;
esac
EOF

put "$T/bin/sleep" <<'EOF'
#!/bin/sh
T=@T@
printf '%s\n' "sleep $*" >> "$T/rec/all.log"
printf '%s\n' "$*" >> "$T/rec/sleep.log"
if [ "${REAL_SLEEP:-0}" = 1 ]; then exec /bin/sleep "$@"; fi
exit 0
EOF

put "$T/bin/nice" <<'EOF'
#!/bin/sh
while [ "$#" -gt 0 ]; do
    case "$1" in
      -n|--adjustment) shift 2 ;;
      -*) shift ;;
      *) break ;;
    esac
done
exec "$@"
EOF

put "$T/bin/ionice" <<'EOF'
#!/bin/sh
while [ "$#" -gt 0 ]; do
    case "$1" in
      -c|-n|-t|-p) shift 2 ;;
      -*) shift ;;
      *) break ;;
    esac
done
exec "$@"
EOF

put "$T/bin/magick" <<'EOF'
#!/bin/sh
T=@T@
printf '%s\n' "magick $*" >> "$T/rec/all.log"
printf '%s\n' "$*" >> "$T/rec/magick.log"
mode=$(cat "$T/state/magick-mode" 2>/dev/null || :)
case "$mode" in
  fail) printf 'magick: synthetic failure\n' >&2; exit 1 ;;
  fallback)
    case " $* " in
      *' blend '*) printf 'magick: blend unsupported\n' >&2; exit 1 ;;
    esac
    ;;
esac
last=
for a in "$@"; do last=$a; done
[ -n "$last" ] && printf 'blend\n' > "$last"
exit 0
EOF

put "$T/bin/nc" <<'EOF'
#!/bin/sh
T=@T@
printf '%s\n' "nc $*" >> "$T/rec/all.log"
printf '%s\n' "$*" >> "$T/rec/nc.log"
sock=
for a in "$@"; do sock=$a; done
base=$(basename -- "$sock")
cat > "$T/rec/payload-$base"
if [ -f "$T/state/nc-hang-$base" ]; then /bin/sleep 2; fi
fail=$(cat "$T/state/nc-fail" 2>/dev/null || :)
if [ -n "$fail" ] && [ "$fail" = "$base" ]; then
    code=3
    [ -f "$T/state/nc-status" ] && code=$(cat "$T/state/nc-status")
    exit "$code"
fi
exit 0
EOF

put "$T/bin/lerp-dev" <<'EOF'
#!/bin/sh
T=@T@
printf '%s\n' "lerp-dev $*" >> "$T/rec/all.log"
printf '%s\n' "$@" >> "$T/rec/lerp-dev.log"
printf 'lerp-dev stdout\n'
printf 'lerp-dev stderr\n' >&2
exit 0
EOF

for n in ok 42; do
    put "$T/dev/$n" <<EOF
#!/bin/sh
printf '%s\n' "\$@" > "$T/rec/dev-$n.log"
printf 'dev-$n stdout\n'
printf 'dev-$n stderr\n' >&2
exit $([ "$n" = 42 ] && printf 42 || printf 0)
EOF
done
: >"$T/dev/noexec"
chmod 0644 "$T/dev/noexec"

mkdir -p "$T/bin-noaww" "$T/bin-nolerp"
for f in "$T"/bin/*; do
    b=$(basename "$f")
    case "$b" in
      awww|awww-daemon) ;;
      *) ln -s "$f" "$T/bin-noaww/$b" ;;
    esac
    [ "$b" = lerp-dev ] || ln -s "$f" "$T/bin-nolerp/$b"
done

make_restore() {
    mkdir -p "$T/config/hypr-lerp/scripts"
    put "$T/config/hypr-lerp/scripts/lerp-setwall.sh" <<'EOF'
#!/bin/sh
T=@T@
printf '%s\n' "$*" >> "$T/rec/restore.log"
printf 'restore-stdout\n'
printf 'restore-stderr\n' >&2
status=0
if [ -f "$T/state/restore-status" ]; then status=$(cat "$T/state/restore-status"); fi
exit "$status"
EOF
}

fresh() {
    rm -rf "$T/rec" "$T/state" "$T/cache" "$T/config/lerp" "$T/run" \
           "$T/data" "$T/tmp" "$T/out" "$T/err"
    mkdir -p "$T/rec" "$T/state" "$T/cache" "$T/config/lerp" "$T/run" \
             "$T/data" "$T/tmp"
    FAKE_HOUR=12
    FAKE_MIN=0
    FAKE_EPOCH=1000000000
    RUNTIME=$T/run
    RPATH=$T/bin:$T/sys
    LERP_DEV=
}

run() { # script [args...]
    script=$1
    shift
    env -i \
        HOME="$T/home" \
        XDG_CONFIG_HOME="$T/config" \
        XDG_CACHE_HOME="$T/cache" \
        XDG_RUNTIME_DIR="$RUNTIME" \
        XDG_DATA_HOME="$T/data" \
        TMPDIR="$T/tmp" \
        TZ=UTC \
        LC_ALL=C \
        PATH="$RPATH" \
        LERP_DEV="$LERP_DEV" \
        FAKE_HOUR="$FAKE_HOUR" \
        FAKE_MIN="$FAKE_MIN" \
        FAKE_EPOCH="$FAKE_EPOCH" \
        sh "$script" "$@" >"$T/out" 2>"$T/err"
    S=$?
}

waitfor() { # file
    n=0
    while [ ! -s "$1" ] && [ "$n" -lt 100 ]; do
        sleep 0.02
        n=$((n + 1))
    done
}

for f in "$PAUSE" "$SOUNDS"; do
    if [ -x "$f" ]; then ok "executable: $(basename "$f")"; else no "executable: $(basename "$f")"; fi
done

# ── lerp-wallpause.sh (spec 6.5) ───────────────────────────────────────────

HAVE_PY=0
command -v python3 >/dev/null 2>&1 && HAVE_PY=1
mksock() {
    python3 - "$1" <<'PY'
import socket, sys
s = socket.socket(socket.AF_UNIX)
s.bind(sys.argv[1])
s.listen(1)
s.close()
PY
}

fresh
run "$PAUSE" DP-1 pause
st "wallpause no sockets exit 0" 0
if [ ! -e "$T/rec/nc.log" ]; then ok "wallpause no sockets no nc"; else no "wallpause no sockets no nc"; fi

if [ "$HAVE_PY" = 1 ]; then
    fresh
    RUNTIME=$T/run/wp1
    mkdir -p "$RUNTIME"
    mksock "$RUNTIME/lerp-mpv-DP-1.sock"
    run "$PAUSE" DP-1 pause
    st "wallpause DP-1 pause exit 0" 0
    if [ "$(lines "$T/rec/nc.log")" -eq 1 ]; then ok "wallpause one nc send"; else no "wallpause one nc send ($(lines "$T/rec/nc.log"))"; fi
    printf '%s\n' "-U -N $RUNTIME/lerp-mpv-DP-1.sock" >"$T/exp"
    eq "wallpause nc args" "$T/exp" "$T/rec/nc.log"
    printf '%s\n' '{"command":["set_property","pause",true]}' >"$T/exp"
    eq "wallpause pause payload" "$T/exp" "$T/rec/payload-lerp-mpv-DP-1.sock"
    empty "wallpause stdout" "$T/out"
    empty "wallpause stderr" "$T/err"

    fresh
    RUNTIME=$T/run/wp2
    mkdir -p "$RUNTIME"
    mksock "$RUNTIME/lerp-mpv-DP-1.sock"
    for arg in resume "" PAUSE; do
        run "$PAUSE" DP-1 "$arg"
        st "wallpause '$arg' exit 0" 0
        printf '%s\n' '{"command":["set_property","pause",false]}' >"$T/exp"
        eq "wallpause '$arg' sends false" "$T/exp" "$T/rec/payload-lerp-mpv-DP-1.sock"
    done
    run "$PAUSE" DP-1
    st "wallpause missing arg exit 0" 0
    eq "wallpause missing arg sends false" "$T/exp" "$T/rec/payload-lerp-mpv-DP-1.sock"

    fresh
    RUNTIME=$T/run/wp3
    mkdir -p "$RUNTIME"
    mksock "$RUNTIME/lerp-mpv-DP-1.sock"
    mksock "$RUNTIME/lerp-mpv-DP-2.sock"
    run "$PAUSE" all pause
    st "wallpause all exit 0" 0
    if [ "$(lines "$T/rec/nc.log")" -eq 2 ]; then ok "wallpause all two sends"; else no "wallpause all two sends ($(lines "$T/rec/nc.log"))"; fi
    has "wallpause all DP-1 socket" "$RUNTIME/lerp-mpv-DP-1.sock" "$T/rec/nc.log"
    has "wallpause all DP-2 socket" "$RUNTIME/lerp-mpv-DP-2.sock" "$T/rec/nc.log"
    printf '%s\n' '{"command":["set_property","pause",true]}' >"$T/exp"
    eq "wallpause all DP-1 payload" "$T/exp" "$T/rec/payload-lerp-mpv-DP-1.sock"
    eq "wallpause all DP-2 payload" "$T/exp" "$T/rec/payload-lerp-mpv-DP-2.sock"

    fresh
    RUNTIME=$T/run/wp4
    mkdir -p "$RUNTIME"
    mksock "$RUNTIME/lerp-mpv-DP-1.sock"
    : >"$RUNTIME/lerp-mpv-X.sock"
    : >"$RUNTIME/lerp-mpv-Y.sock.tmp"
    mksock "$RUNTIME/lerp-mpv-HDMI-A-1.sock"
    run "$PAUSE" all pause
    st "wallpause skips regular files exit 0" 0
    hasnt "wallpause regular socket-like file skipped" 'lerp-mpv-X.sock' "$T/rec/nc.log"
    hasnt "wallpause .tmp outside glob" 'lerp-mpv-Y.sock.tmp' "$T/rec/nc.log"
    if [ ! -e "$T/rec/payload-lerp-mpv-X.sock" ] && [ ! -e "$T/rec/payload-lerp-mpv-Y.sock.tmp" ]; then ok "wallpause no payload for skipped files"; else no "wallpause no payload for skipped files"; fi
    : >"$T/rec/nc.log"
    run "$PAUSE" DP-1 pause
    if [ "$(lines "$T/rec/nc.log")" -eq 1 ]; then ok "wallpause specific output excludes others"; else no "wallpause specific output excludes others"; fi

    fresh
    RUNTIME=$T/run/wp5
    mkdir -p "$RUNTIME"
    mksock "$RUNTIME/lerp-mpv-DP-1.sock"
    mksock "$RUNTIME/lerp-mpv-DP-2.sock"
    printf 'lerp-mpv-DP-2.sock\n' >"$T/state/nc-fail"
    run "$PAUSE" all pause
    st "wallpause last failing send status" 3
    if [ "$(lines "$T/rec/nc.log")" -eq 2 ]; then ok "wallpause failure does not stop later sends"; else no "wallpause failure does not stop later sends"; fi
    fresh
    mkdir -p "$RUNTIME"
    mksock "$RUNTIME/lerp-mpv-DP-1.sock"
    mksock "$RUNTIME/lerp-mpv-DP-2.sock"
    printf 'lerp-mpv-DP-1.sock\n' >"$T/state/nc-fail"
    run "$PAUSE" all pause
    st "wallpause earlier failure masked by success" 0

    fresh
    RUNTIME=$T/run/wp6
    mkdir -p "$RUNTIME"
    mksock "$RUNTIME/lerp-mpv-A.sock"
    : >"$RUNTIME/lerp-mpv-Z.sock"
    printf 'lerp-mpv-A.sock\n' >"$T/state/nc-fail"
    run "$PAUSE" all pause
    st "wallpause skip masks earlier failure" 0

    fresh
    RUNTIME=$T/run/wp6b
    mkdir -p "$RUNTIME"
    mksock "$RUNTIME/lerp-mpv-DP-1.sock"
    : >"$RUNTIME/lerp-mpv-Z.sock"
    printf 'lerp-mpv-DP-1.sock\n' >"$T/state/nc-fail"
    run "$PAUSE" DP-1 pause
    st "wallpause specific failure masked by later non-socket" 0
    if [ "$(lines "$T/rec/nc.log")" -eq 1 ]; then ok "wallpause specific failure sends once"; else no "wallpause specific failure sends once ($(lines "$T/rec/nc.log"))"; fi

    fresh
    RUNTIME=$T/run/wp6c
    mkdir -p "$RUNTIME"
    mksock "$RUNTIME/lerp-mpv-DP-1.sock"
    mksock "$RUNTIME/lerp-mpv-Z.sock"
    printf 'lerp-mpv-DP-1.sock\n' >"$T/state/nc-fail"
    run "$PAUSE" DP-1 pause
    st "wallpause specific failure masked by non-matching socket" 0
    hasnt "wallpause specific non-matching socket not sent" 'lerp-mpv-Z.sock' "$T/rec/nc.log"

    fresh
    RUNTIME=$T/run/wp6d
    mkdir -p "$RUNTIME"
    mksock "$RUNTIME/lerp-mpv-DP-1.sock"
    printf 'lerp-mpv-DP-1.sock\n' >"$T/state/nc-fail"
    run "$PAUSE" DP-1 pause
    st "wallpause specific last failing send status" 3

    fresh
    RUNTIME=$T/run/wp7
    mkdir -p "$RUNTIME"
    mksock "$RUNTIME/lerp-mpv-DP-1.sock"
    mksock "$RUNTIME/lerp-mpv-DP-2.sock"
    : >"$T/state/nc-hang-lerp-mpv-DP-1.sock"
    run "$PAUSE" all pause
    st "wallpause hung send masked by later success" 0
    if [ "$(lines "$T/rec/nc.log")" -eq 2 ]; then ok "wallpause hung send still tries next"; else no "wallpause hung send still tries next"; fi

    fresh
    RUNTIME=$T/run/wp8
    mkdir -p "$RUNTIME"
    mksock "$RUNTIME/lerp-mpv-DP-1.sock"
    run "$PAUSE" DP-1 pause extra args
    st "wallpause extra args exit 0" 0
    if jq -e '.command == ["set_property","pause",true]' "$T/rec/payload-lerp-mpv-DP-1.sock" >/dev/null 2>&1; then
        ok "wallpause payload decodes as mpv command"
    else
        no "wallpause payload decodes as mpv command"
    fi
    has "wallpause uses XDG_RUNTIME_DIR" "$RUNTIME/lerp-mpv-DP-1.sock" "$T/rec/nc.log"
else
    printf 'skip - wallpause socket cases (python3 unavailable)\n'
fi

# ── lerp-make-sounds (spec 6.6) ────────────────────────────────────────────

fresh
LERP_DEV=$T/dev/ok
run "$SOUNDS" --out "$T/a b" --help
st "make-sounds LERP_DEV exit 0" 0
printf '%s\n' sounds --out "$T/a b" --help >"$T/exp"
eq "make-sounds LERP_DEV exact args" "$T/exp" "$T/rec/dev-ok.log"
has "make-sounds inherits stdout" 'dev-ok stdout' "$T/out"
has "make-sounds inherits stderr" 'dev-ok stderr' "$T/err"

fresh
LERP_DEV=$T/dev/42
run "$SOUNDS" --out "$T/sounds"
st "make-sounds LERP_DEV status 42" 42

fresh
LERP_DEV=
run "$SOUNDS" --out "$T/sounds"
st "make-sounds PATH exit 0" 0
printf '%s\n' sounds --out "$T/sounds" >"$T/exp"
eq "make-sounds PATH invokes lerp-dev" "$T/exp" "$T/rec/lerp-dev.log"

fresh
RUNTIME=$T/run
mkdir -p "$T/nofallback/scripts"
cp "$SOUNDS" "$T/nofallback/scripts/lerp-make-sounds"
chmod 0755 "$T/nofallback/scripts/lerp-make-sounds"
LERP_DEV=
RPATH=$T/bin-nolerp:$T/sys
run "$T/nofallback/scripts/lerp-make-sounds"
st "make-sounds not found exit 1" 1
empty "make-sounds not found stdout" "$T/out"
printf '%s\n' 'lerp-make-sounds: lerp-dev not found (run tools/build-dev.sh or install.sh)' >"$T/exp"
eq "make-sounds not found exact stderr" "$T/exp" "$T/err"

fresh
LERP_DEV=$T/dev/missing
run "$SOUNDS"
st "make-sounds missing LERP_DEV exit 1" 1
eq "make-sounds missing LERP_DEV exact stderr" "$T/exp" "$T/err"
if [ ! -e "$T/rec/lerp-dev.log" ]; then ok "make-sounds missing LERP_DEV no fallback"; else no "make-sounds missing LERP_DEV no fallback"; fi

fresh
LERP_DEV=$T/dev/noexec
run "$SOUNDS"
st "make-sounds non-executable LERP_DEV exit 1" 1
eq "make-sounds non-executable LERP_DEV exact stderr" "$T/exp" "$T/err"

fresh
mkdir -p "$T/repo/config/hypr-lerp/scripts" "$T/repo/build/tools"
cp "$SOUNDS" "$T/repo/config/hypr-lerp/scripts/lerp-make-sounds"
chmod 0755 "$T/repo/config/hypr-lerp/scripts/lerp-make-sounds"
put "$T/repo/build/tools/lerp-dev" <<'EOF'
#!/bin/sh
T=@T@
printf '%s\n' "$@" >> "$T/rec/fallback.log"
exit 0
EOF
LERP_DEV=
RPATH=$T/bin-nolerp:$T/sys
run "$T/repo/config/hypr-lerp/scripts/lerp-make-sounds" --out "$T/tree sounds"
st "make-sounds tree fallback exit 0" 0
printf '%s\n' sounds --out "$T/tree sounds" >"$T/exp"
eq "make-sounds tree fallback args" "$T/exp" "$T/rec/fallback.log"

fresh
mkdir -p "$T/repo/config/hypr-lerp/scripts" "$T/repo/build/tools"
cp "$SOUNDS" "$T/repo/config/hypr-lerp/scripts/lerp-make-sounds"
chmod 0755 "$T/repo/config/hypr-lerp/scripts/lerp-make-sounds"
put "$T/repo/build/tools/lerp-dev" <<'EOF'
#!/bin/sh
T=@T@
printf '%s\n' "$@" >> "$T/rec/fallback.log"
exit 0
EOF
LERP_DEV=
RPATH=$T/bin:$T/sys
run "$SOUNDS" pass
st "make-sounds PATH precedence exit 0" 0
if [ -e "$T/rec/lerp-dev.log" ] && [ ! -e "$T/rec/fallback.log" ]; then ok "make-sounds PATH beats tree fallback"; else no "make-sounds PATH beats tree fallback"; fi

REAL_DEV=$ROOT/build/tools/lerp-dev
if [ -x "$REAL_DEV" ]; then
    rm -rf "$T/sounds1" "$T/sounds2"
    env -i HOME="$T/home" XDG_DATA_HOME="$T/data" TZ=UTC LC_ALL=C \
        "$REAL_DEV" sounds --out "$T/sounds1" >"$T/sounds1.out" 2>"$T/sounds1.err"
    S=$?
    st "make-sounds real generator exit 0" 0
    missing=
    for n in pop tink glass lock unlock shutter charge trash alarm timer; do
        [ -s "$T/sounds1/$n.wav" ] || missing="$missing $n"
    done
    if [ -z "$missing" ]; then ok "make-sounds real generator ten wavs"; else no "make-sounds real generator ten wavs (missing:$missing)"; fi
    if [ -f "$T/sounds1/pop.wav" ]; then
        riff=$(od -An -N4 -c "$T/sounds1/pop.wav" | tr -d ' \n')
        wave=$(od -An -j8 -N4 -c "$T/sounds1/pop.wav" | tr -d ' \n')
        ch=$(od -An -j22 -N2 -tu2 "$T/sounds1/pop.wav" | tr -d ' \n')
        rate=$(od -An -j24 -N4 -tu4 "$T/sounds1/pop.wav" | tr -d ' \n')
        bits=$(od -An -j34 -N2 -tu2 "$T/sounds1/pop.wav" | tr -d ' \n')
        if [ "$riff" = RIFF ] && [ "$wave" = WAVE ] && [ "$ch" = 1 ] && [ "$rate" = 48000 ] && [ "$bits" = 16 ]; then
            ok "make-sounds wav header 48k mono 16-bit"
        else
            no "make-sounds wav header 48k mono 16-bit (riff=$riff wave=$wave ch=$ch rate=$rate bits=$bits)"
        fi
    fi
    hasre "make-sounds wrote line" '^wrote .* to .*sounds1$' "$T/sounds1.out"
    env -i HOME="$T/home" XDG_DATA_HOME="$T/data" TZ=UTC LC_ALL=C \
        "$REAL_DEV" sounds --out "$T/sounds2" >"$T/sounds2.out" 2>"$T/sounds2.err"
    same=1
    for n in pop tink glass lock unlock shutter charge trash alarm timer; do
        cmp -s "$T/sounds1/$n.wav" "$T/sounds2/$n.wav" || same=0
    done
    if [ "$same" = 1 ]; then ok "make-sounds deterministic output"; else no "make-sounds deterministic output"; fi
else
    printf 'skip - real lerp-dev sounds integration (build/tools/lerp-dev absent)\n'
fi

if [ "$F" -ne 0 ]; then
    printf 'hypr-lerp-scripts: %d failed, %d passed\n' "$F" "$P" >&2
    exit 1
fi
printf 'hypr-lerp-scripts: ok\n'
exit 0
