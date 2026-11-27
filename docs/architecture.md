# Architecture

The desktop is five cooperating layers:

```text
Hyprland (compositor, Lua config)
├── hyprdecor (C++ plugin)        title bars, placement, genie, drag, zoom
├── layer surfaces (Wayland)         lerp-bar / lerp-bar-bg / lerp-dock / lerp-spotlight / lerp-screenshot / lerp-widgets
├── qs -c Lerp                       one long-lived shell process
│   ├── bar, Dock, desktop, widgets, apps
│   ├── plugin host
│   └── one active visual variant    lerp (GTK/GNOME-adjacent) or classic (macOS-inspired)
├── qs -c LerpSettings               separate Settings application
└── qs -c LerpLock                   separate, on-demand lock process
```

The `qs -c` names (`Lerp`, `LerpSettings`, `LerpLock`) are the boundary names of the three
processes.

## Platform topology

The platform is split across **five** sibling repositories (`lerp-shell` is reserved for the future
original Lerp design language):

| Repository | Responsibility | Installed root(s) |
| --- | --- | --- |
| **`lerp`** | Hyprland Lua config, themes, session helpers, XDG portal backends, manifest/installer, `lerp-dev`, docs | `@config@/hypr`, `@config@/hypr-lerp`, `@bin@`, `@data@/lerp/themes` |
| **`core`** | Shared `LerpCore` QML module (services, settings schema, migrations, plugin host & built-ins), C++ `SettingsCore`/`LerpFiles`/`LerpPlugins`/`LerpSystem` QML plugins, core CLI helpers | `@data@/lerp/qml/LerpCore`, `@data@/lerp/qml/{SettingsCore,LerpFiles,LerpPlugins,LerpSystem}`, `@bin@` |
| **`mac`** | macOS-inspired shell presentation (`Mac`), standalone `LerpSettings`, `LerpLock`, shaders and UI kit | `@config@/quickshell/{Mac,LerpSettings,LerpLock}` |
| **`hyprdecor`** | C++ Hyprland window decoration plugin (title bars, genie minimize, motion, placement) | `@data@/hyprdecor/hyprdecor.so`, `@data@/lerp/hyprdecor` |
| **`hyprlerp`** | Pinned Hyprland fork (`compositor/hyprlerp.lock`) | System compositor binary + GDM session |

`install.sh`, `lerp-start`, and `lerp-shell-select` manage the active shell symlink
`$XDG_CONFIG_HOME/quickshell/Lerp -> Mac` (or any other installed shell directory) and link
`$XDG_DATA_HOME/lerp/qml/UI -> $XDG_CONFIG_HOME/quickshell/Lerp/ui`. `lerp-start` puts
`$XDG_DATA_HOME/lerp/qml` on `QML_IMPORT_PATH` so every shell imports `LerpCore`, `SettingsCore`,
and `UI` from one shared module root.

## Compositor build (hyprlerp)

A Lerp session can run on `hyprlerp`, a pinned Hyprland fork (`compositor/`,
honest window state). Stock Hyprland marks every toplevel maximized and
tiled and forces server-side decorations. The fork sends true `xdg_toplevel` states, honours each
client's decoration choice (no compositor chrome on client-decorated windows), and draws one
uniform Lerp frame around those windows (always: there is no option for the app's native frame).
Interactive resize waits for the client's ack and commit. The Lerp build of
the window plugin (`LERP_NATIVE`) drops the stock-only workarounds. The stock session stays as fallback.

## Variants

Lerp is **one core with two presentation variants**:

- `lerp` — the default, lighter GTK/GNOME-adjacent language;
- `classic` — the macOS-inspired language, on the same core.

Shared: compositor config, window plugin, services, settings store/schema, IPC, plugin host, lock
process, installer and tests. Variant-owned: tokens, surface composition, window chrome, assets and
fresh-profile defaults.

`appearance.variant` and `services/Variant.qml` exist, with `classic` as the interim default. The
shell still builds fixed bar and Dock components, and the Lerp pack reuses Classic presentation
until its GTK design lands. Do not fork services or settings to finish the split.

Lerp and LerpLock are **separate Quickshell configs**: a Lerp crash cannot take the lock
screen with it. LerpLock exits after unlock and a fresh process handles the next lock (a
`WlSessionLock` is single-use in practice). `lock-via-ipc.sh` starts `lock-watchdog.sh`, which
keeps a sentinel in `$XDG_RUNTIME_DIR/lerp-lock/locked`: a clean unlock removes it, a crash leaves it,
and the watchdog starts a fresh locker (up to five restarts). It is a launcher, not a second lock.

## Settings application

Settings is a **separate Quickshell application** (`config/quickshell/LerpSettings/`,
`//@ pragma AppId org.lerp.Settings`):

- `applications/org.lerp.Settings.desktop` — `Exec=lerp-settings`, `StartupWMClass=org.lerp.Settings`;
- `bin/lerp-settings` — raises (`--pane <id>`) or toggles a running instance, or starts it;
- pages live in `LerpSettings/settings/pages/`. The app reads a watched, read-only C++
  `SettingsStore` and queues writes through the shell's `config` IPC. The shell writes `config.json`.

The menu bar, Dock menus, desktop menu and `qs -c Lerp ipc call settings open` all open it. The
app owns the only page tree; the shell keeps `settings/schema/` for the C++ store. Audio comes from
PipeWire; Wi-Fi, Bluetooth, displays and brightness use the shell's IPC bridge. Appearance changes go
to `appearance set`, which writes the store and applies the GTK colour scheme. The Dock preview in
Settings uses the same resolved Light or Dark value as the live Dock. Plugin settings use a shell-owned
store per plugin.

## Runtime paths (XDG)

Two repository-owned path layers keep installer and runtime consistent:

- `config/hypr/lerp-paths.lua` — `config`, `data`, `state`, `cache` and `bin` roots for
  `hyprland.lua`, `lerp.lua` and the Hyprland helpers;
- `config/quickshell/Lerp/services/Paths.qml` — the same roots for every shell surface.

They honour `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `XDG_STATE_HOME`, `XDG_CACHE_HOME` and
`XDG_BIN_HOME`; the installer uses the same roots. LerpLock has its own `configHome` and `dataHome`
in `shell.qml`/`LockScreen.qml`. A `~/.config` in a comment is not proof of use; check `Paths.qml`
or `lerp-paths.lua`. Helpers use `${XDG_BIN_HOME:-~/.local/bin}` for restart paths; the default
layout is the best tested.

## Quickshell surfaces

`shell.qml` is composition only: it wires `services/ShellState.qml` to the long-lived surfaces and
mounts IPC adapters.

| Surface | File | Role |
| --- | --- | --- |
| Menu bar + popovers | `Bar.qml`, `components/BarWindow.qml` | Menus, Control Centre, Spotlight, notifications, OSD, wallpaper picker, Alt+Tab switcher, screenshots, recording. |
| Dock + settings | `Dock.qml`, `components/DockWindow.qml` | Dock, magnification, previews, indicators, wheel to cycle an app's windows, trash; per-display `DockViewMetrics.qml`. |
| Desktop | `Desktop.qml` | Desktop icons, selection, context menu, layout. |
| Polkit | `ui/PolkitApp.qml` | PolicyKit authentication agent surface. |

Shared primitives live in `ui/` (the **UI** QML module); the design contract is
`config/quickshell/Lerp/docs/UI-KIT.md`.

### Geometry, state and glass

- `settings-core/` (C++ QML plugin `SettingsCore`) is the only writer of the main settings file:
  schema v4, validation, migration, atomic debounced `QSaveFile`, per-monitor overlays.
  `services/Settings.qml` is a QML facade with no file I/O.
- `services/GlassPolicy.qml` derives the `Theme.glass*` values from `Settings.glass` and decides
  whether glass is on (mode not `none`, shader ready, not Game Mode). Theme binds only to it.
- `conf.d/50-look-and-feel.lua` owns compositor shadows, blur and curves so window chrome matches
  shell popups; the shell's glass draws its own shadow in-shader.
- `services/ShellState.qml` owns capture admission, geometry refresh and wallpaper lookup; a
  malformed geometry response keeps the last valid snapshot. The Dock owns its event-driven
  smart-hide query separately. `services/PluginControlIpc.qml` and
  `services/SurfaceIpc.qml` own shell-level IPC.
- `services/Surfaces.qml` is the window router: surfaces call `Surfaces.openAbout()`,
  `openSettings()`, `openFiles()`, `chooseFolder()` or `chooseFiles()`; `shell.qml` owns the handlers.
- `ui/SafeCapture.qml`, `ui/GlassCapture.qml` and `ui/CaptureGate.js` gate live capture: only windows
  behind visible glass stream, streams are capped, and a failed capture pauses them. This is the
  **live glass capture budget**.

Glass pipeline: a `ShaderEffect` samples the backdrop (through `ShaderEffectSource` or live
capture); `liquidglass.frag` refracts and blurs, with `dockglass` and `dust` in support.
`.qsb` files compile with Qt's `qsb` on first
use to `$XDG_CONFIG_HOME/lerp/liquidglass.frag.qsb` (the Dock's under `$XDG_CONFIG_HOME/lerp/dock/`);
LerpLock ships prebuilt `.qsb` so it can lock immediately. The `lite` profile resolves glass to Frost,
disables live previews, desktop icons and icon effects, and restarts the shell.

The fork draws Liquid in the compositor: an alpha-shaped layer rule (`liquid = true`).
It derives a cached mask/SDF from each layer's own alpha, so the shape comes from the surface,
not from QML geometry re-sent to it; `decoration.lerp_liquid:*` carries the global material
parameters, which `GlassPolicy.applyLerpLiquid()` pushes over the Hyprland socket (only keys the
compositor knows: an unknown key fails the whole `hl.config` call). With `nativeLiquid` the shell
paints a tint-only pane and the compositor supplies the refraction. The compositor-side Liquid Glass
tests live in `hyprlerp` (`tests/render/LiquidMaskSDF.cpp`, `tests/render/BlurDamage.cpp`,
`tests/render/ShaderCompile.cpp`, and `hyprtester`'s `liquidLayerRuleAndMaskCache`), and the shell
renders `liquidglass.frag` over `tests/fixtures/liquid-backdrop.png` through
`lerp-dev ui-visual --backend opengl`. The shell's own capture and shader
path stays only for a compositor without `decoration:lerp_liquid`; Frost never uses it. The dock hover label and menu bubble use the solid skin because their pointer tail is not a
rounded rectangle. `lerp-bar` waits for the `lerp-bar-strip` split.

The nested compositor still cannot screenshot on NVIDIA hardware, so the finish is checked by
the offscreen goldens.

Frost uses Hyprland's native layer blur on `lerp-bar`, `lerp-dock`, `lerp-spotlight`,
`lerp-osd`, `lerp-switcher` and `lerp-wallpaper`: the compositor blurs wherever the layer's
painted alpha is above the rule's `ignore_alpha`, so rounded corners, scale and slide
animations and many popovers are covered without any geometry from the client. Frost panes
paint the shared glass opacity (0.42 dark / 0.231 light; the macOS-style Control Center
floors at 0.15 tint = 0.15 / 0.0825), so the blur is visible through every pane. A client
`ext-background-effect-v1` object overrides layer rules in this fork, so the shell creates
none; the old region path and `components/ItemRegion.qml` are gone.

`lerp-bar-bg` and `lerp-screenshot` only get `no_anim`; `lerp-bar-bg` is deliberately
not blurred, because its tint fades to zero and blur would leave a hard edge. Rules:
`config/hypr/hyprland.lua`.

## Plugin host

A manifest-driven, in-process plugin platform (`services/Plugin*.qml`, `plugins/`). There are
**10 built-in plugins** and **14 manifest kinds**; 13 kinds have hosts, and `bar` is reserved. Verify with:

```sh
ls ../core/qml/LerpCore/plugins/builtin           # 10 plugins + index.json
sed -n '8,23p' ../core/qml/LerpCore/plugins/Manifest.js  # KIND_ENTRY_POINT
```

- discovery: `$XDG_CONFIG_HOME/lerp/plugins/*` and `plugins/builtin/*`; validation in
  `plugins/Manifest.js` and the CLI;
- hosted kinds: `bar-widget`, `panel`, `overlay`, `menu`, `service`, `dock-item`, `desktop-widget`,
  `control-tile`, `search-provider`, `settings-page`, `command`, `ipc`, `theme`;
- per-plugin settings: `$XDG_CONFIG_HOME/lerp/plugins/<id>/config.json`;
- `services/PluginControlIpc.qml` owns the `plugins` IPC target (list/reload/enable/disable/place/
  openpanel/openoverlay/openmenu/services/themes/call);
- capability-scoped `ctx` and a trust model (`docs/TRUST.md`). Capabilities are review aids, **not a sandbox**;
- CLI: `lerp-plugin list|enable|disable|reload|validate|add|remove|clone|update|doctor`
  (`config/quickshell/Lerp/bin/lerp-plugin`, a wrapper around `lerp-dev plugin`);
- 25 first-party IPC targets across `services/*Ipc.qml`, the bar, Dock, widgets and app surfaces
  (verify by listing unique `target:` values in shell QML).

The host owns windows, surfaces and lifetimes; plugins own content through `ctx`. See
`config/quickshell/Lerp/docs/PLUGINS.md`.

### Built-in utility plugins

First-party plugins and helpers:

- `lerp.window-tools` → `lerp-window` (pop, minimize, restore, tiled fullscreen, transparency);
- `lerp.appearance-tools` → `lerp-appearance` (blur, shadows, gaps, corners, motion, aspect);
- `lerp.monitor-tools` → `lerp-monitor`; `lerp.workspace-tools` → `lerp-workspace`
  (`dwindle`/`scrolling`); `lerp.keybind-cheatsheet` → `lerp-keybinds`;
  `lerp.share-tools` → `lerp-share`.

These are **live-session** helpers (`hl.config`, `hl.monitor`, `hl.workspace_rule`, Lua dispatchers)
and do not write the Hyprland config. They resolve from `$LERP_BIN`, the shell's `bin/`,
`${XDG_BIN_HOME:-$HOME/.local/bin}`, `/usr/bin` or `/usr/local/bin`.

## Hyprland layers

`hyprland.lua` is the entry point:

1. `require(... conf.d/*.lua)` loads the numbered modules: `00-monitors`; `30-environment`;
   `50-look-and-feel` (gaps, rounding 22, `border_size = 1`, blur 8/3, animations, VFR,
   `misc.disable_autoreload = true`); `60-input` (`us,ara`, Alt+Shift, flat pointer, touchpad,
   gestures); `70-binds`; `80-window-rules` (`float-by-default`, XWayland drag fix, `hyprland-run`
   placement); `85-accessibility`; `85-nvim-help` (floating help popup).
2. On **Hyprland 0.57+**, a `hyprland.start` hook runs `build-hyprdecor --if-stale`: rebuild when
   the stamp differs, load `hyprdecor.so` when missing, then `hyprdecor-apply` re-applies options
   after the asynchronous load. On 0.55/0.56 no compositor-side plugin loads. `HYPRDECOR_DISABLE=1`
   or `$XDG_STATE_HOME/hyprdecor-disabled` skips it for recovery.
3. Requires `lerp.lua`: autostart, Lerp's GlobalShortcut keybinds, hardware keys, LerpLock bind.
4. Applies machine settings: locale, title-bar state, focus-on-activate, cursor warps, layer rules.
5. Keeps autoreload disabled: a reload replaces output capture sources, so use `lerp-reload`.

### Global shortcuts

Lerp's own keys use `hl.dsp.global("lerp:<name>")`; the shell registers those names with
`Quickshell.Hyprland.GlobalShortcut` (appid `lerp`) and handles the action in-process, so Alt+Tab,
Spotlight, screenshots and hardware keys start no `qs` process. Media keys drive MPRIS directly.

Third-party apps can also register names through the XDG GlobalShortcuts portal. Hyprland grants
the name but assigns no key; bind them in `conf.d/99-local.lua` or the `Lerp user block` under
their own appid (never `lerp:`). `hyprctl globalshortcuts` lists registered names. See
[keybinds](keybinds.md#global-shortcuts-from-apps).

### Reload guard

`hyprctl reload` recreates output capture sources; a live screencopy surface (glass, window previews)
can then get an invalid output and kill the Wayland connection. Therefore:

- `misc.disable_autoreload = true` in `50-look-and-feel.lua`;
- `lerp-reload` stops `Lerp`, runs `hyprctl reload config-only` (or `--full`), then starts it
  again. A failed reload still attempts the restart and returns an error. `--dry-run` shows the plan;
- `hypr-titlebars` re-applies through `hyprdecor-apply` and falls back to `lerp-reload`. With no
  wrapper it refuses; it never runs a bare `hyprctl reload`;
- applications are untouched; `lerp-start` waits for the Wayland socket and errors rather than loops.

### Window rules and the plugin contract

`Placement` finds `float-by-default` by name and excludes any window that another user rule speaks for
(`float`, `tile`, `size`, `move`, `center`, `fullscreen`, `maximize`). Windows open floating at their
remembered size, or tiled if last left that way. Dialogs, fixed-size windows and fullscreen requests stay Hyprland's.

Title bars are compositor decorations:

- floating: above the window, reserving space; tiled/fullscreen: reserves nothing, revealed at the top edge;
- buttons: close, minimize, zoom, floating/tiled; the bar samples the app's top colour;
- `plugin:hyprdecor:bars` toggles them; `plugin:hyprdecor:always` keeps tiled bars out;
- `appearance.trafficLights` (`liquid` | `flat`) is passed as `plugin:hyprdecor:buttons_style`;
- `Super + Shift + W` runs `hypr-titlebars` (persists state; fallback `lerp-reload`).

The plugin also implements:

- **genie** minimize/restore toward the Dock target (`DockTargets`); **zoom**
  for more than one floating-maximized window per workspace;
- **client maximize**: a CSD app's own title-bar double-click runs the same zoom toggle as the bar.
  Requests within 1 s of a window opening are ignored; fullscreen requests stay Hyprland's. Hyprland
  advertises `maximized` permanently, so a GTK client always sends unset on double-click: every request
  therefore toggles the zoom (stock build);
- **workspace mode** (`Super + T`) to tile/float a whole workspace;
- **stacking**: native Hyprland order is used; the old custom order is disabled because drawing and
  hit-testing could disagree.

Under `LERP_NATIVE` (`hyprlerp`) the plugin does not build Placement, Zoom, Stacking or ClientState.
Minimize, per-window maximize and placement come from the fork's floating behaviour and `hl.dsp.window.minimize`.
Minimize is orthogonal to a floating maximize: the window comes back maximized. Fullscreen and tiled maximize are
still left on minimize, so those windows come back as plain windows.
Placement is `general:floating_placement`: "center" by default, "smart" when Settings → Desktop & Dock → Center new
windows is off, set by Bar on hyprlerp only. Per-app remembered floating sizes are stored by hyprlerp under
`${XDG_STATE_HOME:-~/.local/state}/hyprlerp/floating-sizes/` (without migrating legacy `.../lerp/floating-sizes/`).
Minimize animates natively toward the Dock icon; Genie runs
on hyprlerp too, taking over that visual through the minimize hook when window motion is on.

## Idle policy

`services/Idle.qml` owns session idle, so Hypridle is not needed for auto-lock or blanking. Three
`Quickshell.Wayland.IdleMonitor` instances read `bar.idleLockMinutes`, `bar.idleBlankMinutes` and
`bar.idleSuspendMinutes` (0 disables). Lock calls LerpLock; blank uses the Hyprland Lua DPMS dispatcher
and restores on input; suspend locks first, then `systemctl suspend`. All timers respect Wayland idle
inhibitors. `hypridle` stays optional for `before_sleep_cmd`.

## Theme engine

`bin/lerp-theme` renders one palette into app files: definitions in `config/themes/*.json`,
templates in `config/themes/templates/`, a fixed allowlist of app targets under `$XDG_CONFIG_HOME`
(GTK 3/4, kitty, foot, alacritty, btop, qt6ct), `$XDG_CONFIG_HOME/lerp/theme/`, and
`$XDG_STATE_HOME/lerp/theme.json`. Shell accent updates go through the `config` IPC. It writes files,
not live app state, and never executes theme files.

## Config migrations

`SettingsStore` (`core/settings-core`) folds legacy config keys on load, validates values
against the embedded schema, and writes `_version` 4 atomically via `QSaveFile`.

## Startup sequence

```text
Hyprland starts
  -> hyprland.lua: conf.d modules
  -> hyprland.start (0.57+): build-hyprdecor --if-stale
  -> lerp.lua: on hyprland.start
       lerp-scale-fix, awww-daemon, fcitx5 -d (if present),
       LerpLock enable-sleep-lock.sh, lerp-start
         -> wait for WAYLAND_DISPLAY socket
         -> merge auto-env, then ~/.config/lerp/env
         -> qs -c Lerp (supervised)
  -> Super+Space: qs ipc call spotlight toggle
```

`lerp-start` restarts the shell after a crash. After repeated fast crashes it tries OpenGL, then
the basic render loop, then software rendering, and remembers the working setting in
`$XDG_STATE_HOME/lerp/auto-env`.

## Data locations

This table is the configuration-ownership reference.

| Path | Owner / contents |
| --- | --- |
| `$XDG_CONFIG_HOME/quickshell/Lerp` | Active shell symlink (default `-> Mac`, managed by `lerp-shell-select`). |
| `$XDG_CONFIG_HOME/quickshell/Mac` | Installed Classic shell presentation (`mac`). |
| `$XDG_CONFIG_HOME/quickshell/LerpSettings` | Standalone Settings application (`mac`). |
| `$XDG_CONFIG_HOME/quickshell/LerpLock` | Lock-screen config (`mac`). |
| `$XDG_CONFIG_HOME/hypr/` | Installer-owned entry files plus the user block / `conf.d/99-local.lua`. |
| `$XDG_CONFIG_HOME/hypr-lerp/scripts` | Wallpaper, Game Mode and sound helpers called by the shell. |
| `$XDG_CONFIG_HOME/lerp/config.json` | Main settings: `appearance`, `glass`, `bar`, `dock`, `widgets`, `tokens`, `plugins`, `titlebars`. |
| `$XDG_CONFIG_HOME/lerp/env` | User environment overrides. |
| `$XDG_CONFIG_HOME/lerp/plugins/<id>/config.json` | Per-plugin settings. |
| `$XDG_CONFIG_HOME/lerp/monitors/<screen>/config.json` | Per-monitor sparse `SettingsStore` overlays. |
| `$XDG_CONFIG_HOME/lerp/dock/pinned.json` | Dock pins (separate store). |
| `$XDG_CONFIG_HOME/lerp/desktop.json`, `photos.json`, `clock.json`, `displays.json`, `desktop-colors.json`, `desktop-glyphs.json`, `components.json`, `titlebars-hidden`, `titlebars-forced` | Individual surface stores (known split). |
| `$XDG_CONFIG_HOME/lerp/widgets/` | Widget notes, reminders and copied images (user data). |
| `$XDG_CONFIG_HOME/lerp/lock/sp_dc` | Optional Spotify cookie for lock-screen Canvas (secret; mode 600). |
| `$XDG_CONFIG_HOME/lerp/lock/settings.json` | Lock-screen media slot. |
| `$XDG_CACHE_HOME/lerp/` (with `bar/`, `lock/`) | Clipboard images, lyrics/Canvas cache, notifications and glass cache (disposable). |
| `$XDG_STATE_HOME/lerp/` | Logs, scale-fix log, crash fallbacks. |
| `$XDG_STATE_HOME/hyprdecor/` | Per-app placement memory. |
| `$XDG_STATE_HOME/hypr-titlebars` | Title-bar on/off state. |
| `$XDG_STATE_HOME/lerp/backups/` | Installer backups. |
| `$XDG_DATA_HOME/hyprdecor/hyprdecor.so`, `built-for` | Built plugin + stamp. |
| `$XDG_DATA_HOME/lerp/qml/LerpCore/` | Shared `LerpCore` QML services, schema, migrations and built-in plugins (`core`). |
| `$XDG_DATA_HOME/lerp/qml/SettingsCore/` | C++ settings QML module (plus `LerpFiles`, `LerpPlugins`, `LerpSystem`, built from `core/settings-core`). |
| `$XDG_DATA_HOME/lerp/qml/UI` | Symlink to `$XDG_CONFIG_HOME/quickshell/Lerp/ui`. |
| `$XDG_DATA_HOME/lerp/licenses/` | Installed third-party notices and license texts. |
| `$XDG_DATA_HOME/lerp/` | Installed plugin source (this repo). |

## Invariants

- Timers ≤200 ms must be gated with `running:` (CI-enforced in the shell tree).
- Glass/logic invariants live in comments at the code that depends on them.
- `SettingsStore` (C++) is the only runtime writer of `config.json`; use `lerp-config` (IPC) or
  the settings UI. `lerp-plugin` and `lerp-profile` must not add a direct writer. Side stores stay separate.
- The shell never owns the session lock; LerpLock does, in a separate process.
- The window plugin never overrides a user rule.
- Machine-specific values stay in `conf.d/99-local.lua` or the preserved `Lerp user block` in `hyprland.lua`.
- No bare `hyprctl reload` while the shell runs; use `lerp-reload` or the live plugin apply path.

## More

- `config/quickshell/Lerp/docs/SAFE-MODE.md` (recovery), `SHORTCUTS.md` (portal names, shortcut manager),
  `SETTINGS.md`, `PLUGINS.md`, `UI-KIT.md`, `TRUST.md`.
