#!/bin/sh
# Run hyprlerp's headless test suite (hyprtester). Never touches the live
# session: hyprtester starts its own headless Hyprland.
#
#   compositor/test.sh NAME...       build the test build, run the named tests
#   compositor/test.sh --regress     run test/regress.txt in batches
#   compositor/test.sh --list        print the regression list
#
# test/regress.txt = every upstream test that passes on stock v0.57.2, plus every
# Lerp test. Known exceptions (fail on stock too, not run): surfaceScaleTransform
# (monitor-rule race when run alone). Batches of 20 because the long suite has
# timing flakes; rerun a failing name alone before calling it a regression.
#
# Prints one line per test and a summary; exits 1 if any test failed.
# HYPRLERP_DIR  fork checkout (default: ../hyprlerp, fallback ~/git/lerp/hyprlerp)
set -eu

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/lerp-common.sh
. "$here/../lib/lerp-common.sh"
src=$(lerp_find_hyprlerp "$here")
list="$here/test/regress.txt"

if [ "${1:-}" = "--list" ]; then
    cat "$list"
    exit 0
fi
[ $# -gt 0 ] || { echo "usage: $0 NAME... | --regress | --list" >&2; exit 2; }

if pgrep -f 'hyprtester/hyprtester' >/dev/null 2>&1; then
    echo "another hyprtester is running; run one at a time" >&2
    exit 2
fi

"$here/build.sh" --test >/dev/null
# hyprtester's plugin is rebuilt only when hyprtester relinks.
touch "$src/hyprtester/src/main.cpp"
# Only the hyprtester target: a full build runs the always-dirty Lua-stub generator, which crashes ninja 1.13.2 (dyndep assertion) when nothing else is stale.
cmake --build "$src/build-lerp-test" --target hyprtester -j"$(nproc)" >/dev/null 2>&1

run() {
    (cd "$src/hyprtester" && timeout 900 ../build-lerp-test/hyprtester/hyprtester \
        -b ../build-lerp-test/Hyprland -p ./plugin/hyprtestplugin.so "$@" 2>&1) |
        sed 's/\x1b\[[0-9;]*m//g' | grep -oE 'Test (passed|failed!?): [A-Za-z0-9_]+' || true
}

out=$(mktemp)
trap 'rm -f "$out"' EXIT
if [ "$1" = "--regress" ]; then
    # shellcheck disable=SC2046  # names are identifiers
    split -l 20 "$list" "$out.batch."
    for batch in "$out".batch.*; do
        run $(cat "$batch") >> "$out"
        rm -f "$batch"
    done
else
    run "$@" > "$out"
fi

cat "$out"
passed=$(grep -c 'passed' "$out" || true)
failed=$(grep -c 'failed' "$out" || true)
echo "summary: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
