# lerp — common tasks.
# `just` is optional; every recipe is a plain shell command.

default:
    @just --list

test:
    sh tests/run.sh

docs-check:
    sh tests/docs-claims.test.sh

dev-tool:
    sh tools/build-dev.sh

dev-test: dev-tool
    ctest --test-dir build/tools --output-on-failure

license-check: dev-tool
    build/tools/lerp-dev license-check

naming-check: dev-tool
    build/tools/lerp-dev naming-check

timer-check: dev-tool
    build/tools/lerp-dev timer-check

motion-check: dev-tool
    build/tools/lerp-dev motion-literal-check

lua-check: dev-tool
    sh tests/lua-check.test.sh
    build/tools/lerp-dev lua-check

manifest: dev-tool
    build/tools/lerp-dev manifest list

manifest-check: dev-tool
    build/tools/lerp-dev manifest validate

manifest-test: dev-tool
    sh tests/manifest.test.sh

shellcheck:
    #!/usr/bin/env bash
    set -euo pipefail
    command -v shellcheck >/dev/null || { echo "shellcheck not installed" >&2; exit 1; }
    shopt -s nullglob
    bins=()
    for f in bin/*; do
        [ -f "$f" ] && [ -x "$f" ] || continue
        head -n 1 "$f" | grep -Eq '^#!.*\b(sh|bash)\b' && bins+=("$f")
    done
    shellcheck install.sh uninstall.sh scripts/*.sh lib/*.sh compositor/*.sh compositor/hyprlerp-session "${bins[@]}"

check:
    ./scripts/export.sh --check

export-check:
    sh tests/export-scan.test.sh
    sh tests/export-sanitize.test.sh
    ./scripts/export.sh --check

dry-run:
    ./install.sh --dry-run --skip-deps --skip-build --no-start

install:
    ./install.sh

uninstall:
    ./uninstall.sh

doctor:
    ./bin/lerp-rice doctor

status:
    ./bin/lerp-rice status

export:
    ./scripts/export.sh

export-dry:
    ./scripts/export.sh --dry-run

update:
    ./bin/lerp-rice update

fmt:
    #!/usr/bin/env bash
    set -euo pipefail
    if command -v shfmt >/dev/null 2>&1; then
        bins=()
        for f in bin/*; do
            [ -f "$f" ] && [ -x "$f" ] || continue
            head -n 1 "$f" | grep -Eq '^#!.*\b(sh|bash)\b' && bins+=("$f")
        done
        shfmt -w -i 4 -ci install.sh uninstall.sh scripts/*.sh lib/*.sh compositor/*.sh compositor/hyprlerp-session "${bins[@]}"
    else
        echo "shfmt not installed; nothing to do" >&2
    fi
