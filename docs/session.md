# Session, login manager and first login

This page covers getting **into** a Lerp session: the Wayland session entries, greetd/tuigreet,
SDDM and what to check after login. It does not claim a distro package or a supported release
channel. Installing is in [`install.md`](install.md); per-user services are in
`lerp-bootstrap` and [`install.md`](install.md).

## The session entry

[`applications/lerp-session.desktop`](../applications/lerp-session.desktop):

```ini
[Desktop Entry]
Type=Application
Name=Lerp
Exec=sh -c 'if command -v uwsm >/dev/null 2>&1; then uwsm start -e -D Hyprland hyprland.desktop || exec Hyprland; exit 0; fi; exec Hyprland'
TryExec=Hyprland
DesktopNames=Hyprland
```

- Named Lerp; `DesktopNames=Hyprland`, so portals and `XDG_CURRENT_DESKTOP` see Hyprland.
- UWSM first when it is in `PATH` (`uwsm start`, a systemd user session); otherwise plain `Hyprland`.
- The `Exec` value uses single quotes because GDM wraps `Exec` in `"%s"` when calling
  `gdm-wayland-session`, so inner double quotes break argument parsing.
- The launcher is inlined because login managers start with a minimal `PATH`. For a TTY, a
  nested compositor or a hand-written entry, use [`bin/lerp-session`](../bin/lerp-session)
  (`--dry-run` prints the command). Neither the entry nor the helper runs `sudo` or starts the
  shell; `lerp-start` is started by Hyprland autostart.
- `TryExec=Hyprland` hides the entry when Hyprland is not in the greeter's `PATH`.

## Lerp session

[`compositor/install-session.sh`](../compositor/install-session.sh) adds a second entry,
**Lerp (hyprlerp)**, next to the stock session:

- It copies [`compositor/hyprlerp-session`](../compositor/hyprlerp-session) to
  `$XDG_BIN_HOME` (default `~/.local/bin`) and `/usr/local/bin/hyprlerp-session`.
- It writes `/usr/share/wayland-sessions/hyprlerp.desktop` with `Exec` pointing at
  `/usr/local/bin/hyprlerp-session`. That directory is root-owned, so this step runs
  `sudo install` and asks for a password.
- The launcher starts the pinned `hyprlerp` build in `$HYPRLERP_PREFIX` (default
  `$XDG_DATA_HOME/lerp/hyprlerp`) via `start-hyprland`, after building it with
  [`compositor/build.sh`](../compositor/build.sh). If the build is missing, it starts the system
  Hyprland through `/usr/bin/start-hyprland`.

Choose **Lerp (hyprlerp)** from the greeter's session menu. The stock **Hyprland** entry is
unchanged and is the way back. Remove the entry with
`sudo rm /usr/share/wayland-sessions/hyprlerp.desktop`; the launcher stays in `$XDG_BIN_HOME`.
`hyprlerp` stores per-app remembered floating sizes under
`${XDG_STATE_HOME:-~/.local/state}/hyprlerp/floating-sizes/` (old `.../lerp/floating-sizes/`
entries are not migrated; sizes are re-learned on first use).

## Where the entry is installed

- `$XDG_DATA_HOME/wayland-sessions/lerp-session.desktop`: written by `./install.sh`; read by
  session managers that look in user data.
- `/usr/share/wayland-sessions/lerp-session.desktop`: needed by system greeters (greetd,
  SDDM). Copy it as root; no script does this:

  ```sh
  sudo install -Dm644 applications/lerp-session.desktop \
    /usr/share/wayland-sessions/lerp-session.desktop
  ```

Verify the installer mapping with `./install.sh --dry-run --skip-deps | grep -i wayland-sessions`.
`desktop-file-validate` reports `DesktopNames` as an unknown key; that is expected.

## Lerp Greeter (`greetd`, recommended)

Lerp's native Wayland display manager splits cleanly into a presentation-agnostic backend in the
sibling [`greeter`](https://github.com/thelerp/greeter) repository (`../greeter`, providing the
`LerpGreeterBackend` QML module) and swappable visual frontends (currently the macOS look in
`../mac/config/quickshell/LerpGreeter`).

Preview inside your current desktop without touching `/etc/greetd`:

```sh
QML_IMPORT_PATH=../greeter/qml LERP_GREETER_DEBUG=1 LERP_GREETER_PREVIEW=1 \
  qs -p ../mac/config/quickshell/LerpGreeter
```

Install system-wide (opt-in root step; backs up `/etc/greetd/config.toml`, auto-selects `../mac/config/quickshell/LerpGreeter` or accepts `--theme DIR`):

```sh
cd ../greeter
./scripts/install.sh --dry-run
./scripts/install.sh              # or --seamless for LUKS auto-login + greeter on logout
```

To mirror your wallpaper, avatar, dark mode, and monitor/keyboard overrides for the unprivileged
`greeter` user, run `lerp-greeter-sync` (or `lerp-greeter-sync --system`).

## greetd + tuigreet (manual, root)

Install greetd and tuigreet with your package manager, then start from
[`config/session/greetd-tuigreet.toml`](../config/session/greetd-tuigreet.toml):

```toml
[terminal]
vt = 1

[default_session]
command = "tuigreet --time --remember --remember-session --sessions /usr/share/wayland-sessions"
user = "greeter"
```

1. Copy the session entry to `/usr/share/wayland-sessions/` (above).
2. Copy and adjust the example to `/etc/greetd/config.toml`.
3. Make sure the `greeter` user exists and can start the compositor.
4. Disable other display managers on this seat and enable `greetd.service`.

This repository does not enable or configure greetd, and `bin/lerp-bootstrap` never touches it.

## SDDM (manual, root)

SDDM reads `[Wayland] SessionDir`. Install
[`config/session/sddm-wayland.conf`](../config/session/sddm-wayland.conf) as
`/etc/sddm.conf.d/10-lerp-wayland.conf`:

```ini
[General]
DisplayServer=wayland

[Wayland]
SessionDir=/usr/share/wayland-sessions
```

Check `man sddm.conf` for your version. The Wayland greeter needs Qt Wayland, and the session file
must be under `/usr/share/wayland-sessions`.

## Starting without a greeter

On a TTY, start `Hyprland` (autostart brings up Lerp) or run `bin/lerp-session`. Do not
use `lerp-start` as a session entry: it starts the shell, not the compositor.

## First login

`bin/lerp-setup` runs the first-run steps; see `lerp-bootstrap` and [`install.md`](install.md).

After login:

```sh
echo "$XDG_CURRENT_DESKTOP"                 # Hyprland
echo "$XDG_SESSION_TYPE"                    # wayland
qs -c Lerp ipc call bar toggle          # shell answers IPC
bin/lerp-rice doctor
```

Logs: `$XDG_STATE_HOME/lerp/Lerp.log`.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Entry not listed | The greeter reads `/usr/share/wayland-sessions`; a user-only copy is invisible there. |
| Login returns to the greeter | `journalctl -b -u greetd` (or your display manager); run `bin/lerp-session` from a TTY. |
| Logged in, no bar or Dock | `bin/lerp-start` output and `Lerp.log`; see UI in [`install.md`](install.md). |
| UWSM installed, session fails | Test `uwsm start -e -D Hyprland hyprland.desktop` from a TTY; if the entry is missing, use `Exec=Hyprland` in a local copy. |
| Portals fail or apps are blurry | `bin/lerp-bootstrap --check`, then log in again; portals need a new session after install. |
| Worked before a Hyprland update | Run `~/.local/bin/build-hyprdecor`, or log out and back in. |
| Lerp session fails | The build may be missing or have a stale shared library under `$HYPRLERP_PREFIX`; the launcher falls back to the system Hyprland (re-run `compositor/build.sh` to relink). |

## Related

[`release.md`](release.md) · [`install.md`](install.md) · [`architecture.md`](architecture.md)
