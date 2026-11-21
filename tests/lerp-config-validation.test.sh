#!/bin/sh
# The CLI must report a rejected or incomplete reset, even when IPC itself
# completed successfully.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-settings-cli.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
cat > "$tmp/qs" <<'EOF'
#!/bin/sh
case "$# $*" in
    '4 -c Lerp ipc show') exit 0 ;;
    '7 -c Lerp ipc call config reset dock') printf '%s\n' "$RESET_RESULT" ;;
    '9 -c Lerp ipc call config set dock iconSize 999'|'9 -c Lerp ipc call config set dock iconSize 52')
        printf '%s\n' "$SET_RESULT" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$tmp/qs"
PATH="$tmp:$PATH"; export PATH
export RESET_RESULT=false
if ./bin/lerp-config reset dock >"$tmp/out" 2>&1; then
    echo "settings CLI accepted an incomplete reset" >&2; exit 1
fi
grep -q 'failed or was incomplete' "$tmp/out"
RESET_RESULT=true
export RESET_RESULT
./bin/lerp-config reset dock >"$tmp/out" 2>&1

# A rejected write must not look like success.
export SET_RESULT=false
if ./bin/lerp-config set dock iconSize 999 >"$tmp/out" 2>&1; then
    echo "settings CLI accepted a rejected write" >&2; exit 1
fi
grep -q 'was rejected' "$tmp/out"
SET_RESULT=true
export SET_RESULT
./bin/lerp-config set dock iconSize 52 >"$tmp/out" 2>&1
echo "settings-cli: ok"
