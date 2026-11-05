#!/bin/sh
# Build tools/lerp-dev into build/tools/lerp-dev.
#
#   tools/build-dev.sh             # build
#   tools/build-dev.sh --clean     # remove build/tools first
#
# install.sh, the test suites and CI use the binary through $LERP_DEV.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
build="$root/build/tools"

clean=0
[ "${1:-}" = "--clean" ] && clean=1
if [ "$clean" = 1 ]; then
    rm -rf "$build"
fi

command -v cmake >/dev/null 2>&1 || { echo "build-dev.sh: cmake not found" >&2; exit 1; }
command -v ninja >/dev/null 2>&1 || { echo "build-dev.sh: ninja not found" >&2; exit 1; }

cmake -S "$root/tools/lerp-dev" -B "$build" -G Ninja \
    -DCMAKE_BUILD_TYPE="${CMAKE_BUILD_TYPE:-RelWithDebInfo}"
cmake --build "$build"
printf '%s\n' "$build/lerp-dev"
