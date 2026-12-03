use crate::distro::{PrivilegeElevator, ProbeReport};
use crate::fs_ops::run_elevated_cmd;
use crate::packages::GpuVendor;
use std::process::Command;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CodecAction {
    NotNeeded,
    Enable,
    PromptInteractive,
    SkipWithHint,
}

pub fn decide_action(
    distro_key: &str,
    codecs_flag: bool,
    yes_flag: bool,
    stdin_is_tty: bool,
) -> CodecAction {
    if !matches!(distro_key, "fedora" | "opensuse") {
        return CodecAction::NotNeeded;
    }
    if codecs_flag {
        return CodecAction::Enable;
    }
    if !yes_flag && stdin_is_tty {
        return CodecAction::PromptInteractive;
    }
    CodecAction::SkipWithHint
}

pub fn interactive_prompt(distro_key: &str) -> Option<&'static str> {
    match distro_key {
        "opensuse" => Some(
            "Enable Packman Essentials for full hardware H.264/HEVC codecs (ffmpeg + Mesa VA-API)?",
        ),
        "fedora" => Some(
            "Enable RPM Fusion Free for full hardware H.264/HEVC codecs (ffmpeg + mesa-va-drivers-freeworld)?",
        ),
        _ => None,
    }
}

pub fn plan_summary(distro_key: &str, action: CodecAction) -> &'static str {
    match action {
        CodecAction::NotNeeded => "official repos (no third-party repo needed)",
        CodecAction::Enable => match distro_key {
            "opensuse" => "opt-in enabled (Packman Essentials: ffmpeg + Mesa VA-API)",
            "fedora" => "opt-in enabled (RPM Fusion Free: ffmpeg + mesa-va-drivers-freeworld)",
            _ => "opt-in enabled",
        },
        CodecAction::PromptInteractive => match distro_key {
            "opensuse" => "interactive [y/N] prompt (Packman Essentials)",
            "fedora" => "interactive [y/N] prompt (RPM Fusion Free)",
            _ => "interactive [y/N] prompt",
        },
        CodecAction::SkipWithHint => "skipped (non-interactive; pass --codecs to opt in)",
    }
}

pub fn followup_note(distro_key: &str) -> Option<&'static str> {
    match distro_key {
        "opensuse" => Some(
            "Note: Stock openSUSE strips patented H.264/HEVC codecs. Enable them later with `sudo zypper install opi && opi codecs` (or `lerp-up install --codecs`).",
        ),
        "fedora" => Some(
            "Note: Stock Fedora strips patented H.264/HEVC codecs. Enable them later via RPM Fusion Free (`ffmpeg` + `mesa-va-drivers-freeworld`, or `lerp-up install --codecs`).",
        ),
        _ => None,
    }
}

pub fn enable_distro_codecs(distro_key: &str, probe: &ProbeReport) -> Result<(), String> {
    match distro_key {
        "opensuse" => enable_opensuse_packman(probe),
        "fedora" => enable_fedora_rpmfusion(probe),
        _ => Ok(()),
    }
}

fn enable_opensuse_packman(probe: &ProbeReport) -> Result<(), String> {
    let elev = &probe.privilege_elevator;
    let alias = match find_existing_packman_alias() {
        Some(existing) => existing,
        None => {
            let alias = "packman-essentials".to_string();
            let url = if probe.os_release.id == "opensuse-leap" {
                let ver = probe.os_release.version_id.as_deref().unwrap_or("15.6");
                format!("https://ftp.gwdg.de/pub/linux/misc/packman/suse/openSUSE_Leap_{ver}/Essentials/")
            } else {
                "https://ftp.gwdg.de/pub/linux/misc/packman/suse/openSUSE_Tumbleweed/Essentials/".to_string()
            };
            run_elevated_cmd(
                elev,
                "zypper",
                &["--non-interactive", "ar", "-cfp", "90", &url, &alias],
            )?;
            alias
        }
    };

    run_elevated_cmd(
        elev,
        "zypper",
        &["--non-interactive", "--gpg-auto-import-keys", "refresh", &alias],
    )?;
    run_elevated_cmd(
        elev,
        "zypper",
        &["--non-interactive", "dist-upgrade", "--from", &alias, "--allow-vendor-change"],
    )?;
    println!("Enabled openSUSE Packman Essentials codecs (repo: {alias}).");
    Ok(())
}

fn find_existing_packman_alias() -> Option<String> {
    let out = Command::new("zypper")
        .args(["--non-interactive", "lr"])
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    String::from_utf8_lossy(&out.stdout)
        .lines()
        .filter(|l| l.to_ascii_lowercase().contains("packman"))
        .find_map(|l| l.split('|').nth(1).map(|s| s.trim().to_string()))
        .filter(|s| !s.is_empty())
}

fn enable_fedora_rpmfusion(probe: &ProbeReport) -> Result<(), String> {
    let elev = &probe.privilege_elevator;
    if !rpm_query_ok(&["-q", "rpmfusion-free-release"]) {
        let ver = probe
            .os_release
            .version_id
            .clone()
            .or_else(rpm_fedora_release)
            .unwrap_or_else(|| "rawhide".to_string());
        let url = format!(
            "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-{ver}.noarch.rpm"
        );
        run_elevated_cmd(elev, "dnf", &["install", "-y", &url])?;
    }

    if rpm_query_ok(&["-q", "ffmpeg-free"]) {
        run_elevated_cmd(elev, "dnf", &["swap", "-y", "ffmpeg-free", "ffmpeg", "--allowerasing"])?;
    } else {
        run_elevated_cmd(elev, "dnf", &["install", "-y", "--allowerasing", "ffmpeg"])?;
    }

    if probe.gpu_vendors.contains(&GpuVendor::Amd)
        || rpm_query_ok(&["-q", "--whatprovides", "mesa-va-drivers"])
    {
        dnf_swap_or_install(elev, "mesa-va-drivers", "mesa-va-drivers-freeworld")?;
    }

    if probe.gpu_vendors.contains(&GpuVendor::Intel) {
        let _ = dnf_swap_or_install(elev, "libva-intel-media-driver", "intel-media-driver");
    }

    println!("Enabled Fedora RPM Fusion Free hardware H.264/HEVC codecs.");
    Ok(())
}

fn dnf_swap_or_install(
    elev: &PrivilegeElevator,
    from: &str,
    to: &str,
) -> Result<(), String> {
    run_elevated_cmd(elev, "dnf", &["swap", "-y", from, to, "--allowerasing"])
        .or_else(|_| run_elevated_cmd(elev, "dnf", &["install", "-y", "--allowerasing", to]))
}

fn rpm_query_ok(args: &[&str]) -> bool {
    Command::new("rpm")
        .args(args)
        .output()
        .is_ok_and(|o| o.status.success())
}

fn rpm_fedora_release() -> Option<String> {
    Command::new("rpm")
        .args(["-E", "%fedora"])
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .filter(|s| !s.is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn third_party_codecs_are_strictly_opt_in() {
        for distro in ["arch", "ubuntu", "debian"] {
            assert_eq!(decide_action(distro, false, false, true), CodecAction::NotNeeded);
            assert_eq!(decide_action(distro, true, true, false), CodecAction::NotNeeded);
            assert!(followup_note(distro).is_none());
        }

        for distro in ["fedora", "opensuse"] {
            assert_eq!(decide_action(distro, false, true, false), CodecAction::SkipWithHint);
            assert_eq!(decide_action(distro, false, true, true), CodecAction::SkipWithHint);
            assert_eq!(decide_action(distro, false, false, false), CodecAction::SkipWithHint);
            assert_eq!(decide_action(distro, false, false, true), CodecAction::PromptInteractive);
            assert_eq!(decide_action(distro, true, true, false), CodecAction::Enable);
            assert_eq!(decide_action(distro, true, false, true), CodecAction::Enable);
        }

        assert!(followup_note("opensuse").unwrap().contains("opi codecs"));
        let fed = followup_note("fedora").unwrap();
        assert!(fed.contains("RPM Fusion") && fed.contains("mesa-va-drivers-freeworld"));
    }
}
