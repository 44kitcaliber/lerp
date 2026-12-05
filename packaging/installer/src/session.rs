use crate::distro::{find_cmd_in_path, PrivilegeElevator};
use crate::fs_ops::{atomic_write_file, install_elevated_file, run_elevated_cmd};
use crate::ledger::{ConfigMode, InstalledFile};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

pub const GSR_KMS_SERVER_PATH: &str = "/usr/bin/gsr-kms-server";

pub fn install_pam_config(
    etc_pam_dir: &Path,
    pam_auth_include: &str,
    elevator: &PrivilegeElevator,
) -> Result<InstalledFile, String> {
    let content = format!(
        "#%PAM-1.0\n# Lerp lockscreen PAM configuration (managed by lerp-up)\nauth        include     {pam_auth_include}\n"
    );
    install_elevated_file(
        &etc_pam_dir.join("lerp-lock"),
        content.as_bytes(),
        0o644,
        elevator,
    )
}

pub fn render_session_script(prefix: &Path, config_mode: ConfigMode) -> String {
    let prefix_str = prefix.display();
    let launch_block = if config_mode == ConfigMode::Isolated {
        r#"export LERP_HYPR_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/lerp/hypr"
if [ -x "$prefix/bin/start-hyprland" ]; then
    if [ -f "$LERP_HYPR_CONFIG_DIR/hyprland.lua" ]; then
        exec "$prefix/bin/start-hyprland" --no-nixgl --path "$prefix/bin/Hyprland" -- -c "$LERP_HYPR_CONFIG_DIR/hyprland.lua" "$@"
    fi
    exec "$prefix/bin/start-hyprland" --no-nixgl --path "$prefix/bin/Hyprland" "$@"
elif [ -f "$LERP_HYPR_CONFIG_DIR/hyprland.lua" ]; then
    exec "$prefix/bin/Hyprland" -c "$LERP_HYPR_CONFIG_DIR/hyprland.lua" "$@"
else
    exec "$prefix/bin/Hyprland" "$@"
fi"#
    } else {
        r#"# merge mode uses standard ~/.config/hypr/hyprland.lua
if [ -x "$prefix/bin/start-hyprland" ]; then
    exec "$prefix/bin/start-hyprland" --no-nixgl --path "$prefix/bin/Hyprland" "$@"
fi
exec "$prefix/bin/Hyprland" "$@""#
    };

    format!(
        r#"#!/bin/sh
# Lerp Wayland session launcher (managed by lerp-up)
set -eu

prefix="${{HYPRLERP_PREFIX:-{prefix_str}/current}}"
if [ ! -x "$prefix/bin/Hyprland" ]; then
    echo "hyprlerp-session: missing runtime at $prefix, falling back to /usr/bin/start-hyprland" >&2
    exec /usr/bin/start-hyprland "$@"
fi

if command -v ldd >/dev/null 2>&1 && env -u LD_LIBRARY_PATH ldd "$prefix/bin/Hyprland" 2>/dev/null | grep -q 'not found'; then
    echo "hyprlerp-session: $prefix/bin/Hyprland has unresolved libraries, falling back to /usr/bin/start-hyprland" >&2
    exec /usr/bin/start-hyprland "$@"
fi

export LERP_COMPOSITOR=hyprlerp
export PATH="$prefix/bin:$HOME/.local/bin:$PATH"
export XDG_DATA_DIRS="$prefix/share:${{XDG_DATA_DIRS:-/usr/local/share:/usr/share}}"
export QML_IMPORT_PATH="${{XDG_DATA_HOME:-$HOME/.local/share}}/lerp/qml:$prefix/qml${{QML_IMPORT_PATH:+:$QML_IMPORT_PATH}}"
export XDG_SESSION_TYPE=wayland
export XDG_CURRENT_DESKTOP=Hyprland
export XDG_SESSION_DESKTOP=Hyprland
export QT_QPA_PLATFORM=wayland

# Fall back to C.UTF-8 if the active locale is missing or non-UTF-8.
if command -v locale >/dev/null 2>&1; then
    _lerp_loc_err=$(locale charmap 2>&1 >/dev/null || true)
    _lerp_charmap=$(locale charmap 2>/dev/null || true)
    case "$_lerp_charmap" in
        UTF-8|utf8|UTF8)
            if [ -n "$_lerp_loc_err" ]; then
                export LC_ALL=C.UTF-8 LANG=C.UTF-8
            fi
            ;;
        *)
            export LC_ALL=C.UTF-8 LANG=C.UTF-8
            ;;
    esac
fi

if [ -z "${{XCURSOR_THEME:-}}" ] && {{ [ -d "${{XDG_DATA_HOME:-$HOME/.local/share}}/icons/MacOS-Like-Dark" ] || [ -d "$HOME/.local/share/icons/MacOS-Like-Dark" ] || [ -d "/usr/share/icons/MacOS-Like-Dark" ]; }}; then
    export XCURSOR_THEME=MacOS-Like-Dark
    export HYPRCURSOR_THEME=MacOS-Like-Dark
    export QS_ICON_THEME=MacOS-Like-Dark
    export XCURSOR_SIZE=24
    export HYPRCURSOR_SIZE=24
fi

if [ -d /sys/module/nvidia_drm ] || [ -e /dev/nvidia0 ]; then
    export GBM_BACKEND=nvidia-drm
    export __GLX_VENDOR_LIBRARY_NAME=nvidia
    export LIBVA_DRIVER_NAME=nvidia
    export NVD_BACKEND=direct
fi

{launch_block}
"#
    )
}

pub fn install_session_script(
    sys_bin_dir: &Path,
    prefix: &Path,
    config_mode: ConfigMode,
    elevator: &PrivilegeElevator,
) -> Result<InstalledFile, String> {
    let script = render_session_script(prefix, config_mode);
    install_elevated_file(
        &sys_bin_dir.join("hyprlerp-session"),
        script.as_bytes(),
        0o755,
        elevator,
    )
}

pub fn install_user_portal_wiring(
    prefix: &Path,
    config_home: &Path,
    data_home: &Path,
) -> Result<Vec<PathBuf>, String> {
    let mut created = Vec::new();
    let xdph_exec = prefix.join("current/libexec/xdg-desktop-portal-hyprland");

    let dbus_service_path =
        data_home.join("dbus-1/services/org.freedesktop.impl.portal.desktop.hyprland.service");
    let dbus_service_content = format!(
        "[D-BUS Service]\nName=org.freedesktop.impl.portal.desktop.hyprland\nExec={}\nSystemdService=xdg-desktop-portal-hyprland.service\n",
        xdph_exec.display()
    );
    atomic_write_file(&dbus_service_path, dbus_service_content.as_bytes(), Some(0o644))?;
    created.push(dbus_service_path);

    let systemd_service_path =
        config_home.join("systemd/user/xdg-desktop-portal-hyprland.service");
    let systemd_service_content = format!(
        "[Unit]\nDescription=Portal service (Hyprland implementation)\nPartOf=graphical-session.target\nAfter=graphical-session.target\nConditionEnvironment=WAYLAND_DISPLAY\n\n[Service]\nType=dbus\nBusName=org.freedesktop.impl.portal.desktop.hyprland\nExecStart={}\nRestart=on-failure\nSlice=session.slice\n",
        xdph_exec.display()
    );
    atomic_write_file(
        &systemd_service_path,
        systemd_service_content.as_bytes(),
        Some(0o644),
    )?;
    created.push(systemd_service_path);

    let portal_src = prefix.join("current/share/xdg-desktop-portal/portals/hyprland.portal");
    if portal_src.is_file() {
        let portal_dest = data_home.join("xdg-desktop-portal/portals/hyprland.portal");
        let bytes = fs::read(&portal_src)
            .map_err(|e| format!("failed to read {}: {e}", portal_src.display()))?;
        atomic_write_file(&portal_dest, &bytes, Some(0o644))?;
        created.push(portal_dest);
    }

    let portals_conf_path = config_home.join("xdg-desktop-portal/hyprland-portals.conf");
    if fs::symlink_metadata(&portals_conf_path).is_err() {
        let portals_conf_content = "[preferred]\ndefault=hyprland;gtk\norg.freedesktop.impl.portal.ScreenCast=hyprland\norg.freedesktop.impl.portal.Screenshot=hyprland\n";
        atomic_write_file(
            &portals_conf_path,
            portals_conf_content.as_bytes(),
            Some(0o644),
        )?;
        created.push(portals_conf_path);
    }

    Ok(created)
}

pub fn install_wayland_desktop_entry(
    sys_sessions_dir: &Path,
    session_exec: &Path,
    elevator: &PrivilegeElevator,
) -> Result<InstalledFile, String> {
    let content = format!(
        "[Desktop Entry]\nName=Lerp\nComment=Lerp desktop session (hyprlerp)\nExec={}\nType=Application\nDesktopNames=Hyprland\n",
        session_exec.display()
    );
    install_elevated_file(
        &sys_sessions_dir.join("hyprlerp.desktop"),
        content.as_bytes(),
        0o644,
        elevator,
    )
}

pub fn run_restorecon(files: &[InstalledFile], elevator: &PrivilegeElevator) {
    if find_cmd_in_path("restorecon").is_none() {
        return;
    }
    let mut args = vec!["-F"];
    let strs: Vec<String> = files
        .iter()
        .map(|f| f.path.to_string_lossy().into_owned())
        .collect();
    for s in &strs {
        args.push(s.as_str());
    }
    if let Err(e) = run_elevated_cmd(elevator, "restorecon", &args) {
        eprintln!("Warning: restorecon failed ({e})");
    }
}

pub fn getcap_has_cap_sys_admin(output: &str) -> bool {
    let lower = output.to_ascii_lowercase();
    for token in lower.split_whitespace() {
        if !token.contains("cap_sys_admin") {
            continue;
        }
        // Matches forms like `cap_sys_admin=ep`, `cap_sys_admin+ep`, or `cap_sys_admin,cap_net_admin=ep`.
        if let Some((_, flags)) = token.split_once('=').or_else(|| token.split_once('+')) {
            if flags.contains('e') && flags.contains('p') {
                return true;
            }
        }
    }
    false
}

pub fn gsr_needs_cap_sys_admin(gsr_path: &Path) -> bool {
    if !gsr_path.is_file() {
        return false;
    }
    let Ok(out) = Command::new("getcap").arg(gsr_path).output() else {
        return true;
    };
    if !out.status.success() {
        return true;
    }
    !getcap_has_cap_sys_admin(&String::from_utf8_lossy(&out.stdout))
}

pub fn ensure_gsr_kms_cap(gsr_path: &Path, elevator: &PrivilegeElevator) -> Result<bool, String> {
    if !gsr_needs_cap_sys_admin(gsr_path) {
        return Ok(false);
    }
    if find_cmd_in_path("setcap").is_none() {
        eprintln!(
            "Note: {} lacks cap_sys_admin+ep and `setcap` is unavailable; Lerp will use wf-recorder without root prompts.",
            gsr_path.display()
        );
        return Ok(false);
    }
    let path_str = gsr_path.to_string_lossy();
    run_elevated_cmd(elevator, "setcap", &["cap_sys_admin+ep", &path_str])?;
    println!(
        "Configured {} with cap_sys_admin+ep (no root prompt during screen recording).",
        gsr_path.display()
    );
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::getcap_has_cap_sys_admin;

    #[test]
    fn gsr_getcap_capability_parser() {
        assert!(getcap_has_cap_sys_admin("/usr/bin/gsr-kms-server cap_sys_admin=ep\n"));
        assert!(getcap_has_cap_sys_admin("/usr/bin/gsr-kms-server = cap_sys_admin+ep\n"));
        assert!(getcap_has_cap_sys_admin(
            "/usr/bin/gsr-kms-server cap_net_raw,cap_sys_admin=ep\n"
        ));
        assert!(!getcap_has_cap_sys_admin(""));
        assert!(!getcap_has_cap_sys_admin("/usr/bin/gsr-kms-server cap_sys_admin=p\n"));
        assert!(!getcap_has_cap_sys_admin("/usr/bin/gsr-kms-server cap_net_admin=ep\n"));
    }
}
