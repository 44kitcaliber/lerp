use crate::fs_ops::proc_uids;
use crate::ledger::xdg_config_home;
use crate::packages::{format_gpu_vendors, DistroSpec, GpuVendor, PackagesCatalog, Tier};
use serde::Serialize;
use std::collections::HashSet;
use std::env;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct OsRelease {
    pub id: String,
    pub id_like: Vec<String>,
    pub pretty_name: String,
    pub version_id: Option<String>,
    pub variant_id: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ImmutableStatus {
    pub is_immutable: bool,
    pub usr_read_only: bool,
    pub ostree_booted: bool,
    pub reasons: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum InitSystem {
    Systemd,
    NonSystemd(String),
}

impl std::fmt::Display for InitSystem {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            InitSystem::Systemd => f.write_str("systemd"),
            InitSystem::NonSystemd(name) => write!(f, "non-systemd ({name})"),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum SelinuxMode {
    Enforcing,
    Permissive,
    Disabled,
}

impl std::fmt::Display for SelinuxMode {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SelinuxMode::Enforcing => f.write_str("enforcing"),
            SelinuxMode::Permissive => f.write_str("permissive"),
            SelinuxMode::Disabled => f.write_str("disabled"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", content = "tool", rename_all = "snake_case")]
pub enum PrivilegeElevator {
    Root,
    Tool(String),
    None,
}

impl std::fmt::Display for PrivilegeElevator {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PrivilegeElevator::Root => f.write_str("root (uid 0)"),
            PrivilegeElevator::Tool(t) => f.write_str(t),
            PrivilegeElevator::None => f.write_str("none"),
        }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct CapabilityProbe {
    pub id: String,
    pub tier: Tier,
    pub description: String,
    pub satisfied: bool,
    pub missing_cmds: Vec<String>,
    pub missing_libs: Vec<String>,
    pub missing_portals: Vec<String>,
    pub missing_python_modules: Vec<String>,
    pub distro_packages: Vec<String>,
}

#[derive(Debug, Clone, Serialize)]
pub struct ProbeReport {
    pub os_release: OsRelease,
    pub distro_key: Option<String>,
    pub distro_family: Option<String>,
    pub package_manager: Option<String>,
    pub immutable: ImmutableStatus,
    pub init_system: InitSystem,
    pub selinux: SelinuxMode,
    pub privilege_elevator: PrivilegeElevator,
    pub glibc_version: Option<String>,
    pub host_glibcxx_max: Option<String>,
    pub display_manager: Option<String>,
    pub conflicting_notification_daemons: Vec<String>,
    pub existing_hypr_config: Option<PathBuf>,
    pub gpu_vendors: Vec<GpuVendor>,
    pub capabilities: Vec<CapabilityProbe>,
}

pub fn read_host_os_release() -> Result<OsRelease, String> {
    for path in ["/etc/os-release", "/usr/lib/os-release"] {
        if let Ok(content) = fs::read_to_string(path) {
            return Ok(parse_os_release(&content));
        }
    }
    Err("neither /etc/os-release nor /usr/lib/os-release could be read".to_string())
}

pub fn parse_os_release(content: &str) -> OsRelease {
    let mut id = String::new();
    let mut id_like = Vec::new();
    let mut pretty_name = String::new();
    let mut version_id = None;
    let mut variant_id = None;

    for raw_line in content.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let Some((k, v)) = line.split_once('=') else {
            continue;
        };
        let key = k.trim();
        let val = unquote_os_release_val(v.trim());
        match key {
            "ID" => id = val.to_lowercase(),
            "ID_LIKE" => {
                id_like = val
                    .split_whitespace()
                    .map(|s| s.to_lowercase())
                    .filter(|s| !s.is_empty())
                    .collect();
            }
            "PRETTY_NAME" => pretty_name = val,
            "VERSION_ID" if !val.is_empty() => version_id = Some(val),
            "VARIANT_ID" if !val.is_empty() => variant_id = Some(val),
            _ => {}
        }
    }

    if pretty_name.is_empty() {
        pretty_name = id.clone();
    }

    OsRelease {
        id,
        id_like,
        pretty_name,
        version_id,
        variant_id,
    }
}

fn unquote_os_release_val(s: &str) -> String {
    if s.len() >= 2
        && ((s.starts_with('"') && s.ends_with('"')) || (s.starts_with('\'') && s.ends_with('\'')))
    {
        s[1..s.len() - 1]
            .replace("\\\"", "\"")
            .replace("\\\\", "\\")
    } else {
        s.to_string()
    }
}

pub fn map_distro(os: &OsRelease, catalog: &PackagesCatalog) -> Option<String> {
    let match_token = |token: &str| -> Option<String> {
        let t = token.trim().to_lowercase();
        if t.is_empty() {
            return None;
        }
        if catalog.distros.contains_key(&t) {
            return Some(t);
        }
        for (key, spec) in &catalog.distros {
            if spec.id_matches.iter().any(|m| m.eq_ignore_ascii_case(&t)) {
                return Some(key.clone());
            }
        }
        if t == "suse" && catalog.distros.contains_key("opensuse") {
            return Some("opensuse".to_string());
        }
        None
    };

    if let Some(found) = match_token(&os.id) {
        return Some(found);
    }
    for like in &os.id_like {
        if let Some(found) = match_token(like) {
            return Some(found);
        }
    }
    None
}

pub fn probe_system(catalog: &PackagesCatalog) -> Result<ProbeReport, String> {
    let os_release = read_host_os_release()?;
    let distro_key = map_distro(&os_release, catalog);
    let distro_spec = distro_key.as_deref().and_then(|k| catalog.distro(k));

    let immutable = detect_immutable(&os_release);
    let init_system = detect_init_system();
    let selinux = detect_selinux();
    let privilege_elevator = detect_privilege_elevator();
    let glibc_version = detect_glibc_version();
    let host_glibcxx_max = detect_host_glibcxx_max();
    let display_manager = detect_display_manager(&init_system);
    let conflicting_notification_daemons = detect_conflicting_notifications(&init_system);
    let existing_hypr_config = detect_existing_hypr_config();
    let gpu_vendors = detect_gpu_vendors();

    let ld_cache = load_ldconfig_cache();
    let has_python3 = find_cmd_in_path("python3").is_some();
    let portal_dirs = portal_search_dirs(distro_spec);

    let mut capabilities = Vec::with_capacity(catalog.capabilities.len());
    for cap in &catalog.capabilities {
        let mut missing_cmds = Vec::new();
        for cmd in &cap.probe_cmds {
            if find_cmd_in_path(cmd).is_none() {
                missing_cmds.push(cmd.clone());
            }
        }

        let mut missing_libs = Vec::new();
        for lib in &cap.probe_libs {
            if !lib_exists(lib, &ld_cache) {
                missing_libs.push(lib.clone());
            }
        }

        let mut missing_portals = Vec::new();
        for portal in &cap.probe_portals {
            if !portal_exists(portal, &portal_dirs) {
                missing_portals.push(portal.clone());
            }
        }

        let mut missing_python_modules = Vec::new();
        for mod_name in &cap.probe_python_modules {
            if !has_python3 || !python_module_exists(mod_name) {
                missing_python_modules.push(mod_name.clone());
            }
        }

        let satisfied = missing_cmds.is_empty()
            && missing_libs.is_empty()
            && missing_portals.is_empty()
            && missing_python_modules.is_empty();

        let distro_packages = distro_key
            .as_deref()
            .map(|k| cap.packages_for(k).to_vec())
            .unwrap_or_default();

        capabilities.push(CapabilityProbe {
            id: cap.id.clone(),
            tier: cap.tier,
            description: cap.description.clone(),
            satisfied,
            missing_cmds,
            missing_libs,
            missing_portals,
            missing_python_modules,
            distro_packages,
        });
    }

    Ok(ProbeReport {
        os_release,
        distro_key,
        distro_family: distro_spec.map(|s| s.family.clone()),
        package_manager: distro_spec.map(|s| s.package_manager.clone()),
        immutable,
        init_system,
        selinux,
        privilege_elevator,
        glibc_version,
        host_glibcxx_max,
        display_manager,
        conflicting_notification_daemons,
        existing_hypr_config,
        gpu_vendors,
        capabilities,
    })
}

pub fn detect_gpu_vendors() -> Vec<GpuVendor> {
    detect_gpu_vendors_in(Path::new("/sys/bus/pci/devices"))
}

pub fn detect_gpu_vendors_in(pci_devices_dir: &Path) -> Vec<GpuVendor> {
    let Ok(entries) = fs::read_dir(pci_devices_dir) else {
        return Vec::new();
    };
    let mut found = HashSet::new();
    for entry in entries.flatten() {
        let dev_dir = entry.path();
        // Filter by PCI Display Controller base class (0x03xxxx) when sysfs exposes `class`
        // so Intel chipsets/NICs/audio bridges (0x8086) never trigger Intel GPU drivers.
        if let Ok(class_raw) = fs::read_to_string(dev_dir.join("class")) {
            let class_hex = class_raw.trim().to_ascii_lowercase();
            if !class_hex.starts_with("0x03") {
                continue;
            }
        }
        let Ok(vendor_raw) = fs::read_to_string(dev_dir.join("vendor")) else {
            continue;
        };
        match vendor_raw.trim().to_ascii_lowercase().as_str() {
            "0x8086" => {
                found.insert(GpuVendor::Intel);
            }
            "0x1002" => {
                found.insert(GpuVendor::Amd);
            }
            "0x10de" => {
                found.insert(GpuVendor::Nvidia);
            }
            _ => {}
        }
    }
    let mut vendors: Vec<GpuVendor> = found.into_iter().collect();
    vendors.sort();
    vendors
}

pub fn portal_search_dirs(distro_spec: Option<&DistroSpec>) -> Vec<PathBuf> {
    let mut dirs = vec![
        PathBuf::from("/usr/lib"),
        PathBuf::from("/usr/libexec"),
        PathBuf::from("/usr/lib64"),
        PathBuf::from("/usr/lib/xdg-desktop-portal"),
    ];
    if let Some(spec) = distro_spec {
        let p = PathBuf::from(&spec.portal_libexec_dir);
        if !dirs.contains(&p) {
            dirs.insert(0, p);
        }
    }
    dirs
}

pub fn is_usr_read_only() -> bool {
    fs::read_to_string("/proc/mounts")
        .map(|m| parse_proc_mounts_usr_ro(&m))
        .unwrap_or(false)
}

pub fn detect_immutable(os: &OsRelease) -> ImmutableStatus {
    let ostree_booted = Path::new("/run/ostree-booted").exists();
    let usr_read_only = is_usr_read_only();

    let mut reasons = Vec::new();
    if ostree_booted {
        reasons.push("/run/ostree-booted present".to_string());
    }
    if usr_read_only {
        reasons.push("/usr mounted read-only".to_string());
    }
    if let Some(ref variant) = os.variant_id {
        let v = variant.to_lowercase();
        if matches!(
            v.as_str(),
            "silverblue" | "kinoite" | "sericea" | "onyx" | "bazzite" | "aurora" | "bluefin"
        ) {
            reasons.push(format!("immutable variant_id={variant}"));
        }
    }
    if find_cmd_in_path("transactional-update").is_some() && usr_read_only {
        reasons.push("transactional-update detected".to_string());
    }

    ImmutableStatus {
        is_immutable: !reasons.is_empty(),
        usr_read_only,
        ostree_booted,
        reasons,
    }
}

pub fn parse_proc_mounts_usr_ro(mounts: &str) -> bool {
    let mut root_ro = false;
    let mut usr_ro: Option<bool> = None;

    for line in mounts.lines() {
        let parts: Vec<&str> = line.split_whitespace().collect();
        if parts.len() < 4 {
            continue;
        }
        let mountpoint = parts[1];
        let options = parts[3];
        let is_ro = options.split(',').any(|opt| opt == "ro");
        if mountpoint == "/usr" {
            usr_ro = Some(is_ro);
        } else if mountpoint == "/" {
            root_ro = is_ro;
        }
    }

    usr_ro.unwrap_or(root_ro)
}

fn detect_init_system() -> InitSystem {
    if Path::new("/run/systemd/system").is_dir() {
        InitSystem::Systemd
    } else {
        let comm = fs::read_to_string("/proc/1/comm")
            .map(|s| s.trim().to_string())
            .unwrap_or_else(|_| "unknown".to_string());
        InitSystem::NonSystemd(comm)
    }
}

fn detect_selinux() -> SelinuxMode {
    if let Ok(val) = fs::read_to_string("/sys/fs/selinux/enforce") {
        return match val.trim() {
            "1" => SelinuxMode::Enforcing,
            "0" => SelinuxMode::Permissive,
            _ => SelinuxMode::Disabled,
        };
    }
    if let Ok(out) = Command::new("getenforce").output() {
        if out.status.success() {
            let s = String::from_utf8_lossy(&out.stdout).trim().to_lowercase();
            return match s.as_str() {
                "enforcing" => SelinuxMode::Enforcing,
                "permissive" => SelinuxMode::Permissive,
                _ => SelinuxMode::Disabled,
            };
        }
    }
    SelinuxMode::Disabled
}

pub fn detect_privilege_elevator() -> PrivilegeElevator {
    if proc_uids().is_some_and(|(_, eff)| eff == 0) {
        return PrivilegeElevator::Root;
    }
    for tool in ["sudo", "doas", "pkexec"] {
        if find_cmd_in_path(tool).is_some() {
            return PrivilegeElevator::Tool(tool.to_string());
        }
    }
    PrivilegeElevator::None
}

fn detect_glibc_version() -> Option<String> {
    if let Ok(out) = Command::new("getconf").arg("GNU_LIBC_VERSION").output() {
        if out.status.success() {
            let text = String::from_utf8_lossy(&out.stdout);
            if let Some(ver) = text.split_whitespace().last() {
                if !ver.is_empty() && ver.chars().next().is_some_and(|c| c.is_ascii_digit()) {
                    return Some(ver.to_string());
                }
            }
        }
    }
    if let Ok(out) = Command::new("ldd").arg("--version").output() {
        let combined = format!(
            "{}\n{}",
            String::from_utf8_lossy(&out.stdout),
            String::from_utf8_lossy(&out.stderr)
        );
        if let Some(first_line) = combined.lines().next() {
            if let Some(ver) = first_line.split_whitespace().last() {
                if ver.chars().next().is_some_and(|c| c.is_ascii_digit()) {
                    return Some(ver.to_string());
                }
            }
        }
    }
    None
}

const STANDARD_LIB_DIRS: &[&str] = &[
    "/usr/lib/x86_64-linux-gnu",
    "/lib/x86_64-linux-gnu",
    "/usr/lib64",
    "/lib64",
    "/usr/lib",
    "/lib",
];

fn detect_host_glibcxx_max() -> Option<String> {
    for dir in STANDARD_LIB_DIRS {
        let p = Path::new(dir).join("libstdc++.so.6");
        if let Ok(bytes) = fs::read(&p) {
            if let Some(max) = scan_max_glibcxx(&bytes) {
                return Some(max);
            }
        }
    }
    None
}

pub fn scan_max_glibcxx(bytes: &[u8]) -> Option<String> {
    const PREFIX: &[u8] = b"GLIBCXX_3.4.";
    let mut best: Option<u32> = None;
    let mut i = 0;
    while i + PREFIX.len() < bytes.len() {
        if &bytes[i..i + PREFIX.len()] == PREFIX {
            let mut j = i + PREFIX.len();
            let mut num: u32 = 0;
            let mut digits = 0;
            while j < bytes.len() && bytes[j].is_ascii_digit() {
                num = num.saturating_mul(10).saturating_add((bytes[j] - b'0') as u32);
                digits += 1;
                j += 1;
            }
            if digits > 0 {
                best = Some(best.map_or(num, |b| b.max(num)));
            }
            i = j;
        } else {
            i += 1;
        }
    }
    best.map(|n| format!("GLIBCXX_3.4.{n}"))
}

fn detect_display_manager(init: &InitSystem) -> Option<String> {
    if matches!(init, InitSystem::Systemd) {
        if let Ok(target) = fs::read_link("/etc/systemd/system/display-manager.service") {
            if let Some(name) = target.file_name().and_then(|n| n.to_str()) {
                return Some(name.trim_end_matches(".service").to_string());
            }
        }
        if let Ok(out) = Command::new("systemctl")
            .args(["show", "-p", "Id", "--value", "display-manager.service"])
            .output()
        {
            if out.status.success() {
                let id = String::from_utf8_lossy(&out.stdout).trim().to_string();
                if !id.is_empty() && id != "display-manager.service" {
                    return Some(id.trim_end_matches(".service").to_string());
                }
            }
        }
    }
    None
}

fn detect_conflicting_notifications(init: &InitSystem) -> Vec<String> {
    let candidates = ["dunst.service", "mako.service", "swaync.service"];
    let mut found = Vec::new();

    if matches!(init, InitSystem::Systemd) {
        for unit in candidates {
            let active = Command::new("systemctl")
                .args(["--user", "is-active", "--quiet", unit])
                .status()
                .is_ok_and(|s| s.success());
            let enabled = Command::new("systemctl")
                .args(["--user", "is-enabled", "--quiet", unit])
                .status()
                .is_ok_and(|s| s.success());
            if active || enabled {
                found.push(unit.to_string());
            }
        }
    }

    if found.is_empty() {
        if let Ok(cfg) = xdg_config_home() {
            let wants_dir = cfg.join("systemd/user/graphical-session.target.wants");
            for unit in candidates {
                if wants_dir.join(unit).exists() {
                    found.push(unit.to_string());
                }
            }
        }
    }

    found
}

fn detect_existing_hypr_config() -> Option<PathBuf> {
    let dir = xdg_config_home().ok()?.join("hypr");
    if dir.exists() {
        Some(dir)
    } else {
        None
    }
}

pub fn find_cmd_in_path(cmd: &str) -> Option<PathBuf> {
    let path_var = env::var_os("PATH")?;
    for dir in env::split_paths(&path_var) {
        let candidate = dir.join(cmd);
        if is_executable(&candidate) {
            return Some(candidate);
        }
    }
    None
}

pub fn is_executable(path: &Path) -> bool {
    if let Ok(meta) = fs::metadata(path) {
        if meta.is_file() {
            return (meta.permissions().mode() & 0o111) != 0;
        }
    }
    false
}

pub fn load_ldconfig_cache() -> HashSet<String> {
    let mut libs = HashSet::new();
    for bin in ["ldconfig", "/sbin/ldconfig", "/usr/sbin/ldconfig"] {
        if let Ok(out) = Command::new(bin).arg("-p").output() {
            if out.status.success() {
                let stdout = String::from_utf8_lossy(&out.stdout);
                for line in stdout.lines().skip(1) {
                    if let Some(soname) = line.trim().split_whitespace().next() {
                        libs.insert(soname.to_string());
                    }
                }
                break;
            }
        }
    }
    libs
}

pub fn lib_exists(soname: &str, ld_cache: &HashSet<String>) -> bool {
    if ld_cache.contains(soname) {
        return true;
    }
    for dir in STANDARD_LIB_DIRS {
        if Path::new(dir).join(soname).exists() {
            return true;
        }
    }
    false
}

pub fn portal_exists(binary: &str, dirs: &[PathBuf]) -> bool {
    dirs.iter().any(|d| is_executable(&d.join(binary)))
}

fn python_module_exists(module_name: &str) -> bool {
    if !module_name
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '.')
    {
        return false;
    }
    let code = format!("import {module_name}");
    Command::new("python3")
        .args(["-c", &code])
        .output()
        .is_ok_and(|o| o.status.success())
}

impl ProbeReport {
    pub fn print_human(&self) {
        println!(
            "OS:              {} (ID={}, version={})",
            self.os_release.pretty_name,
            self.os_release.id,
            self.os_release.version_id.as_deref().unwrap_or("unknown")
        );
        println!(
            "Distro target:   {} (family={}, pm={})",
            self.distro_key.as_deref().unwrap_or("UNSUPPORTED"),
            self.distro_family.as_deref().unwrap_or("-"),
            self.package_manager.as_deref().unwrap_or("-")
        );
        println!(
            "Immutable OS:    {}{}",
            if self.immutable.is_immutable {
                "yes"
            } else {
                "no"
            },
            if self.immutable.reasons.is_empty() {
                String::new()
            } else {
                format!(" ({})", self.immutable.reasons.join(", "))
            }
        );
        println!("Init system:     {}", self.init_system);
        println!("SELinux:         {}", self.selinux);
        println!("Privilege:       {}", self.privilege_elevator);
        println!(
            "glibc / GLIBCXX: {} / {}",
            self.glibc_version.as_deref().unwrap_or("unknown"),
            self.host_glibcxx_max.as_deref().unwrap_or("unknown")
        );
        println!(
            "Display manager: {}",
            self.display_manager.as_deref().unwrap_or("none detected")
        );
        println!(
            "Notif conflicts: {}",
            if self.conflicting_notification_daemons.is_empty() {
                "none".to_string()
            } else {
                self.conflicting_notification_daemons.join(", ")
            }
        );
        println!(
            "Existing hypr:   {}",
            self.existing_hypr_config
                .as_ref()
                .map(|p| p.display().to_string())
                .unwrap_or_else(|| "none".to_string())
        );
        println!("GPU vendors:     {}", format_gpu_vendors(&self.gpu_vendors));

        println!("\nCapabilities:");
        for cap in &self.capabilities {
            let status = if cap.satisfied { "OK  " } else { "MISS" };
            let mut missing = Vec::new();
            missing.extend(cap.missing_cmds.iter().map(|s| format!("cmd:{s}")));
            missing.extend(cap.missing_libs.iter().map(|s| format!("lib:{s}")));
            missing.extend(cap.missing_portals.iter().map(|s| format!("portal:{s}")));
            missing.extend(
                cap.missing_python_modules
                    .iter()
                    .map(|s| format!("py:{s}")),
            );
            if missing.is_empty() {
                println!("  [{status}] {:<24} ({})", cap.id, cap.tier);
            } else {
                println!(
                    "  [{status}] {:<24} ({}) missing=[{}] -> pkgs=[{}]",
                    cap.id,
                    cap.tier,
                    missing.join(", "),
                    cap.distro_packages.join(" ")
                );
            }
        }
    }
}

pub fn detect_vm_from(dmi: &str, cpuinfo: &str) -> Option<&'static str> {
    let lower = dmi.to_ascii_lowercase();
    for (needle, label) in [
        ("qemu", "QEMU/KVM"),
        ("kvm", "QEMU/KVM"),
        ("bochs", "QEMU/Bochs"),
        ("vmware", "VMware"),
        ("virtualbox", "VirtualBox"),
        ("vbox", "VirtualBox"),
        ("parallels", "Parallels"),
        ("hyper-v", "Hyper-V"),
        ("virtual machine", "Virtual Machine"),
        ("xen", "Xen"),
        ("bhyve", "bhyve"),
        ("utm", "UTM"),
        ("apple virtualization", "Apple Virtualization"),
    ] {
        if lower.contains(needle) {
            return Some(label);
        }
    }
    for line in cpuinfo.lines() {
        if let Some(rest) = line.strip_prefix("flags").or_else(|| line.strip_prefix("Flags")) {
            if rest.split_whitespace().any(|tok| tok == "hypervisor") {
                return Some("Hypervisor");
            }
        }
    }
    None
}

pub fn detect_vm() -> Option<&'static str> {
    if let Ok(v) = env::var("LERP_VM") {
        if v == "1" {
            return Some("forced via LERP_VM=1");
        }
        if v == "0" {
            return None;
        }
    }
    let mut dmi = String::new();
    for path in [
        "/sys/class/dmi/id/product_name",
        "/sys/class/dmi/id/sys_vendor",
        "/sys/class/dmi/id/board_vendor",
    ] {
        if let Ok(s) = fs::read_to_string(path) {
            dmi.push_str(&s);
            dmi.push(' ');
        }
    }
    let cpuinfo = fs::read_to_string("/proc/cpuinfo").unwrap_or_default();
    detect_vm_from(&dmi, &cpuinfo)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn map_sample(os_release_text: &str) -> Option<String> {
        let catalog = PackagesCatalog::load_embedded().unwrap();
        let os = parse_os_release(os_release_text);
        map_distro(&os, &catalog)
    }

    #[test]
    fn os_release_maps_all_target_distros() {
        let cachyos = r#"
NAME="CachyOS Linux"
PRETTY_NAME="CachyOS"
ID=cachyos
ID_LIKE=arch
BUILD_ID=rolling
"#;
        assert_eq!(map_sample(cachyos).as_deref(), Some("arch"));

        let fedora = r#"
NAME="Fedora Linux"
VERSION_ID=41
ID=fedora
VARIANT_ID=workstation
"#;
        assert_eq!(map_sample(fedora).as_deref(), Some("fedora"));

        let ubuntu = r#"
PRETTY_NAME="Ubuntu 24.04.1 LTS"
NAME="Ubuntu"
VERSION_ID="24.04"
ID=ubuntu
ID_LIKE=debian
"#;
        assert_eq!(map_sample(ubuntu).as_deref(), Some("ubuntu"));

        let debian = r#"
PRETTY_NAME="Debian GNU/Linux 13 (trixie)"
NAME="Debian GNU/Linux"
VERSION_ID="13"
ID=debian
"#;
        assert_eq!(map_sample(debian).as_deref(), Some("debian"));

        let tumbleweed = r#"
NAME="openSUSE Tumbleweed"
ID="opensuse-tumbleweed"
ID_LIKE="opensuse suse"
VERSION_ID="20261201"
"#;
        assert_eq!(map_sample(tumbleweed).as_deref(), Some("opensuse"));

        let mint = r#"
NAME="Linux Mint"
VERSION_ID="22"
ID=linuxmint
ID_LIKE="ubuntu debian"
"#;
        assert_eq!(map_sample(mint).as_deref(), Some("ubuntu"));

        let pop = r#"
NAME="Pop!_OS"
VERSION_ID="24.04"
ID=pop
ID_LIKE="ubuntu debian"
"#;
        assert_eq!(map_sample(pop).as_deref(), Some("ubuntu"));

        let derivative_via_id_like = r#"
NAME="Custom Mint Remix"
ID=customremix
ID_LIKE="debian"
"#;
        assert_eq!(map_sample(derivative_via_id_like).as_deref(), Some("debian"));
    }

    #[test]
    fn proc_mounts_usr_ro_detection() {
        let rw_mounts = "/dev/nvme0n1p2 / ext4 rw,relatime 0 0\n";
        assert!(!parse_proc_mounts_usr_ro(rw_mounts));

        let ostree_mounts = "/dev/sda2 / sysroot ro,relatime 0 0\n/dev/sda2 /usr ext4 ro,relatime 0 0\n";
        assert!(parse_proc_mounts_usr_ro(ostree_mounts));

        let root_ro_only = "/dev/sda1 / squashfs ro,relatime 0 0\n";
        assert!(parse_proc_mounts_usr_ro(root_ro_only));

        let root_ro_usr_rw = "/dev/sda1 / btrfs ro,relatime 0 0\n/dev/sda2 /usr ext4 rw,relatime 0 0\n";
        assert!(!parse_proc_mounts_usr_ro(root_ro_usr_rw));
    }

    #[test]
    fn glibcxx_scanner_picks_numeric_max() {
        let blob = b"foo\0GLIBCXX_3.4.9\0bar\0GLIBCXX_3.4.33\0baz\0GLIBCXX_3.4.19\0";
        assert_eq!(
            scan_max_glibcxx(blob).as_deref(),
            Some("GLIBCXX_3.4.33")
        );
        assert_eq!(scan_max_glibcxx(b"no symbols here"), None);
    }

    #[test]
    fn vm_detection_matches_dmi_and_cpuinfo() {
        assert_eq!(
            detect_vm_from("Standard PC (Q35 + ICH9, 2009) QEMU ", ""),
            Some("QEMU/KVM")
        );
        assert_eq!(detect_vm_from("VMware Virtual Platform", ""), Some("VMware"));
        assert_eq!(
            detect_vm_from("ThinkPad X1", "flags\t: fpu vme hypervisor avx2\n"),
            Some("Hypervisor")
        );
        assert_eq!(
            detect_vm_from("MS-7D75 Micro-Star", "flags\t: fpu vme avx2\n"),
            None
        );
    }
}
