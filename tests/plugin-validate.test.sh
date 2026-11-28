#!/bin/sh
# Offline validation tests for lerp-dev plugin kinds:
# control-tile, search-provider, and enhanced desktopWidget metadata.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
DEV="${LERP_DEV:-$ROOT/build/tools/lerp-dev}"
if [ ! -x "$DEV" ]; then
    "$ROOT/tools/build-dev.sh" >/dev/null || { echo "plugin-validate: build failed" >&2; exit 1; }
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-plugin-val.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

export HOME="$TMP/home"
export XDG_CONFIG_HOME="$TMP/config"
export XDG_DATA_HOME="$TMP/data"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME"

fail() { printf 'plugin-validate: %s\n' "$1" >&2; exit 1; }

expect_ok() {
    dir=$1
    label=$2
    if ! out=$("$DEV" plugin validate "$dir" 2>&1); then
        fail "$label: expected ok, got: $out"
    fi
    printf '%s\n' "$out" | grep -q '^ok:' || fail "$label: missing ok prefix: $out"
}

expect_err() {
    dir=$1
    pattern=$2
    label=$3
    if out=$("$DEV" plugin validate "$dir" 2>&1); then
        fail "$label: expected failure matching '$pattern', got ok: $out"
    fi
    printf '%s\n' "$out" | grep -q "$pattern" || fail "$label: error '$pattern' not found in: $out"
}

# 1. Valid control-tile plugin.
p="$TMP/ct-ok"
mkdir -p "$p"
printf 'import QtQuick\nItem {}\n' >"$p/Tile.qml"
cat >"$p/manifest.json" <<'JSON'
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "org.example.tile",
  "name": "Quick Tile",
  "version": "1.0.0",
  "kinds": ["control-tile"],
  "entryPoints": { "controlTile": "Tile.qml" },
  "controlTile": {
    "title": "Caffeine",
    "category": "power",
    "size": "2x1",
    "defaultVisible": true
  }
}
JSON
expect_ok "$p" 'valid control-tile'

# 2. Invalid control-tile: missing entry point & bad metadata fields.
p="$TMP/ct-bad"
mkdir -p "$p"
cat >"$p/manifest.json" <<'JSON'
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "org.example.tile-bad",
  "name": "Bad Tile",
  "version": "1.0.0",
  "kinds": ["control-tile"],
  "entryPoints": {},
  "controlTile": {
    "title": "   ",
    "category": 42,
    "size": "3x3",
    "defaultVisible": "yes"
  }
}
JSON
expect_err "$p" 'missing entryPoints\.controlTile' 'control-tile missing entryPoint'
expect_err "$p" 'controlTile\.title must be a non-empty string' 'control-tile empty title'
expect_err "$p" 'controlTile\.category must be a string' 'control-tile bad category'
expect_err "$p" 'controlTile\.size must be one of 1x1, 2x1, 2x2' 'control-tile bad size'
expect_err "$p" 'controlTile\.defaultVisible must be a boolean' 'control-tile bad defaultVisible'

# 3. Valid search-provider plugin.
p="$TMP/sp-ok"
mkdir -p "$p"
printf 'import QtQuick\nQtObject {}\n' >"$p/Provider.qml"
cat >"$p/manifest.json" <<'JSON'
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "org.example.search",
  "name": "Bookmarks Search",
  "version": "1.0.0",
  "kinds": ["search-provider"],
  "entryPoints": { "searchProvider": "Provider.qml" },
  "searchProvider": {
    "prefix": "b ",
    "minChars": 0,
    "priority": 10.5
  }
}
JSON
expect_ok "$p" 'valid search-provider'

# 4. Invalid search-provider: missing entry point & bad fields.
p="$TMP/sp-bad"
mkdir -p "$p"
cat >"$p/manifest.json" <<'JSON'
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "org.example.search-bad",
  "name": "Bad Search",
  "version": "1.0.0",
  "kinds": ["search-provider"],
  "entryPoints": {},
  "searchProvider": {
    "prefix": 123,
    "minChars": -1,
    "priority": "high"
  }
}
JSON
expect_err "$p" 'missing entryPoints\.searchProvider' 'search-provider missing entryPoint'
expect_err "$p" 'searchProvider\.prefix must be a string' 'search-provider bad prefix'
expect_err "$p" 'searchProvider\.minChars must be a non-negative integer' 'search-provider negative minChars'
expect_err "$p" 'searchProvider\.priority must be a number' 'search-provider bad priority'

# Fractional minChars is also rejected.
cat >"$p/manifest.json" <<'JSON'
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "org.example.search-frac",
  "name": "Frac Search",
  "version": "1.0.0",
  "kinds": ["search-provider"],
  "entryPoints": { "searchProvider": "Provider.qml" },
  "searchProvider": { "minChars": 1.5 }
}
JSON
printf 'import QtQuick\nQtObject {}\n' >"$p/Provider.qml"
expect_err "$p" 'searchProvider\.minChars must be a non-negative integer' 'search-provider fractional minChars'

# 5. Valid enhanced desktop-widget plugin.
p="$TMP/dw-ok"
mkdir -p "$p"
printf 'import QtQuick\nItem {}\n' >"$p/Widget.qml"
cat >"$p/manifest.json" <<'JSON'
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "org.example.widget",
  "name": "Desktop Clock",
  "version": "1.0.0",
  "kinds": ["desktop-widget"],
  "entryPoints": { "desktopWidget": "Widget.qml" },
  "desktopWidget": {
    "x": 40,
    "y": 60,
    "width": 240,
    "height": 140,
    "minWidth": 160,
    "minHeight": 100,
    "resizable": true,
    "draggable": false,
    "sizes": ["1x1", "2x1", "2x2"]
  }
}
JSON
expect_ok "$p" 'valid enhanced desktop-widget'

# 6. Invalid enhanced desktop-widget fields.
p="$TMP/dw-bad"
mkdir -p "$p"
printf 'import QtQuick\nItem {}\n' >"$p/Widget.qml"
cat >"$p/manifest.json" <<'JSON'
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "org.example.widget-bad",
  "name": "Bad Widget",
  "version": "1.0.0",
  "kinds": ["desktop-widget"],
  "entryPoints": { "desktopWidget": "Widget.qml" },
  "desktopWidget": {
    "minWidth": 0,
    "minHeight": -10,
    "resizable": "true",
    "draggable": 1,
    "sizes": ["1x1", "4x4"]
  }
}
JSON
expect_err "$p" 'desktopWidget\.minWidth must be greater than 0' 'desktopWidget minWidth <= 0'
expect_err "$p" 'desktopWidget\.minHeight must be greater than 0' 'desktopWidget minHeight <= 0'
expect_err "$p" 'desktopWidget\.resizable must be a boolean' 'desktopWidget bad resizable'
expect_err "$p" 'desktopWidget\.draggable must be a boolean' 'desktopWidget bad draggable'
expect_err "$p" 'desktopWidget\.sizes entries must be one of 1x1, 2x1, 2x2' 'desktopWidget bad sizes entry'

echo "plugin-validate: ok"
