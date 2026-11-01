# Hyprland configuration

This is the Hyprland Lua configuration baseline for Lerp. `install.sh` copies it
into `$XDG_CONFIG_HOME/hypr` and keeps user files.

| File | Purpose |
| --- | --- |
| `hyprland.lua` | Entry point: XDG paths, `require(conf.d/*.lua)`, plugin gating/load hook, `lerp.lua`, layer rules, preserved user block. |
| `lerp-paths.lua` | Shared XDG config/data/state/cache/bin roots for the Lua config and helpers. |
| `lerp.lua` | Autostart (`lerp-scale-fix`, `awww-daemon`, sleep-lock hook, `lerp-start`), shell IPC binds, hardware keys, LerpLock bind. |
| `conf.d/00-monitors.lua` | Every output at its best mode, auto scale. |
| `conf.d/30-environment.lua` | Cursor sizes. |
| `conf.d/50-look-and-feel.lua` | Gaps, rounding 22, `border_size = 1`, blur, shadows, animations, VFR, no autoreload. |
| `conf.d/60-input.lua` | Keyboard layout (`us,ara`), pointer profile, touchpad, gestures. |
| `conf.d/70-binds.lua` | Applications, focus, workspaces, drag/resize. |
| `conf.d/80-window-rules.lua` | `float-by-default`, XWayland drag fix, `hyprland-run`. |
| `conf.d/85-accessibility.lua` | High-contrast and reduce-motion helpers. |
| `conf.d/85-nvim-help.lua` | Floating Neovim help popup. |
| `user/99-local.lua` | Template for the user-owned `conf.d/99-local.lua` (last in `conf.d/`, before `lerp.lua`); installed only when missing. |
| `hypridle.conf` | Sanitized pre-sleep lock example. LerpLock's helper maintains the live file; Hypridle itself is optional. |

## Window plugin

`hyprland.lua` only schedules `build-hyprdecor --if-stale` on **Hyprland 0.57+**. That
helper rebuilds if the stamp differs, loads `hyprdecor.so` if missing, and re-applies the
plugin options through `hyprdecor-apply`. On 0.55/0.56 the shell and Lua config work
without compositor-side title bars. `HYPRDECOR_DISABLE=1` or
`$XDG_STATE_HOME/hyprdecor-disabled` skips the plugin for recovery.
On hyprlerp sessions the plugin is built with `LERP_NATIVE` into
`$XDG_DATA_HOME/hyprdecor/lerp/` (see `hyprdecor/build.sh`).

## Applying changes

```sh
~/.local/bin/lerp-reload          # config-only; stops/restarts the shell
~/.local/bin/lerp-reload --full   # also re-applies monitors
```

Do **not** use plain `hyprctl reload` while Lerp is running: it replaces output capture
sources and can kill live screencopy surfaces. Autoreload is disabled in
`conf.d/50-look-and-feel.lua` for the same reason. `hypr-titlebars` uses the live plugin
apply path and falls back to `lerp-reload`.

## Machine-specific values

Monitors, per-device input tuning and host-only binds belong in
`$XDG_CONFIG_HOME/hypr/conf.d/99-local.lua` (created once, loaded last inside `conf.d/`, before
`lerp.lua`) or in the preserved `Lerp user block` at the end of `hyprland.lua` (which runs truly
last and is where `XF86` and post-`lerp.lua` overrides belong), keyed by `desc:`. See
[`../../examples/hypr-machine.lua`](../../examples/hypr-machine.lua).

`install.sh` syncs this tree into `$XDG_CONFIG_HOME/hypr` unless `--skip-hypr` is given.
It copies over the tree instead of deleting it, so user drop-ins survive. Existing files
are backed up under `$XDG_STATE_HOME/lerp/backups/<timestamp>/`. A `hyprland.lua` without
user-block markers is kept untouched and `hyprland.lua.new` is written alongside it.
