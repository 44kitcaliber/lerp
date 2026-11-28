#!/bin/sh
# Guard against known-false claims in root-facing docs. The list is deliberately
# narrow: add a phrase only after the code proves it false and the docs are fixed.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

files="README.md CONTRIBUTING.md SECURITY.md THIRD_PARTY_NOTICES.md"
files="$files $(find docs -type f -name '*.md' | sort)"

failed=0
check() {
    phrase=$1
    # shellcheck disable=SC2086  # paths are repository names without spaces
    if grep -RFn -- "$phrase" $files; then
        echo "docs-claims: forbidden phrase: $phrase" >&2
        failed=1
    fi
}

# Plugin counts and removed plugin assets.
check '22 built-ins'
check '22 built-in plugins'
check 'plugin-owned `ipcdemo`'

# Deleted Settings panes and adapter.
check '24 unreachable'
check '26 pane files'
check '26 pane QML files'
check 'unreachable dead code kept for cleanup'
check 'the remaining legacy pane files are unreachable'
check 'LegacyPage.qml is not reached'
check '`settings/SettingsWindow.qml` is **migrated**'
check 'trash, the Settings window.'

# Stale test and file counts.
check '24 Node source tests'
check '24 Node tests'
check '6 shell tests'
check '304 shell files'

if [ "$failed" -ne 0 ]; then
    echo "docs-claims: FAILED" >&2
    exit 1
fi
echo "docs-claims: ok"
