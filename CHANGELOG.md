# Changelog

All notable changes to Lerp are documented here.

## [Unreleased]

### Added

- Five-repository layout: `lerp` (Hyprland Lua config, themes, unified `lerp` CLI, installer, manifest, `lerp-dev`, docs), `core` (shared `LerpCore` QML services and C++ `SettingsCore`/`LerpFiles`/`LerpPlugins`/`LerpSystem` modules), `mac` (`Mac` shell, standalone `LerpSettings` app, and isolated `LerpLock`), `hyprdecor` (C++ Hyprland window plugin), and `hyprlerp` (pinned Hyprland fork with native floating, shared stacking, minimize, and compositor Liquid Glass).
- Unified `lerp` CLI with `config`, `shell`, `theme`, `wallpaper`, `screenshot`, `record`, `settings`, `reload`, and `doctor` subcommands plus zsh/bash/fish completions.
- Extensible plugin platform supporting menu-bar widgets, desktop widgets, control-center tiles, Spotlight search providers, commands, themes, and services.
- Automatic Light/Dark wallpaper pairs, minimal lock-screen settings, `Super + .` emoji picker, and compositor-native Liquid Glass with solid fallback when native support is unavailable.
- Upstream Hyprland rebase automation (`compositor/bump-upstream.sh`) and `ldd`-guarded session startup (`compositor/hyprlerp-session`).
