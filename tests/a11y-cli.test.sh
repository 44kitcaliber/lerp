#!/bin/sh
# A rejected accessibility write must not look like success. The shell's
# config.set IPC exits 0 and prints false for an invalid/refused value.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-a11y-cli.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
cat > "$tmp/qs" <<'EOF'
#!/bin/sh
case "$# $*" in
    '8 -c test-lerp ipc call config get bar highContrast') printf '%s\n' false ;;
    '9 -c test-lerp ipc call config set bar highContrast true') printf '%s\n' "$SET_RESULT" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$tmp/qs"
PATH="$tmp:$PATH"; export PATH
export LERP_NAME=test-lerp

export SET_RESULT=false
if ./bin/lerp-a11y high-contrast on >"$tmp/out" 2>&1; then
    echo "a11y CLI accepted a rejected write" >&2; exit 1
fi
grep -q 'rejected' "$tmp/out" || { echo "a11y CLI did not explain the rejection" >&2; exit 1; }

export SET_RESULT=true
./bin/lerp-a11y high-contrast on >"$tmp/out" 2>&1
grep -q 'high-contrast: on' "$tmp/out"
echo "a11y-cli: ok"
