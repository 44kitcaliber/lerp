#!/bin/sh
# Behavioral checks for lerp-window-doctor.
# Temporary PATH shims only: no live compositor, IPC, qs, or user files.
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
D=$ROOT/bin/lerp-window-doctor
T=$(mktemp -d "${TMPDIR:-/tmp}/lerp-window-doctor.XXXXXX")
trap 'rm -rf "$T"' 0 1 2 15
O=$T/out; E=$T/err; L=$T/hl
P=0; F=0

ok() { P=$((P+1)); printf 'ok %d - %s\n' "$P" "$1"; }
no() { F=$((F+1)); printf 'not ok %d - %s\n' "$((P+F))" "$1"; if [ "$#" -gt 1 ] && [ -f "$2" ]; then sed 's/^/    /' "$2" >&2; fi; }
st() { if [ "$S" -eq "$2" ]; then ok "$1"; else no "$1 (status $S, wanted $2)"; fi; }
eq() { if cmp -s "$2" "$3"; then ok "$1"; else no "$1"; fi; }
has() { if grep -Fq -- "$2" "$3"; then ok "$1"; else no "$1 (missing: $2)" "$3"; fi; }
hasnt() { if grep -Fq -- "$2" "$3"; then no "$1 (found: $2)" "$3"; else ok "$1"; fi; }
empty() { if [ -s "$2" ]; then no "$1 (not empty)" "$2"; else ok "$1"; fi; }
run() { # PATH command args...
    rp=$1; shift
    if env -i PATH="$rp" HOME="$T/home" HL="$L" \
        FIX="$T/x" EA="${EA:-}" "$@" >"$O" 2>"$E"; then S=0; else S=$?; fi
}

mkdir -p "$T/t" "$T/n" "$T/b" "$T/x" "$T/home"
for c in sh bash dirname sed awk grep head cat jq; do
    s=$(command -v "$c"); ln -s "$s" "$T/t/$c"
    if [ "$c" != jq ]; then ln -s "$s" "$T/n/$c"; fi
done
printf '%s\n' '{"address":"0x1","title":"Fake Window","class":"fake","at":[10,20],"size":[800,600],"floating":false,"xwayland":true}' >"$T/x/active.json"
printf '%s\n' '[{"title":"Fake Window","class":"fake","workspace":{"id":3},"at":[10,20],"size":[800,600],"mapped":true,"hidden":false,"floating":true,"pinned":false,"xwayland":false}]' >"$T/x/clients.json"
printf '%s\n' '{"DP-1":{"levels":{"2":[{"namespace":"waybar","x":0,"y":0,"w":1920,"h":30}]}}}' >"$T/x/layers.json"
printf '%s\n' 'Plugin hyprdecor' 'Version 0.1' 'Description window helpers' 'Path /tmp/plugin.so' 'Status loaded' >"$T/x/plugin.txt"
cat >"$T/b/hyprctl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$HL"
case "$1 $2" in
  'activewindow -j') if [ -z "${EA:-}" ]; then cat "$FIX/active.json"; fi ;;
  'clients -j') cat "$FIX/clients.json" ;;
  'layers -j') cat "$FIX/layers.json" ;;
  'getoption misc:focus_on_activate') printf 'int: 1\nraw: ignored\n' ;;
  'getoption input:follow_mouse') printf 'int: 2\nraw: ignored\n' ;;
  'getoption input:focus_on_close') printf 'bool: false\nraw: ignored\n' ;;
  'getoption misc:mouse_move_focuses_monitor') printf 'bool: true\nraw: ignored\n' ;;
  'plugin list') cat "$FIX/plugin.txt" ;;
  *) exit 127 ;;
esac
EOF
chmod +x "$T/b/hyprctl"

# window-doctor: full report from fake payloads; arguments are ignored.
: >"$L"
run "$T/b:$T/t" "$D" --help
st "doctor full report exit 0" 0; empty "doctor full report stderr" "$E"
cat >"$T/exp" <<'EOF'
== active window ==
== clients (the order is what Hyprland reports; mapped/hidden matter) ==
== layer surfaces (top/overlay layers above windows can eat clicks) ==
== focus / input options ==
== plugin ==
EOF
grep '^== ' "$O" >"$T/got"; eq "doctor section headers in order" "$T/exp" "$T/got"
has "doctor active line" '  Fake Window  [fake]  at [10,20] [800,600]  float=false  xwayland=true' "$O"
printf '  %2d %-38s ws%-3s at %-12s %-12s mapped=%-5s hidden=%-5s float=%-5s pin=%-5s x11=%s\n' 0 'Fake Window' 3 '[10,20]' '[800,600]' True False True False false >"$T/exp"
has "doctor client row" "$(cat "$T/exp")" "$O"
has "doctor layer row" 'waybar' "$O"; has "doctor layer geometry" '1920x30' "$O"; hasnt "doctor layer monitor key" 'DP-1' "$O"
for o in '  misc:focus_on_activate' '  input:follow_mouse' '  input:focus_on_close' '  misc:mouse_move_focuses_monitor'; do
    has "doctor option $o" "$o" "$O"
done
has "doctor option value" 'int: 1' "$O"; has "doctor option value" 'bool: false' "$O"
for p in '  Plugin hyprdecor' '  Version 0.1' '  Description window helpers'; do
    has "doctor plugin $p" "$p" "$O"
done
hasnt "doctor plugin non-keyword line" '  Path /tmp/plugin.so' "$O"
S=0
if grep -Eq 'dispatch|keyword|reload|setoption|plugin (load|unload)' "$L"; then no "doctor only read queries"; else ok "doctor only read queries"; fi

# window-doctor: empty active answer, then missing dependencies.
EA=1
run "$T/b:$T/t" "$D"
unset EA
st "doctor empty active exit 0" 0
has "doctor empty active hint" '  (no compositor answer -- is HYPRLAND_INSTANCE_SIGNATURE right?)' "$O"
has "doctor empty active continues" '== plugin ==' "$O"
run "$T/t" "$D"
st "doctor missing hyprctl exit 1" 1; empty "doctor missing hyprctl stdout" "$O"
printf '%s\n' 'hyprctl not found' >"$T/exp"; eq "doctor missing hyprctl stderr" "$T/exp" "$E"
run "$T/b:$T/n" "$D"
st "doctor missing jq exit 1" 1; empty "doctor missing jq stdout" "$O"
printf '%s\n' 'jq not found' >"$T/exp"; eq "doctor missing jq stderr" "$T/exp" "$E"

if [ "$F" -ne 0 ]; then printf '%s\n' "window-doctor: $F failed, $P passed" >&2; exit 1; fi
printf '%s\n' "window-doctor: $P passed"
