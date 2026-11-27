# Keybinds

Binds are defined in `config/hypr/conf.d/70-binds.lua` (apps, focus, workspaces, dragging),
`config/hypr/lerp.lua` (Lerp's global shortcuts, hardware keys, lock), and `config/hypr/hyprland.lua`
(title bars, bar, Settings).

Lerp's own keys use Hyprland's `global` dispatcher on `lerp:<name>`. The shell registers each name with
`Quickshell.Hyprland.GlobalShortcut` (appid `lerp`), so a key press calls the shell directly and starts
no `qs` process. The `qs -c Lerp ipc call …` targets remain for scripts and plugins.

Apply edits with `lerp-reload` (see [Applying changes](#applying-changes)). If a bind does nothing,
check the shell runs: `qs -c Lerp ipc call bar toggle`.

## Applications and windows

| Keys | Action |
| --- | --- |
| `Super + Return` | Terminal: `$LERP_TERMINAL`, then `kitty`, `foot`, `alacritty`, `wezterm`, `ghostty`, `konsole`; first installed wins. |
| `Super + E` | `xdg-open "$HOME"` (system file manager). |
| `Super + B` | Browser: `zen-browser`, `zen`, `firefox`, `chromium`, `google-chrome-stable`, `brave`; first installed wins. |
| `Super + H` | Neovim help popup (`nvim-help`; uses `$LERP_EDITOR` / `$LERP_TERMINAL` when set). |
| `Super + Q` / `Super + W` | Close the focused window. |
| `Super + J` | Toggle split direction (dwindle). |
| `Super + Ctrl + T` | Toggle the focused window floating/tiled. |
| `Super + T` | Toggle the whole workspace tiled/floating. |
| `Super + Shift + W` | Show/hide title bars. Persists state and re-applies plugin options; falls back to `lerp-reload`, never a bare reload. |
| `Super + Shift + B` | Show/hide the Lerp menu bar. |
| `Super + L` | Lock with LerpLock (starts an IPC-capable LerpLock if needed). |
| `Super + Space` | Spotlight. |
| `Super + V` | Clipboard history. |
| `Super + .` | Emoji picker. |
| `Super + Z` / `Super + ,` | Lerp Settings. |
| `Ctrl + Alt + W` | Wallpaper picker. |
| `Print` | Region screenshot (`slurp` + `grim` with `hyprpicker` freeze; falls back to Lerp's QML crop if `slurp` is absent). |
| `Alt + Tab` | Lerp window switcher. |

## Focus and workspaces

| Keys | Action |
| --- | --- |
| `Super + ←/→/↑/↓` | Focus in that direction. |
| `Super + 1…9, 0` | Focus workspace 1–10. |
| `Super + Shift + 1…9, 0` | Move the focused window to workspace 1–10. |
| `Super + S` | Toggle special workspace `magic`. |
| `Super + Shift + S` | Move the focused window to `special:magic`. |
| `Super + mouse wheel down` / `up` | Next / previous existing workspace on this monitor (`e+1` / `e-1`; wraps, never creates empty ones). |
| `Super + mouse:272` / `mouse:273` | Drag to move / resize the window. |

Three-finger horizontal swipe switches workspaces; distance is deliberately 700 px and the force
threshold 60, because Hyprland's defaults jump on the slightest flick.

## Lerp surfaces

| Keys | IPC / action |
| --- | --- |
| `Super + Space` / `Super + V` / `Super + .` | `lerp:spotlight` / `lerp:clipboard` / `lerp:emoji` (same handlers as the IPC) |
| `Super + Z` / `Super + ,` | `lerp:settings` |
| `Ctrl + Alt + W` | `lerp:wallpapers` |
| `Print` | `lerp:screenshot-region` |
| `Super + Shift + B` | `lerp:bar-toggle` |
| `Alt + Tab` / `Alt + Shift + Tab` | `lerp:switcher-next` / `lerp:switcher-prev`; releasing Alt fires `lerp:switcher-commit` |
| Wheel or trackpad scroll over a Dock app icon | Focus the next / previous window of that app (wraps; minimised windows return). |

Other IPC targets have no default bind:

```sh
qs -c Lerp ipc call bar toggle
qs -c Lerp ipc call spotlight toggle
qs -c Lerp ipc call switcher next
qs -c Lerp ipc call plugins list
qs -c LerpLock ipc call lockscreen lock     # LerpLock is its own Quickshell config
qs -c LerpLock ipc call lockscreen state    # ready | busy | stopping
```

## Hardware keys

Volume, mute, microphone-mute, brightness, keyboard-backlight and media-key binds all use
`locked = true` (they work on the lock screen). Each bind runs a Lua function at key-press time: when the
shell has registered `lerp:hardware-<action>` it dispatches there (shell OSD, no process); otherwise
it runs the existing `wpctl` / `brightnessctl` / `ddcutil` fallback. A compositor without
`hl.global_shortcut_registered` keeps the previous `sh -c 'qs … || fallback'` path. Media keys
dispatch the shell's `lerp:media-*` shortcut and drive `Quickshell.Services.Mpris` in the shell;
there is no `playerctl` fallback when the shell is down. Each bind is preceded by
`pcall(hl.unbind, key)`, so an earlier bind never fires twice.

| Keys | Action |
| --- | --- |
| `XF86AudioRaiseVolume` / `LowerVolume` | Volume ±5 %; raise capped at 100 % (`wpctl`). |
| `XF86AudioMute` / `XF86AudioMicMute` | Mute output / microphone. |
| `XF86MonBrightnessUp` / `Down` | Backlight ±5 % (`brightnessctl`, then `ddcutil`). |
| `XF86KbdBrightnessUp` / `Down` | Keyboard backlight ±10 % (`brightnessctl`). |
| `XF86AudioPlay` / `Pause` / `Next` / `Prev` | MPRIS playback through the shell's `MediaKeys` service. |

## Input and layout

| Keys / gesture | Action |
| --- | --- |
| `Alt + Shift` | Toggle `us` / `ara` layout (`grp:alt_shift_toggle`). |
| Menu-bar layout indicator (click / right-click / scroll) | Next layout / picker / cycle. |
| Three-finger horizontal swipe | Workspace switch. |

`Super + Space` is Spotlight, so it is not used for layout switching.

## Input methods and accessibility

fcitx5 starts at login only when installed; the menu bar shows its input-method label and click toggles
it (fcitx5's own toggle is normally `Ctrl + Space`).

```sh
lerp-ime status
lerp-ime toggle
lerp-ime reload

lerp-a11y status
lerp-a11y high-contrast on|off|toggle
lerp-a11y reduce-motion on|off|toggle
lerp-a11y orca
```

`lerp-a11y` changes settings over shell IPC and reports an error if Lerp is not running, rather
than editing `config.json`.

## Global shortcuts from apps

Apps using the XDG GlobalShortcuts portal register a *name*; Hyprland assigns no key (no app
portal binds are active by default). Add your own portal binds in `conf.d/99-local.lua` or the
`Lerp user block`:

```lua
-- hl.bind("SUPER + F5", hl.dsp.global("<app>:<shortcut>"))
```

`hyprctl globalshortcuts` lists registered names.
Some apps warn that Alt can leak into Electron menus; choose modifier-free keys if so. See
`config/quickshell/Lerp/docs/SHORTCUTS.md` (imported; verify against code).

## Applying changes

```sh
"${XDG_BIN_HOME:-$HOME/.local/bin}/lerp-reload"          # config-only reload, shell restarted
"${XDG_BIN_HOME:-$HOME/.local/bin}/lerp-reload" --full   # also re-apply monitors
```

A plain `hyprctl reload` can kill live screencopy surfaces; the wrapper stops the shell first and starts it
again. Applications stay open.

## Optional helper commands (not bound by default)

These commands claim no keys; bind them in `conf.d/99-local.lua` if wanted:

```lua
hl.bind("SUPER + O",         hl.dsp.exec_cmd("lerp-window pop"))
hl.bind("SUPER + M",         hl.dsp.exec_cmd("lerp-window minimize"))
hl.bind("SUPER + CTRL + F",  hl.dsp.exec_cmd("lerp-window tiled-fullscreen"))
hl.bind("SUPER + SHIFT + K", hl.dsp.exec_cmd("lerp-appearance gaps toggle"))
hl.bind("SUPER + CTRL + K",  hl.dsp.exec_cmd("lerp-keybinds"))
```

## Customizing

Add binds in `~/.config/hypr/conf.d/99-local.lua` (created once, loaded last inside `conf.d/`,
before `lerp.lua`) or in the preserved `Lerp user block` at the end of `hyprland.lua`, which runs
truly last (after `conf.d/*.lua`, `lerp.lua`, and trailing `hyprland.lua` settings). Put `XF86`
hardware/media overrides and other post-`lerp.lua` overrides in the `Lerp user block`, since
`lerp.lua` unbinds and rebinds `XF86` chords after `conf.d/` runs. Remove a conflicting bind first:

```lua
pcall(hl.unbind, "SUPER + B")
hl.bind("SUPER + B", hl.dsp.exec_cmd("firefox"))
```

Keep machine-specific binds there; see [`examples/hypr-machine.lua`](../examples/hypr-machine.lua). Modifier
names are Hyprland's (`SUPER`, `SHIFT`, `CTRL`, `ALT`, `mouse:272`, …).
