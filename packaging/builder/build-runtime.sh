#!/usr/bin/env bash
# Builds all Lerp runtime components inside lerp-builder-deps:ubuntu2404 into /opt/lerp.
# Uses portable -march=x86-64-v2 flags and never mutates /src.
set -euo pipefail

# shellcheck source=common.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"

PREFIX="${PREFIX:-/opt/lerp}"
QT_ROOT="${QT_ROOT:-/opt/qt/6.12.1/gcc_64}"
SRC_ROOT="${SRC_ROOT:-/src}"
WORK="${WORK:-/tmp/lerp-runtime-build}"
JOBS="${JOBS:-$(nproc)}"
ARCH_FLAGS="${LERP_ARCH_FLAGS:--march=x86-64-v2 -mtune=generic}"

export PATH="/opt/cargo/bin:${QT_ROOT}/bin:${QT_ROOT}/libexec:${PREFIX}/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export PKG_CONFIG_PATH="${PREFIX}/lib/pkgconfig:${PREFIX}/share/pkgconfig:${QT_ROOT}/lib/pkgconfig"
export CMAKE_PREFIX_PATH="${PREFIX}:${QT_ROOT}"
export LD_LIBRARY_PATH="${PREFIX}/lib:${QT_ROOT}/lib"
export LDFLAGS="-L${PREFIX}/lib"
export CC=gcc-15
export CXX=g++-15

mkdir -p "$WORK/bin-cache" "$PREFIX"/{bin,lib,libexec,qml,share}

clone_pinned() {
    local url=$1 dest=$2 rev=$3
    if [ ! -d "$dest/.git" ]; then
        rm -rf "$dest"
        git clone "$url" "$dest"
    fi
    git -C "$dest" checkout -f "$rev"
}

cmake_configure_once() {
    local src=$1 build=$2
    shift 2
    if [ ! -f "$build/build.ninja" ]; then
        cmake -S "$src" -B "$build" -G Ninja -DCMAKE_BUILD_TYPE=Release "$@"
    fi
}

# 1. hyprlerp (copied out so shader generation never dirties /src)
if [ "${SKIP_HYPRLERP:-0}" != 1 ]; then
    step "Building hyprlerp"
    mkdir -p "$WORK/hyprlerp-src"
    if [ ! -f "$WORK/hyprlerp-src/CMakeLists.txt" ]; then
        tar -C "$SRC_ROOT/hyprlerp" --exclude=.git --exclude='build*' -cf - . \
            | tar -C "$WORK/hyprlerp-src" -xf -
    fi

    cmake_configure_once "$WORK/hyprlerp-src" "$WORK/hyprlerp-build" \
        -DCMAKE_CXX_FLAGS="$ARCH_FLAGS" \
        -DCMAKE_C_FLAGS="$ARCH_FLAGS" \
        -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DCMAKE_INSTALL_LIBDIR=lib \
        -DNO_HYPRPM=ON \
        -DNO_UWSM=ON
    cmake --build "$WORK/hyprlerp-build" -j"$JOBS"
    cmake --install "$WORK/hyprlerp-build"
    rm -f "$PREFIX/share/hypr"/wall*.png
fi

# 2. hyprdecor.so (built against the just-installed hyprlerp + Lua 5.5)
if [ "${SKIP_HYPRDECOR:-0}" != 1 ]; then
    step "Building hyprdecor.so (LERP_NATIVE)"
    mkdir -p "$PREFIX/lib/hyprdecor"
    if [ -f "$WORK/hyprdecor.so" ] && [ "${FORCE_HYPRDECOR:-0}" != 1 ]; then
        cp -a "$WORK/hyprdecor.so" "$PREFIX/lib/hyprdecor/hyprdecor.so"
        echo "Reused cached $WORK/hyprdecor.so"
    else
        pkg-config --exists hyprland || die "Hyprland pkg-config metadata not found in $PREFIX"
        sources=()
        for f in "$SRC_ROOT/hyprdecor/src"/*.cpp; do
            case "$(basename -- "$f")" in
                Placement.cpp|ResizeSync.cpp|Zoom.cpp|Stacking.cpp|ClientState.cpp) continue ;;
            esac
            sources+=("$f")
        done

        # shellcheck disable=SC2046
        g++-15 -shared -fPIC -O2 $ARCH_FLAGS -std=c++2b --no-gnu-unique -Wall -DLERP_NATIVE \
            $(pkg-config --cflags pixman-1 libdrm hyprland libinput libudev wayland-server xkbcommon lua5.5) \
            "${sources[@]}" \
            -o "$WORK/hyprdecor.so" \
            $(pkg-config --libs lua5.5)
        cp -a "$WORK/hyprdecor.so" "$PREFIX/lib/hyprdecor/hyprdecor.so"
    fi
fi

# 3. Quickshell 0.3.2 against Qt 6.12.1
if [ "${SKIP_QUICKSHELL:-0}" != 1 ]; then
    step "Building quickshell 0.3.2"
    clone_pinned https://git.outfoxxed.me/quickshell/quickshell.git \
        "$WORK/quickshell-src" 9b0f339b19057f4731bf3b48293307d7ef241671
    for p in "$(dirname -- "${BASH_SOURCE[0]}")"/patches/quickshell-*.patch; do
        [ -f "$p" ] || continue
        git -C "$WORK/quickshell-src" apply "$p"
    done

    cmake_configure_once "$WORK/quickshell-src" "$WORK/quickshell-build" \
        -DCMAKE_CXX_FLAGS="$ARCH_FLAGS" \
        -DCMAKE_C_FLAGS="$ARCH_FLAGS" \
        -DCMAKE_EXE_LINKER_FLAGS="-L${PREFIX}/lib" \
        -DCMAKE_SHARED_LINKER_FLAGS="-L${PREFIX}/lib" \
        -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DCMAKE_INSTALL_LIBDIR=lib \
        -DDISTRIBUTOR="Lerp Runtime" \
        -DDISTRIBUTOR_DEBUGINFO_AVAILABLE=NO \
        -DINSTALL_QML_PREFIX=qml \
        -DX11=OFF \
        -DI3=OFF \
        -DCRASH_HANDLER=OFF \
        -DBUILD_TESTING=OFF
    cmake --build "$WORK/quickshell-build" -j"$JOBS"
    cmake --install "$WORK/quickshell-build"
fi

# 4. core/settings-core QML plugins
if [ "${SKIP_SETTINGSCORE:-0}" != 1 ]; then
    step "Building core/settings-core"
    cmake_configure_once "$SRC_ROOT/core/settings-core" "$WORK/settings-core-build" \
        -DCMAKE_CXX_FLAGS="$ARCH_FLAGS" \
        -DSETTINGSCORE_BUILD_TESTS=OFF \
        -DSETTINGSCORE_SCHEMA_DIR="$SRC_ROOT/core/qml/LerpCore/settings/schema"
    cmake --build "$WORK/settings-core-build" -j"$JOBS"
    for mod in SettingsCore LerpFiles LerpPlugins LerpSystem; do
        rm -rf "$PREFIX/qml/$mod"
        cp -a "$WORK/settings-core-build/qml/$mod" "$PREFIX/qml/$mod"
    done
fi

# 5. lerp-dev CLI
if [ "${SKIP_LERPDEV:-0}" != 1 ]; then
    step "Building lerp-dev"
    cmake_configure_once "$SRC_ROOT/lerp/tools/lerp-dev" "$WORK/lerp-dev-build" \
        -DCMAKE_CXX_FLAGS="$ARCH_FLAGS" \
        -DLERPDEV_BUILD_TESTS=OFF
    cmake --build "$WORK/lerp-dev-build" -j"$JOBS"
    install -Dm755 "$WORK/lerp-dev-build/lerp-dev" "$PREFIX/bin/lerp-dev"
fi

# 6. xdg-desktop-portal-hyprland (skip hyprland-share-picker; Lerp uses lerp-share-picker)
if [ "${SKIP_XDPH:-0}" != 1 ]; then
    step "Building xdg-desktop-portal-hyprland"
    clone_pinned https://github.com/hyprwm/xdg-desktop-portal-hyprland.git \
        "$WORK/xdph-src" 85450448ea40a54ec4f10bd607e68019d8f5cc41
    sed -i 's/^add_subdirectory(hyprland-share-picker)/# skipped (Lerp uses lerp-share-picker)/' "$WORK/xdph-src/CMakeLists.txt"
    sed -i 's/libpipewire-0.3>=1.1.82/libpipewire-0.3>=1.0.0/' "$WORK/xdph-src/CMakeLists.txt"

    # PipeWire 1.0.5 uses a C99 designated initializer rejected by C++23; override in a local include overlay.
    mkdir -p "$WORK/spa-override/spa/pod"
    sed 's/\t\tSPA_VERSION_POD_BUILDER_CALLBACKS,/\t\t.version = SPA_VERSION_POD_BUILDER_CALLBACKS,/' \
        /usr/include/spa-0.2/spa/pod/dynamic.h > "$WORK/spa-override/spa/pod/dynamic.h"

    cmake_configure_once "$WORK/xdph-src" "$WORK/xdph-build" \
        -DCMAKE_CXX_FLAGS="${ARCH_FLAGS} -I$WORK/spa-override" \
        -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DCMAKE_INSTALL_LIBDIR=lib \
        -DCMAKE_INSTALL_LIBEXECDIR=libexec
    cmake --build "$WORK/xdph-build" -j"$JOBS"
    cmake --install "$WORK/xdph-build"
fi

# 7. Small modern Wayland tools absent from LTS repos: cliphist + awww
if [ "${SKIP_TOOLS:-0}" != 1 ]; then
    step "Building cliphist v0.7.0 (Go)"
    if [ ! -x "$WORK/bin-cache/cliphist" ]; then
        rm -rf "$WORK/cliphist-src"
        git clone --depth 1 --branch v0.7.0 https://github.com/sentriz/cliphist.git "$WORK/cliphist-src"
        (cd "$WORK/cliphist-src" && CGO_ENABLED=0 go build -ldflags="-s -w" -o "$WORK/bin-cache/cliphist" .)
        rm -rf "$WORK/cliphist-src"
    fi
    install -Dm755 "$WORK/bin-cache/cliphist" "$PREFIX/bin/cliphist"

    step "Building awww v0.12.1 (Rust)"
    if [ ! -x "$WORK/bin-cache/awww" ] || [ ! -x "$WORK/bin-cache/awww-daemon" ]; then
        rm -rf "$WORK/awww-src"
        git clone --depth 1 --branch v0.12.1 https://codeberg.org/LGFae/awww.git "$WORK/awww-src"
        (cd "$WORK/awww-src" && RUSTFLAGS="-C target-cpu=x86-64-v2" cargo build --release --locked)
        install -Dm755 "$WORK/awww-src/target/release/awww" "$WORK/bin-cache/awww"
        install -Dm755 "$WORK/awww-src/target/release/awww-daemon" "$WORK/bin-cache/awww-daemon"
        rm -rf "$WORK/awww-src"
    fi
    install -Dm755 "$WORK/bin-cache/awww" "$PREFIX/bin/awww"
    install -Dm755 "$WORK/bin-cache/awww-daemon" "$PREFIX/bin/awww-daemon"
fi

step "All runtime components built into $PREFIX"
ls -la "$PREFIX/bin" "$PREFIX/libexec" "$PREFIX/lib/hyprdecor" "$PREFIX/qml"
