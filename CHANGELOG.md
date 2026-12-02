# Changelog

All notable changes to Lerp are documented here.

## [Unreleased]

## [1.0.0] - 2026-12-02

### Added

- Six-repository layout: `lerp` (Hyprland Lua config, themes, unified `lerp` CLI, installer, manifest, `lerp-dev`, docs), `core` (shared `LerpCore` QML services and C++ `SettingsCore`/`LerpFiles`/`LerpPlugins`/`LerpSystem` modules), `mac` (`Mac` shell, standalone `LerpSettings` app, `LerpLock`, and `LerpGreeter`), `greeter` (standalone `greetd` Wayland greeter backend), `hyprdecor` (C++ Hyprland window plugin), and `hyprlerp` (pinned Hyprland fork with native floating, shared stacking, minimize, modal handling, and compositor Liquid Glass).
- Unified `lerp` CLI with `config`, `shell`, `theme`, `wallpaper`, `screenshot`, `record`, `settings`, `reload`, and `doctor` subcommands plus zsh/bash/fish completions.
- Extensible plugin platform supporting menu-bar widgets, desktop widgets, control-center tiles, Spotlight search providers, commands, themes, and services.
- Automatic Light/Dark wallpaper pairs, minimal lock-screen settings, `Super + .` emoji picker, and compositor-native Liquid Glass with solid fallback when native support is unavailable.
- Upstream Hyprland rebase automation (`compositor/bump-upstream.sh`), `ldd`-guarded session startup (`compositor/hyprlerp-session` with `--no-nixgl`), and `hyprlerp.lock` pinned to `v0.57.2.1` (`63fd1674c`).
