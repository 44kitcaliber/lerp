#!/bin/sh
# Build hyprlerp at the commit pinned in hyprlerp.lock, into a private
# prefix. Never touches the system Hyprland package.
#
#   compositor/build.sh            build and install into the prefix
#   compositor/build.sh --test     also build and run hyprtester (headless)
#
# HYPRLERP_DIR    fork checkout (default: ../hyprlerp, fallback ~/git/lerp/hyprlerp)
# HYPRLERP_PREFIX install prefix (default: $XDG_DATA_HOME/lerp/hyprlerp)
set -eu

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../lib/lerp-common.sh
. "$here/../lib/lerp-common.sh"
. "$here/hyprlerp.lock"

src=$(lerp_find_hyprlerp "$here")
prefix=${HYPRLERP_PREFIX:-${XDG_DATA_HOME:-$HOME/.local/share}/lerp/hyprlerp}
build=$src/build-lerp
test=0
[ "${1:-}" = "--test" ] && test=1

git -C "$src" rev-parse --is-inside-work-tree >/dev/null 2>&1 || {
    echo "no fork checkout at $src (set HYPRLERP_DIR)" >&2
    exit 1
}
head=$(git -C "$src" rev-parse HEAD)
if [ "$head" != "$fork_commit" ]; then
    echo "warning: $src is at $head, lock pins $fork_commit (building the checkout as is)" >&2
fi

cpus=$(nproc)
jobs=${LERP_BUILD_JOBS:-$(( cpus > 4 ? cpus / 2 : 2 ))}
nice_cmd=""
command -v nice >/dev/null 2>&1 && nice_cmd="nice -n 19"
command -v ionice >/dev/null 2>&1 && nice_cmd="$nice_cmd ionice -c 3"

extra_cmake=""
if command -v ccache >/dev/null 2>&1; then
    extra_cmake="$extra_cmake -DCMAKE_C_COMPILER_LAUNCHER=ccache -DCMAKE_CXX_COMPILER_LAUNCHER=ccache"
fi
if command -v mold >/dev/null 2>&1; then
    extra_cmake="$extra_cmake -DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=mold -DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=mold"
fi

if [ "$test" = 1 ]; then
    # Debug turns on BUILD_TESTING upstream: hyprtester, gtests, coverage.
    # Its own build directory, never installed.
    # shellcheck disable=SC2086
    cmake -S "$src" -B "$src/build-lerp-test" -G Ninja -DCMAKE_BUILD_TYPE=Debug -DNO_HYPRPM=ON -DNO_UWSM=ON $extra_cmake
    # shellcheck disable=SC2086
    $nice_cmd ninja -C "$src/build-lerp-test" -j"$jobs" -l"${jobs}.0"
    echo "test build ready in $src/build-lerp-test"
    exit 0
fi

cxx_flags=${HYPRLERP_CXX_FLAGS:--march=native}
if [ ! -f "$build/CMakeCache.txt" ] || [ "${HYPRLERP_RECONFIGURE:-0}" = 1 ]; then
    # shellcheck disable=SC2086
    cmake -S "$src" -B "$build" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_CXX_FLAGS="$cxx_flags" \
        -DCMAKE_INSTALL_PREFIX="$prefix" \
        -DNO_HYPRPM=ON \
        -DNO_UWSM=ON \
        $extra_cmake
fi
# shellcheck disable=SC2086
$nice_cmd ninja -C "$build" -j"$jobs" -l"${jobs}.0"

# The running session executes from $prefix, so never write into it: install
# into a fresh directory and swap it in by rename. The running compositor keeps
# its already-open files; the next login starts the new build.
stage="$prefix.new"
rm -rf -- "$stage"
cmake --install "$build" --prefix "$stage" >/dev/null
# Drop upstream anime fallback wallpapers (~47 MB); keep lockdead*.png security fallbacks.
rm -f -- "$stage/share/hypr"/wall*.png
# Paths baked into installed files (pkg-config) must name the real prefix.
find "$stage" -name '*.pc' -exec sed -i "s#$stage#$prefix#g" {} +
if [ -d "$prefix" ]; then
    rm -rf -- "$prefix.old"
    mv -- "$prefix" "$prefix.old"
fi
mv -- "$stage" "$prefix"
rm -rf -- "$prefix.old"
echo "installed hyprlerp $(git -C "$src" describe --tags --always) -> $prefix"
