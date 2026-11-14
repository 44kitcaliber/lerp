#!/bin/sh
# Offline test for bin/lerp-config: the CLI must go through the running
# shell's config IPC and must never edit config.json itself.
set -eu
cd "$(dirname "$0")/.."

tmp=$(mktemp -d "${TMPDIR:-/tmp}/lerp-settings-cli.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
mkdir -p "$tmp/bin" "$tmp/config/lerp"

cat >"$tmp/config/lerp/config.json" <<'JSON'
{
  "_version": 4,
  "bar": { "accent": "#0a84ff", "barEnabled": true },
  "dock": { "iconSize": 57 }
}
JSON

defaults_file="${LERP_DEFAULTS:-}"
if [ -z "$defaults_file" ]; then
    for candidate in \
        "${LERP_CORE_DIR:-$PWD/../core}/qml/LerpCore/settings/schema/defaults.json" \
        "${LERP_MAC_DIR:-$PWD/../mac}/config/quickshell/Mac/settings/schema/defaults.json" \
        "${LERP_CORE_DIR:-$PWD/../core}/qml/LerpCore/settings/schema/defaults.json"; do
        if [ -f "$candidate" ]; then
            defaults_file="$candidate"
            break
        fi
    done
    if [ -z "$defaults_file" ]; then
        defaults_file="$tmp/defaults.json"
        cat >"$defaults_file" <<'JSON'
{
  "defaults": {
    "appearance": { "variant": "default" },
    "bar": { "accent": "#0a84ff", "barEnabled": true },
    "dock": { "iconSize": 52 },
    "glass": { "enabled": true },
    "widgets": { "enabled": true },
    "tokens": { "density": "default" },
    "plugins": { "enabled": [] },
    "titlebars": { "enabled": true }
  }
}
JSON
    fi
fi
export LERP_DEFAULTS="$defaults_file"

cat >"$tmp/bin/qs" <<'SH'
#!/bin/sh
[ "${1:-}" = "-c" ] && [ "${2:-}" = "Lerp" ] && shift 2
[ "${1:-}" = "ipc" ] || exit 1
case "${2:-}" in
    show) exit 0 ;;
    call) ;;
    *) exit 1 ;;
esac
target=${3:-}; fn=${4:-}; shift 4
cfg="${XDG_CONFIG_HOME}/lerp/config.json"
defaults=${LERP_DEFAULTS:?LERP_DEFAULTS not set}
case "$target:$fn" in
    config:get)
        jq -r --arg s "$1" --arg k "$2" '
            (.[$s][$k] // "") | if type == "boolean" then tostring else . end' "$cfg"
        ;;
    config:set)
        tmp=$(mktemp "$(dirname "$cfg")/.config.XXXXXX")
        jq --arg s "$1" --arg k "$2" --arg raw "$3" '
            .[$s][$k] = (try ($raw | fromjson) catch $raw)' "$cfg" >"$tmp" \
            && mv "$tmp" "$cfg"
        ;;
    config:reset)
        tmp=$(mktemp "$(dirname "$cfg")/.config.XXXXXX")
        jq --arg s "$1" 'del(.[$s])' "$cfg" >"$tmp" && mv "$tmp" "$cfg"
        ;;
    # Match the sectionRoster order in SettingsIpc.qml.
    config:sections) printf '%s\n' "appearance,bar,dock,glass,widgets,tokens,plugins,titlebars" ;;
    config:list)
        jq -c --arg s "$1" '.defaults[$s] // {}' "$defaults"
        ;;
    config:schema)
        jq -S -c '.defaults | map_values(keys | sort)' "$defaults"
        ;;
    settings:open|settings:pane) printf 'ok\n' ;;
    *) exit 1 ;;
esac
SH
chmod +x "$tmp/bin/qs"

export HOME="$tmp/home"
export XDG_CONFIG_HOME="$tmp/config"
export PATH="$tmp/bin:$PATH"
mkdir -p "$HOME"

cli=./bin/lerp-config

[ "$("$cli" get bar accent)" = "#0a84ff" ] || { echo "get failed" >&2; exit 1; }
[ "$("$cli" get dock iconSize)" = "57" ] || { echo "get did not read the live store" >&2; exit 1; }

"$cli" set bar accent '#ff5500'
jq -e '.bar.accent == "#ff5500"' "$XDG_CONFIG_HOME/lerp/config.json" >/dev/null

"$cli" list dock | grep -q 'iconSize = 52' || {
    echo "list did not print the schema defaults" >&2
    exit 1
}
if "$cli" list dock | grep -q 'iconSize = 57'; then
    echo "list printed live state instead of schema defaults" >&2
    exit 1
fi
expected_sections=$(qs -c Lerp ipc call config sections | tr ',' '\n')
all_defaults=$("$cli" list)
listed_sections=$(printf '%s\n' "$all_defaults" | sed -n 's/^\([^[:space:]].*\):$/\1/p')
[ "$listed_sections" = "$expected_sections" ] || {
    echo "list did not print all section headers in IPC order" >&2
    exit 1
}

"$cli" reset dock
jq -e 'has("dock") | not' "$XDG_CONFIG_HOME/lerp/config.json" >/dev/null

schema=$("$cli" schema)
printf '%s\n' "$schema" | grep -q '"appearance"' || { echo "schema missing appearance section" >&2; exit 1; }
printf '%s\n' "$schema" | grep -q '"variant"' || { echo "schema missing appearance.variant key" >&2; exit 1; }
if printf '%s\n' "$schema" | grep -q '"classic"'; then
    echo "schema printed values instead of a key roster" >&2
    exit 1
fi
"$cli" open wifi >/dev/null || { echo "open failed" >&2; exit 1; }

mv "$tmp/bin/qs" "$tmp/bin/qs.off"
if "$cli" set bar accent '#000000' >"$tmp/off.out" 2>&1; then
    echo "set succeeded without a running shell" >&2
    exit 1
fi
grep -q 'Lerp is not running' "$tmp/off.out" || {
    echo "missing-shell error was not actionable:" >&2
    cat "$tmp/off.out" >&2
    exit 1
}

echo "settings-cli: ok"
