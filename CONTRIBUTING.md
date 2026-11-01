# Contributing to Lerp

Repository map: [`README.md`](README.md#repositories). Agent rules: [`AGENTS.md`](AGENTS.md).

Lerp is a personal desktop snapshot kept in the shape of maintainable repositories; contributions
are welcome when they keep the session configuration, helpers, docs and installer reproducible,
XDG-aware, and free of machine-specific state.

## Repositories and sibling layout

Check out the five repositories side by side so cross-repo scripts and integration tests find each
other without extra setup:

```text
lerp-workspace/
├── lerp/          # Hyprland Lua config, themes, helpers, installer, manifest, lerp-dev, docs
├── core/     # Shared LerpCore QML module, settings schema, built-in plugins, SettingsCore C++ plugin
├── mac/      # Mac shell (`Mac`), standalone LerpSettings, LerpLock, shaders, UI kit
├── hyprdecor/  # C++ Hyprland window plugin
└── hyprlerp/      # Pinned Hyprland fork
```

Environment variables (`LERP_DIR`, `LERP_CORE_DIR`, `LERP_MAC_DIR`, `HYPRDECOR_DIR`,
`HYPRLERP_DIR`, `LERP_DEV`) override the default `../<repo>` sibling lookup.

## Ground rules

1. **Do not commit live state** (caches, logs, app history, browser data, big wallpapers,
   tokens, private keys, or absolute home paths). Export with [`scripts/export.sh`](scripts/export.sh)
   after `--dry-run`, run `./scripts/export.sh --check`, and review `git diff --stat` and
   [`config/lerp/config.example.json`](config/lerp/config.example.json).
2. **Update [`manifest.toml`](manifest.toml) when adding an installed file or component.**
   `install.sh`, `uninstall.sh` and `bin/lerp-rice` all read it; a file missing from it is not
   installed. After editing `manifest.toml`, regenerate
   [`tests/fixtures/manifest-golden.json`](tests/fixtures/manifest-golden.json) and run
   `build/tools/lerp-dev manifest validate`.
3. **Keep machine-specific settings out of shared files.** Use
   `~/.config/hypr/conf.d/99-local.lua` (created once, never deleted) or the preserved
   `Lerp user block` at the end of `hyprland.lua`; see
   [`examples/hypr-machine.lua`](examples/hypr-machine.lua).
4. **The installer stays idempotent and user-local**: no root operations, no package-manager
   calls, no service enablement.
5. **Keep docs accurate and links valid.** Relative Markdown links in `lerp` must point to files
   inside `lerp`; refer to paths in sibling repos with inline code spans naming the repo
   (for example, `` `mac/config/quickshell/Mac/docs/UI-KIT.md` `` or
   `` `hyprdecor/build.sh` ``).

## Adding a component

```toml
# manifest.toml
[[components]]
id = "my-helper"
name = "My helper"
type = "files"          # tree | files | build | reference (documented, not installed)
group = "helpers"
[[components.entries]]
source = "bin/my-helper"
destination = "@bin@/my-helper"
mode = "755"
```

Components sourced from a sibling repository declare `repo = "core"`, `repo = "mac"`, or
`repo = "hyprdecor"`. Validate with `build/tools/lerp-dev manifest validate` and
`./install.sh --dry-run --skip-deps --skip-build --no-start`.

## Workflow and style

Run the repository's test suite before opening a change, then stage carefully (`git add -p`) and
commit with a small, coherent message.

- **Shell:** POSIX `sh` for `bin/*`, `lib/*`, and `compositor/*`; `bash` only where arrays or
  `[[ ]]` are needed (`install.sh`, `uninstall.sh`, `scripts/export.sh`); shellcheck-clean.
- **Lua:** four spaces, `hl.*` APIs, one bind or rule per line with a brief comment.
- **QML (`core`, `mac`):** four spaces, UI tokens, not raw colours or durations
  (`mac/config/quickshell/Mac/docs/UI-KIT.md`).
- **C++ (`tools/lerp-dev/`):** Qt 6 Core/Gui/Network/Test, CMake + Ninja; follow `hyprdecor` /
  `core/settings-core` conventions for sibling C++ code, and test compositor changes against
  a live or nested session before claiming a fix.
- **Markdown:** one sentence per line where practical, fenced commands, valid relative links.
- **Commits:** `area: short message` (e.g. `install:`, `hypr:`, `bin:`, `tools:`, `docs:`,
  `plugin:`, `shell:`, `export:`).

## Running tests

Run the full offline verification suite for `lerp` (builds `tools/lerp-dev`, runs `ctest`, shell
syntax checks, `tests/*.test.sh` including `docs-claims.test.sh`, relative Markdown link validation,
`manifest validate`, `lua-check`, `license-check`, `naming-check`, `export.sh --check`, and
sandboxed install/uninstall dry-runs):

```sh
sh tests/run.sh
```

Useful individual commands:

```sh
sh tools/build-dev.sh
ctest --test-dir build/tools --output-on-failure
build/tools/lerp-dev manifest validate
build/tools/lerp-dev lua-check
build/tools/lerp-dev license-check
build/tools/lerp-dev naming-check
sh tests/docs-claims.test.sh
./scripts/export.sh --check
```

Sibling repositories (`LERP_CORE_DIR`, `LERP_MAC_DIR`, `HYPRDECOR_DIR`, `HYPRLERP_DIR`) are
optional for standalone checks; when present, cross-repo assertions run automatically.

Sibling test suites:

```sh
# core
cd ../core && sh settings-core/build.sh --test

# mac
cd ../mac && sh tests/run.sh

# hyprdecor
cd ../hyprdecor && sh tests/run.sh

# hyprlerp
cd ../hyprlerp && cmake -S . -B build-test -G Ninja -DCMAKE_BUILD_TYPE=Debug && \
  cmake --build build-test --target hyprland_gtests -j"$(nproc)" && \
  ctest --test-dir build-test --output-on-failure
```

Live/nested compositor behaviour, performance, and real PAM/session-lock paths are not automated;
prefer pure functions or source invariants where live Wayland is not needed.
