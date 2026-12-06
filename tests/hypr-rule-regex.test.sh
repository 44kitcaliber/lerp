#!/bin/sh
# Hyprland window/layer rule regexes are matched with RE2 FullMatch, so a pattern
# that is only a prefix (e.g. "^lerp-plugin-overlay-") never matches anything.
# Every anchored namespace/class pattern in config/hypr must end in ".*" or "$".
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
bad=$(grep -rnoE '(namespace|class|title|initial_class|initial_title) = "\^[^"]*"' "$ROOT/config/hypr" \
    | grep -vE '(\.\*|\$)"$' || true)
if [ -n "$bad" ]; then
    printf 'hypr-rule-regex: prefix-only rule regex never matches (FullMatch):\n%s\n' "$bad" >&2
    exit 1
fi
# The plugin glass rule must still match the namespaces LerpCore gives plugin surfaces.
python3 - "$ROOT/config/hypr/hyprland.lua" <<'PY'
import re, sys
src = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r'name = "lerp-plugins", match = \{ namespace = "([^"]+)" \}', src)
assert m, "lerp-plugins rule missing"
rx = re.compile(m.group(1).replace("\\\\", "\\"))
for ns in ("lerp-plugin-overlay-dev.quotawarmer", "lerp-plugin-menu-lerp.clock"):
    assert rx.fullmatch(ns), "lerp-plugins rule does not match " + ns
assert not rx.fullmatch("lerp-plugin-dismiss"), "lerp-plugins rule must not blur the dismiss layer"
PY
echo "hypr-rule-regex: ok"
