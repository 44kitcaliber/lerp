# AGENTS.md

**lerp** — Hyprland Lua config, session/CLI helpers, manifest installer, and `lerp-dev` C++ toolchain. Code is authoritative; update affected docs in the same change.

## Map & Verify

| Area | Path | Verify |
| --- | --- | --- |
| Hyprland Lua | `config/hypr/` | `luac -p config/hypr/hyprland.lua config/hypr/conf.d/*.lua && sh tests/hypr-conf-order.test.sh` |
| CLI & session | `bin/`, `lib/lerp-common.sh`, `config/hypr-lerp/`, `config/session/` | `sh tests/run.sh` |
| `lerp-dev` | `tools/lerp-dev/` | `sh tools/build-dev.sh && ctest --test-dir build/tools --output-on-failure` |
| Manifest & export | `manifest.toml`, `install.sh`, `uninstall.sh`, `scripts/export.sh` | `build/tools/lerp-dev manifest validate && ./scripts/export.sh --check` |

Full offline gate: `sh tests/run.sh < /dev/null`.

## Anti-Slop Rules

- **No banners or prose walls**: never write `# ── ... ──`, `# === ... ===`, or multi-sentence file essays.
- **Comment *why*, never *what***: one short line only for non-obvious quirks, ordering constraints, or compositor behavior. No docstrings restating names, no migration lore, no process notes.
- **Reuse, don't copy-paste**: put shared POSIX helpers in `lib/lerp-common.sh` and shared C++ helpers in `tools/lerp-dev/util.{h,cpp}` / `jsonutil.{h,cpp}` / `imageops.{h,cpp}`.
- **Zero dead code**: delete unused functions, flags, fallbacks, and obsolete compatibility shims immediately. Never add guards for impossible states.
- **No test bloat**: test behavior, not source-text regexes or deleted features.
- **No doc sprawl**: do not create new `.md` files unless asked. Keep diffs surgical; do not reformat untouched code.

## Invariants

1. **Non-destructive install**: preserve `conf.d/99-local.lua` and the `-- >>> Lerp user block >>>` block in `hyprland.lua`.
2. **Safe reload**: never run bare `hyprctl reload` while the shell runs; use `bin/lerp-reload`.
3. **XDG paths only**: use `${XDG_*:-...}` or `lerp-paths.lua`; zero personal paths or secrets (`./scripts/export.sh --check` must pass).
4. **Live desktop safety**: never kill/restart the compositor or run `install.sh` unasked.
5. **Evidence only**: never claim a test or build passed without running it. Commit only when asked.
