# Lerp

A Wayland desktop built on **Hyprland** (`hyprlerp`) and **Quickshell**.

Menu bar, Dock, Control Center, Spotlight, notifications, desktop icons, a standalone Settings app, an isolated lock screen (`LerpLock`), compositor-side title bars and genie minimize (`hyprdecor`), and compositor Liquid Glass (`hyprlerp`).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/desktop-mac-dark.webp">
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/desktop-mac-light.webp">
  <img alt="Lerp desktop (mac shell variant)" src="docs/assets/desktop-mac-dark.webp">
</picture>

<p align="center">
  <sub>Shown: the <a href="https://github.com/thelerp/mac"><code>mac</code></a> shell variant — <a href="docs/assets/desktop-mac-dark.webp">Dark</a> · <a href="docs/assets/desktop-mac-light.webp">Light</a></sub>
</p>

## Install

Install the prebuilt multi-distro release on Ubuntu 24.04/26.04, Debian 13, Fedora, Arch Linux, or openSUSE Tumbleweed:

```sh
curl -fsSL https://github.com/thelerp/lerp/releases/latest/download/install.sh | sh
```

Preview without making changes (`--dry-run`), or pass flags after `--`:

```sh
curl -fsSL https://github.com/thelerp/lerp/releases/latest/download/install.sh | sh -s -- --dry-run
```

On Arch Linux, if you prefer building from source instead of using the prebuilt runtime:

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/thelerp/lerp/main/setup.sh)
```

For manual non-root installation or cloning locally, see [`docs/install.md`](docs/install.md).

## Repositories

Lerp is split into five repositories under [github.com/thelerp](https://github.com/thelerp):

| Repo | Role |
| --- | --- |
| [**`lerp`**](https://github.com/thelerp/lerp) | Hyprland Lua config, themes, session & CLI helpers, installer, docs |
| [**`core`**](https://github.com/thelerp/core) | Shared `LerpCore` QML services, C++ `SettingsCore` modules, plugin runtime |
| [**`mac`**](https://github.com/thelerp/mac) | macOS-inspired shell frontend, standalone Settings app, and `LerpLock` |
| [**`hyprdecor`**](https://github.com/thelerp/hyprdecor) | C++ Hyprland plugin for title bars, adaptive tinting, and genie minimize |
| [**`hyprlerp`**](https://github.com/thelerp/hyprlerp) | Pinned Hyprland fork (`v0.57.2`) with native floating and Liquid Glass |

One shared core (`core`) supports swappable shell frontends (`mac` is the currently shipped shell; `shell` is planned).

## Highlights

- **Compositor Liquid Glass & title bars** — 4K SDF refraction in `hyprlerp`, adaptive per-app title-bar tinting and genie minimize in `hyprdecor`, plus a `lerp-profile lite` fallback.
- **Native settings & CLI** — standalone Settings app backed by C++ `SettingsCore` (typed schema, atomic writes) and `lerp-config`.
- **Isolated lock screen** — `LerpLock` runs as a separate process so a shell crash never unlocks the session.
- **Built-in theming & plugins** — wallpaper-aware `lerp-theme` for GTK 3/4, terminals, and Qt, plus 10 built-in plugins.
- **Safe updates & rollback** — `lerp-update` backs up configs and rolls back plugin rebuild failures; machine overrides live in `~/.config/hypr/conf.d/99-local.lua`.

## Quick commands

```sh
lerp-reload                # guarded reload (avoid bare `hyprctl reload`)
lerp-profile lite | full   # switch between Frost and Liquid Glass
lerp-restore --latest      # restore previous config backup
./uninstall.sh --dry-run   # preview uninstall
```

## Docs & tests

- Documentation map: [`docs/README.md`](docs/README.md) ([install](docs/install.md), [architecture](docs/architecture.md), [keybinds](docs/keybinds.md), [session](docs/session.md), [release](docs/release.md))
- Run offline tests in any repo: `sh tests/run.sh` (`bash tests/run.sh` in `hyprdecor`)

## License

GNU General Public License v3.0 or later (`GPL-3.0-or-later`) — see [`LICENSE`](LICENSE) and [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md). `hyprlerp` remains under Hyprland's `BSD-3-Clause` license; sibling repositories carry their own third-party notices.
