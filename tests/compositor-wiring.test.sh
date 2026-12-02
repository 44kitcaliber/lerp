#!/bin/sh
# Offline checks for compositor/ wiring: lockfile pin, shell script syntax,
# hyprlerp-session environment/exec contract, and regression test list integrity.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-compositor-wiring.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM

fail() {
    printf 'compositor-wiring: %s\n' "$1" >&2
    exit 1
}

# 1. Lockfile sources cleanly and pins the expected hyprlerp commit.
lock="$root/compositor/hyprlerp.lock"
[ -f "$lock" ] || fail "missing $lock"
(
    upstream_tag=''
    upstream_commit=''
    fork_branch=''
    fork_commit=''
    # shellcheck disable=SC1090
    . "$lock"
    [ "$upstream_tag" = "v0.57.2" ] || fail "unexpected upstream_tag: $upstream_tag"
    [ "$upstream_commit" = "11cbc6c577b84ffb1edf4df3fc5b6128c3ae6947" ] || fail "unexpected upstream_commit: $upstream_commit"
    [ "$fork_branch" = "hyprlerp" ] || fail "unexpected fork_branch: $fork_branch"
    [ "$fork_commit" = "63fd1674c65bef06266d3e61a028990ce1cf22fa" ] || fail "unexpected fork_commit: $fork_commit"
)

# 2. Syntax check all compositor shell scripts.
for script in \
    "$root/compositor/build.sh" \
    "$root/compositor/hyprlerp-session" \
    "$root/compositor/install-session.sh" \
    "$root/compositor/run-nested.sh" \
    "$root/compositor/test.sh"; do
    [ -f "$script" ] || fail "missing script: $script"
    sh -n "$script" || fail "syntax check failed: $script"
done

# 3. hyprlerp-session sets LERP_COMPOSITOR, PATH, PKG_CONFIG_PATH and execs
#    start-hyprland with --path <prefix>/bin/Hyprland.
prefix="$tmp/prefix"
mkdir -p "$prefix/bin" "$prefix/share/pkgconfig"
printf '#!/bin/sh\nexit 0\n' > "$prefix/bin/Hyprland"
cat > "$prefix/bin/start-hyprland" <<'EOF'
#!/bin/sh
printf 'LERP_COMPOSITOR=%s\n' "${LERP_COMPOSITOR:-}"
printf 'PATH=%s\n' "${PATH:-}"
printf 'PKG_CONFIG_PATH=%s\n' "${PKG_CONFIG_PATH:-}"
printf 'ARGS=%s\n' "$*"
EOF
chmod +x "$prefix/bin/Hyprland" "$prefix/bin/start-hyprland"

out="$tmp/session.out"
XDG_DATA_HOME="$tmp/data" HYPRLERP_PREFIX="$prefix" PKG_CONFIG_PATH="/existing/pc" \
    "$root/compositor/hyprlerp-session" --extra-arg > "$out"

grep -qx 'LERP_COMPOSITOR=hyprlerp' "$out" || fail "LERP_COMPOSITOR not exported as hyprlerp"
grep -q "^PATH=$prefix/bin:" "$out" || fail "PATH does not start with $prefix/bin:"
grep -qx "PKG_CONFIG_PATH=$prefix/share/pkgconfig:/existing/pc" "$out" || fail "PKG_CONFIG_PATH not prefixed properly"
grep -qx "ARGS=--no-nixgl --path $prefix/bin/Hyprland --extra-arg" "$out" || fail "start-hyprland args mismatch"

# 4. Regression list covers global-shortcut and Liquid layer tests and has no duplicates.
regress="$root/compositor/test/regress.txt"
[ -f "$regress" ] || fail "missing $regress"
for name in \
    globalShortcutDestroyRemovesState \
    globalShortcutHyprctlOutput \
    globalShortcutPressReleaseDispatch \
    liquidLayerRuleAndMaskCache; do
    grep -qx "$name" "$regress" || fail "regress.txt missing $name"
done

dups=$(sort "$regress" | uniq -d)
[ -z "$dups" ] || fail "regress.txt has duplicate entries: $dups"

echo "compositor-wiring: ok"
