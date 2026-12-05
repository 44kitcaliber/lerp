# Third-party notices

This repository (`lerp`: Hyprland Lua config, session/CLI helpers, `lerp-dev`, installer,
`setup.sh`, `compositor/` scripts, and docs) is authored for Lerp and licensed under the
GNU General Public License v3.0 or later (`GPL-3.0-or-later`); see [`LICENSE`](LICENSE).

`lerp` contains no vendored third-party source trees. Third-party derived material and
bundled assets live in their owning sibling repositories, each with its own
`THIRD_PARTY_NOTICES.md` and `LICENSES/` directory:

- [`core`](https://github.com/thelerp/core) — `gemoji` emoji metadata (MIT) and derived core QML/JS helpers & translations (MIT)
- [`mac`](https://github.com/thelerp/mac) — derived Classic shell, Settings, and Lock UI components (MIT), Open Runde fonts (SIL OFL-1.1), Hugeicons outlines (MIT)
- [`hyprdecor`](https://github.com/thelerp/hyprdecor) — Hugeicons title bar button outlines (MIT); builds against Hyprland headers (BSD-3-Clause)
- [`hyprlerp`](https://github.com/thelerp/hyprlerp) — Hyprland fork (BSD-3-Clause)

## Runtime dependencies (not vendored)

| Dependency | License | Use | Obligation |
| --- | --- | --- | --- |
| [Quickshell](https://github.com/quickshell-mirror/quickshell) | LGPL-3.0 | Shell and lock runtime | Runtime dependency; GPL-3.0 compatible. |
| [Hyprland](https://github.com/hyprwm/Hyprland) | BSD-3-Clause | Compositor; `hyprlerp` fork and `hyprdecor` headers | Retain `LICENSES/BSD-3-Hyprland.txt`; do not imply endorsement. |
| Qt 6 | LGPL-3.0 / GPL-3.0 | QML and C++ runtime | Compatible with GPL-3.0-or-later. |
| PipeWire, BlueZ, NetworkManager, UPower, PAM | Various system licenses | System services over documented interfaces | No code incorporation. |

## Rules

1. Do not introduce GPL-3.0-incompatible code (`GPL-2.0-only`, `AGPL`, or proprietary material).
2. Keep upstream notices in the repository that actually contains the derived files; `manifest.toml` installs each repo's notices into `$XDG_DATA_HOME/lerp/licenses/`.
3. Verify with `build/tools/lerp-dev license-check`.
