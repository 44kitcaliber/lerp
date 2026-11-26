#!/bin/sh
# Manifest parsing and validation through tools/lerp-dev. Every fixture is a
# throwaway manifest in a temporary root; the repository manifest is not edited.
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
DEV="${LERP_DEV:-$ROOT/build/tools/lerp-dev}"
if [ ! -x "$DEV" ]; then
    "$ROOT/tools/build-dev.sh" >/dev/null || { echo "manifest-test: lerp-dev build failed" >&2; exit 1; }
fi
TMP=$(mktemp -d "${TMPDIR:-/tmp}/lerp-manifest.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
fail() { printf 'manifest-test: %s\n' "$1" >&2; exit 1; }

manifest() { LERP_ROOT="$TMP" LERP_MANIFEST="$TMP/manifest.toml" "$DEV" manifest "$@"; }

base() {
    cat >"$TMP/manifest.toml" <<'EOF'
manifest_version = 1

[rice]
name = "test"
version = "0.0.0"

[assumptions]
platform = "test"

[packages]
required = []
build = []
optional = []
EOF
}

# Required missing source fails.
base
cat >>"$TMP/manifest.toml" <<'EOF'

[[components]]
id = "required"
type = "files"
[[components.entries]]
source = "missing/required.txt"
destination = "@config@/lerp/required.txt"
EOF
if manifest validate >"$TMP/out" 2>"$TMP/err"; then fail 'a required missing source passed'; fi
grep -q 'required: source missing: missing/required.txt' "$TMP/err" || fail 'required missing-source error text changed'

# Optional component: a warning, not an error.
base
cat >>"$TMP/manifest.toml" <<'EOF'

[[components]]
id = "optional-component"
type = "files"
optional = true
[[components.entries]]
source = "missing/optional.txt"
destination = "@config@/lerp/optional.txt"
EOF
manifest validate >"$TMP/out" 2>"$TMP/err" || fail 'an optional component was fatal'
grep -q 'manifest ok' "$TMP/out" || fail 'optional success line missing'
grep -q 'optional-component: source missing: missing/optional.txt' "$TMP/err" || fail 'optional warning missing'
grep -q 'optional, skipped' "$TMP/err" || fail 'optional warning does not say it was skipped'

# Optional entry and optional tree behave the same way.
base
cat >>"$TMP/manifest.toml" <<'EOF'

[[components]]
id = "optional-entry"
type = "files"
[[components.entries]]
source = "missing/entry.txt"
destination = "@config@/lerp/entry.txt"
optional = true

[[components]]
id = "optional-tree"
type = "tree"
source = "missing/tree"
destination = "@data@/lerp/tree"
optional = true
EOF
manifest validate >/dev/null 2>"$TMP/err" || fail 'optional entry/tree was fatal'
grep -q 'optional, skipped' "$TMP/err" || fail 'optional entry/tree warning missing'

# Known symbolic tokens are accepted in every position.
base
printf 'x\n' >"$TMP/src.txt"
cat >>"$TMP/manifest.toml" <<'EOF'

[[components]]
id = "tokens"
type = "files"
command = "true @core@/@shell@/@plugin@/@data@/cmd"
[[components.entries]]
source = "src.txt"
destination = "@config@/lerp/@data@/@state@/@bin@/@cache@/@home@/x"
EOF
manifest validate >"$TMP/out" 2>"$TMP/err" || fail 'known tokens were rejected'
if grep -q 'unknown token' "$TMP/err"; then fail 'known token reported as unknown'; fi

# Unknown tokens in each position fail with the position named.
for where in entry tree command; do
    base
    case $where in
        entry)
            printf 'x\n' >"$TMP/src.txt"
            cat >>"$TMP/manifest.toml" <<'EOF'

[[components]]
id = "typo-entry"
type = "files"
[[components.entries]]
source = "src.txt"
destination = "@confg@/lerp/typo.txt"
EOF
            expected='typo-entry: entry destination: unknown token @confg@'
            ;;
        tree)
            mkdir -p "$TMP/tree"
            cat >>"$TMP/manifest.toml" <<'EOF'

[[components]]
id = "typo-tree"
type = "tree"
source = "tree"
destination = "@nope@/tree"
EOF
            expected='typo-tree: destination: unknown token @nope@'
            ;;
        command)
            cat >>"$TMP/manifest.toml" <<'EOF'

[[components]]
id = "typo-command"
type = "build"
command = "sh build.sh @prefx@/x"
EOF
            expected='typo-command: command: unknown token @prefx@'
            ;;
    esac
    if manifest validate >"$TMP/out" 2>"$TMP/err"; then fail "an unknown $where token passed"; fi
    grep -q "$expected" "$TMP/err" || fail "unknown $where token error text changed"
done

# Optional flags survive in the tab-separated action rows.
base
mkdir -p "$TMP/tree"
printf 'a\n' >"$TMP/a"
printf 'b\n' >"$TMP/b"
cat >>"$TMP/manifest.toml" <<'EOF'

[[components]]
id = "optional-tree"
type = "tree"
source = "tree"
destination = "@data@/tree"
optional = true

[[components]]
id = "mixed-files"
type = "files"
[[components.entries]]
source = "a"
destination = "@config@/a"
[[components.entries]]
source = "b"
destination = "@config@/b"
optional = true

[[components]]
id = "optional-build"
type = "build"
command = "sh build.sh"
optional = true
EOF
manifest actions >"$TMP/actions" || fail 'actions failed'
[ "$(awk -F '\t' '$1=="optional-tree"{print $7}' "$TMP/actions")" = 1 ] || fail 'tree optional flag missing'
[ "$(awk -F '\t' '$1=="mixed-files" && $3=="a"{print $7}' "$TMP/actions")" = 0 ] || fail 'required entry marked optional'
[ "$(awk -F '\t' '$1=="mixed-files" && $3=="b"{print $7}' "$TMP/actions")" = 1 ] || fail 'optional entry flag missing'
[ "$(awk -F '\t' '$1=="optional-build"{print $7}' "$TMP/actions")" = 1 ] || fail 'build optional flag missing'

# Sibling repo components warn (and exit 0) when the sibling dir is absent,
# and fail strictly when the sibling dir exists but the source is missing.
base
cat >>"$TMP/manifest.toml" <<'EOF'

[[components]]
id = "sibling-core"
type = "tree"
repo = "core"
source = "qml/LerpCore"
destination = "@data@/lerp/qml/LerpCore"

[[components]]
id = "sibling-classic"
type = "tree"
repo = "mac"
source = "config/quickshell/Mac"
destination = "@config@/quickshell/Mac"

[[components]]
id = "sibling-plugin"
type = "tree"
repo = "hyprdecor"
source = "src"
destination = "@data@/lerp/hyprdecor"
EOF
LERP_CORE_DIR="$TMP/absent-core" \
LERP_MAC_DIR="$TMP/absent-classic" \
HYPRDECOR_DIR="$TMP/absent-plugin" \
    manifest validate >"$TMP/out" 2>"$TMP/err" ||
    fail 'absent sibling repos were fatal'
grep -q "sibling repo 'core' not found" "$TMP/err" ||
    fail 'absent core warning missing'
grep -q "sibling repo 'mac' not found" "$TMP/err" ||
    fail 'absent mac warning missing'
grep -q "sibling repo 'hyprdecor' not found" "$TMP/err" ||
    fail 'absent hyprdecor warning missing'

mkdir -p "$TMP/present-core" "$TMP/present-classic" "$TMP/present-plugin"
if LERP_CORE_DIR="$TMP/present-core" \
   LERP_MAC_DIR="$TMP/present-classic" \
   HYPRDECOR_DIR="$TMP/present-plugin" \
   manifest validate >"$TMP/out" 2>"$TMP/err"; then
    fail 'present sibling repos with missing sources passed'
fi
grep -q 'sibling-core: source missing: qml/LerpCore' "$TMP/err" ||
    fail 'present core missing-source error text changed'
grep -q 'sibling-classic: source missing: config/quickshell/Mac' "$TMP/err" ||
    fail 'present mac missing-source error text changed'
grep -q 'sibling-plugin: source missing: src' "$TMP/err" ||
    fail 'present hyprdecor missing-source error text changed'

mkdir -p "$TMP/present-core/qml/LerpCore" \
         "$TMP/present-classic/config/quickshell/Mac" \
         "$TMP/present-plugin/src"
LERP_CORE_DIR="$TMP/present-core" \
LERP_MAC_DIR="$TMP/present-classic" \
HYPRDECOR_DIR="$TMP/present-plugin" \
    manifest validate >"$TMP/out" 2>"$TMP/err" ||
    fail 'present sibling repos with valid sources failed'

# The real manifest parses and validates.
LERP_ROOT="$ROOT" LERP_MANIFEST="$ROOT/manifest.toml" "$DEV" manifest validate >/dev/null ||
    fail 'the repository manifest does not validate'

echo "manifest-test: ok"
