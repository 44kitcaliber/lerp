#!/bin/sh
# bin/dock-app-click: native minimize on hyprlerp, special:minimized on stock.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Fake hyprctl: answers from $tmp/clients.json and $tmp/active, logs dispatches.
cat > "$tmp/hyprctl" <<'EOF'
#!/bin/sh
case "$1" in
    clients) cat "$FAKE/clients.json" ;;
    activewindow) printf '{"address":"%s"}\n' "$(cat "$FAKE/active")" ;;
    activeworkspace) printf '{"id":3}\n' ;;
    dispatch) printf '%s\n' "$2" >> "$FAKE/log" ;;
esac
EOF
chmod +x "$tmp/hyprctl"
export FAKE="$tmp" PATH="$tmp:$PATH"

fail=0
check() { # name, clients json, active address, expected dispatch substring
    printf '%s' "$2" > "$tmp/clients.json"
    printf '%s' "$3" > "$tmp/active"
    : > "$tmp/log"
    sh "$root/bin/dock-app-click" 0xABC
    if grep -qF "$4" "$tmp/log"; then echo "ok: $1"; else echo "FAIL: $1: got '$(cat "$tmp/log")'"; fail=1; fi
}

check "lerp: active window minimizes natively" \
    '[{"address":"0xabc","workspace":{"name":"1","id":1},"minimized":false}]' 0xabc \
    'hl.dsp.window.minimize({ action = "set", window = "address:0xabc" })'
check "lerp: minimized window is restored by focus" \
    '[{"address":"0xabc","workspace":{"name":"1","id":1},"minimized":true}]' 0xdef \
    'hl.dsp.focus({ window = "address:0xabc" })'
check "lerp: inactive window is focused" \
    '[{"address":"0xabc","workspace":{"name":"1","id":1},"minimized":false}]' 0xdef \
    'hl.dsp.focus({ window = "address:0xabc" })'
check "stock: active window goes to special:minimized" \
    '[{"address":"0xabc","workspace":{"name":"1","id":1}}]' 0xabc \
    'workspace = "special:minimized"'
check "stock: minimized window comes back to the current workspace" \
    '[{"address":"0xabc","workspace":{"name":"special:minimized","id":-99}}]' 0xdef \
    'hl.dsp.window.move({ workspace = 3, follow = true'

[ "$fail" = 0 ] && echo "dock-app-click: ok"
exit "$fail"
