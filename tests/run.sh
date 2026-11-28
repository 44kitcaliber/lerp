#!/bin/sh
# One-command offline verification suite for lerp.
# Safe to run standalone (zero sibling repos required) or alongside sibling
# checkouts (LERP_CORE_DIR, LERP_MAC_DIR, HYPRDECOR_DIR, HYPRLERP_DIR).
# Never touches real $HOME, real XDG directories, or any live session.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

echo "==> 1. Build tools/lerp-dev and run ctest"
sh "$ROOT/tools/build-dev.sh"
ctest --test-dir "$ROOT/build/tools" --output-on-failure
export LERP_DEV="$ROOT/build/tools/lerp-dev"

echo "==> 2. Shell syntax checks"
bash -n "$ROOT/install.sh" "$ROOT/uninstall.sh" "$ROOT/scripts/export.sh" "$ROOT/scripts/release.sh"
for f in "$ROOT"/bin/*; do
    case "$(basename -- "$f")" in
        *.md) continue ;;
    esac
    [ -f "$f" ] || continue
    shebang=$(head -n 1 "$f" 2>/dev/null || true)
    case "$shebang" in
        *python3*) python3 -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1])' "$f" ;;
        *bash*) bash -n "$f" ;;
        *) sh -n "$f" ;;
    esac
done
for f in "$ROOT"/lib/*.sh "$ROOT"/compositor/*.sh "$ROOT/compositor/hyprlerp-session"; do
    [ -f "$f" ] && sh -n "$f"
done

echo "==> 3. Run repository tests (tests/*.test.sh)"
count=0
for t in "$ROOT"/tests/*.test.sh; do
    [ -f "$t" ] || continue
    count=$((count + 1))
    echo "--- $(basename -- "$t") ---"
    sh "$t"
done
echo "ran $count test files"

echo "==> 4. Validate relative Markdown links"
python3 - "$ROOT" <<'PY'
import pathlib
import sys

root = pathlib.Path(sys.argv[1]).resolve()
md_files = sorted(
    p for p in root.rglob("*.md")
    if "build" not in p.relative_to(root).parts
    and ".git" not in p.relative_to(root).parts
)


def iter_links(line: str):
    """Yield markdown link/image targets outside inline code spans."""
    n = len(line)
    i = 0
    while i < n:
        ch = line[i]
        if ch == "`":
            ticks = 1
            while i + ticks < n and line[i + ticks] == "`":
                ticks += 1
            end = line.find("`" * ticks, i + ticks)
            if end == -1:
                break
            i = end + ticks
            continue
        if ch == "\\":
            i += 2
            continue
        if ch == "[" or (ch == "!" and i + 1 < n and line[i + 1] == "["):
            j = i + 2 if ch == "!" else i + 1
            depth = 1
            while j < n and depth > 0:
                if line[j] == "\\":
                    j += 2
                    continue
                if line[j] == "`":
                    ticks = 1
                    while j + ticks < n and line[j + ticks] == "`":
                        ticks += 1
                    end = line.find("`" * ticks, j + ticks)
                    if end == -1:
                        j = n
                        break
                    j = end + ticks
                    continue
                if line[j] == "[":
                    depth += 1
                elif line[j] == "]":
                    depth -= 1
                j += 1
            if depth == 0 and j < n and line[j] == "(":
                k = j + 1
                while k < n and line[k].isspace():
                    k += 1
                start = k
                if k < n and line[k] == "<":
                    end = line.find(">", k + 1)
                    if end != -1:
                        target = line[k + 1 : end]
                        close = line.find(")", end + 1)
                        if close != -1:
                            yield target
                            i = close + 1
                            continue
                else:
                    pdepth = 0
                    while k < n:
                        c = line[k]
                        if c == "\\":
                            k += 2
                            continue
                        if c == "(":
                            pdepth += 1
                        elif c == ")":
                            if pdepth == 0:
                                break
                            pdepth -= 1
                        elif c.isspace() and pdepth == 0:
                            break
                        k += 1
                    target = line[start:k]
                    close = line.find(")", k)
                    if target and close != -1:
                        yield target
                        i = close + 1
                        continue
        i += 1


checked = 0
broken = []

for path in md_files:
    rel = path.relative_to(root)
    in_fence = False
    fence_char = ""
    fence_len = 0
    for lineno, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        stripped = line.lstrip()
        if not in_fence:
            if stripped.startswith("```") or stripped.startswith("~~~"):
                fence_char = stripped[0]
                fence_len = len(stripped) - len(stripped.lstrip(fence_char))
                in_fence = True
                continue
        else:
            if stripped.startswith(fence_char * fence_len) and not stripped.lstrip(fence_char).strip():
                in_fence = False
                continue
            continue

        for target in iter_links(line):
            if target.startswith(("http://", "https://", "mailto:", "#")):
                continue
            file_part = target.split("#", 1)[0]
            if not file_part:
                continue
            checked += 1
            resolved = (path.parent / file_part).resolve()
            try:
                resolved.relative_to(root)
                inside = True
            except ValueError:
                inside = False
            if not (inside and resolved.exists()):
                broken.append(f"{rel}:{lineno}: broken link '{target}'")

if broken:
    for item in broken:
        print(f"docs-links: {item}", file=sys.stderr)
    print(f"docs-links: FAILED ({len(broken)} broken link(s))", file=sys.stderr)
    sys.exit(1)

print(f"docs-links: ok ({checked} relative links checked across {len(md_files)} files)")
PY

echo "==> 5. Native lerp-dev checks"
"$LERP_DEV" manifest validate
"$LERP_DEV" lua-check
"$LERP_DEV" license-check
"$LERP_DEV" naming-check
"$LERP_DEV" timer-check
"$LERP_DEV" motion-literal-check

echo "==> 6. Secret and path scan"
"$ROOT/scripts/export.sh" --check

echo "==> 7. Sandboxed install/uninstall dry-run"
SANDBOX=$(mktemp -d "${TMPDIR:-/tmp}/lerp-dryrun.XXXXXX")
trap 'rm -rf "$SANDBOX"' EXIT HUP INT TERM
mkdir -p \
    "$SANDBOX/home" \
    "$SANDBOX/config" \
    "$SANDBOX/data" \
    "$SANDBOX/state" \
    "$SANDBOX/cache" \
    "$SANDBOX/runtime" \
    "$SANDBOX/bin"
chmod 700 "$SANDBOX/runtime"

env \
    HOME="$SANDBOX/home" \
    XDG_CONFIG_HOME="$SANDBOX/config" \
    XDG_DATA_HOME="$SANDBOX/data" \
    XDG_STATE_HOME="$SANDBOX/state" \
    XDG_CACHE_HOME="$SANDBOX/cache" \
    XDG_RUNTIME_DIR="$SANDBOX/runtime" \
    XDG_BIN_HOME="$SANDBOX/bin" \
    LERP_DEV="$LERP_DEV" \
    "$ROOT/install.sh" --dry-run --skip-deps --skip-build --no-start >/dev/null

env \
    HOME="$SANDBOX/home" \
    XDG_CONFIG_HOME="$SANDBOX/config" \
    XDG_DATA_HOME="$SANDBOX/data" \
    XDG_STATE_HOME="$SANDBOX/state" \
    XDG_CACHE_HOME="$SANDBOX/cache" \
    XDG_RUNTIME_DIR="$SANDBOX/runtime" \
    XDG_BIN_HOME="$SANDBOX/bin" \
    LERP_DEV="$LERP_DEV" \
    "$ROOT/uninstall.sh" --dry-run >/dev/null

echo "lerp tests/run.sh: ok"
