use crate::fs_ops::atomic_write_file;
use crate::packages::Profile;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::fs::{self, File};
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, clap::ValueEnum)]
#[serde(rename_all = "lowercase")]
pub enum ConfigMode {
    Isolated,
    Merge,
}

impl std::fmt::Display for ConfigMode {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ConfigMode::Isolated => f.write_str("isolated"),
            ConfigMode::Merge => f.write_str("merge"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct InstalledFile {
    pub path: PathBuf,
    pub sha256: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct InstallLedger {
    pub version: String,
    pub previous_version: Option<String>,
    pub prefix: PathBuf,
    pub config_mode: ConfigMode,
    pub profile: Profile,
    #[serde(default)]
    pub user_only: bool,
    pub distro: String,
    #[serde(default)]
    pub installed_packages: Vec<String>,
    #[serde(default)]
    pub installed_files: Vec<InstalledFile>,
    pub backup_dir: Option<PathBuf>,
    #[serde(default)]
    pub disabled_units: Vec<String>,
    pub runtime_sha256: Option<String>,
    pub desktop_sha256: Option<String>,
    #[serde(default)]
    pub assets_sha256: Option<String>,
    #[serde(default)]
    pub greeter_installed: bool,
    #[serde(default)]
    pub updated_at: String,
}

impl InstallLedger {
    pub fn default_path() -> Result<PathBuf, String> {
        Ok(xdg_state_home()?.join("lerp").join("ledger.json"))
    }

    pub fn load(path: &Path) -> Result<Self, String> {
        let raw = fs::read_to_string(path)
            .map_err(|e| format!("failed to read ledger {}: {e}", path.display()))?;
        serde_json::from_str(&raw)
            .map_err(|e| format!("failed to parse ledger {}: {e}", path.display()))
    }

    pub fn save_atomic(&self, path: &Path) -> Result<(), String> {
        let mut payload = serde_json::to_string_pretty(self)
            .map_err(|e| format!("failed to serialize ledger: {e}"))?;
        payload.push('\n');
        atomic_write_file(path, payload.as_bytes(), None)
    }
}

pub fn home_dir() -> Result<PathBuf, String> {
    std::env::var_os("HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .ok_or_else(|| "HOME environment variable is not set".to_string())
}

fn xdg_dir(var: &str, fallback_rel: &str) -> Result<PathBuf, String> {
    if let Some(val) = std::env::var_os(var) {
        if !val.is_empty() {
            return Ok(PathBuf::from(val));
        }
    }
    Ok(home_dir()?.join(fallback_rel))
}

pub fn xdg_config_home() -> Result<PathBuf, String> {
    xdg_dir("XDG_CONFIG_HOME", ".config")
}

pub fn xdg_data_home() -> Result<PathBuf, String> {
    xdg_dir("XDG_DATA_HOME", ".local/share")
}

pub fn xdg_state_home() -> Result<PathBuf, String> {
    xdg_dir("XDG_STATE_HOME", ".local/state")
}

pub fn sha256_file(path: &Path) -> Result<String, String> {
    let mut file = File::open(path)
        .map_err(|e| format!("failed to open {} for sha256: {e}", path.display()))?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = file
            .read(&mut buf)
            .map_err(|e| format!("failed reading {}: {e}", path.display()))?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex::encode(hasher.finalize()))
}

pub fn sha256_bytes(data: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(data);
    hex::encode(hasher.finalize())
}

/// Returns a UTC timestamp string formatted as `YYYYmmdd-HHMMSS`.
pub fn utc_timestamp_compact() -> String {
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    format_unix_utc_compact(secs)
}

/// Returns an ISO-8601 UTC timestamp string `YYYY-MM-DDTHH:MM:SSZ`.
pub fn utc_timestamp_iso() -> String {
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    let (y, m, d, hh, mm, ss) = civil_from_unix(secs);
    format!("{y:04}-{m:02}-{d:02}T{hh:02}:{mm:02}:{ss:02}Z")
}

pub fn format_unix_utc_compact(secs: u64) -> String {
    let (y, m, d, hh, mm, ss) = civil_from_unix(secs);
    format!("{y:04}{m:02}{d:02}-{hh:02}{mm:02}{ss:02}")
}

/// Howard Hinnant's civil-from-days algorithm in pure Rust (zero external crate needed).
fn civil_from_unix(secs: u64) -> (i64, u32, u32, u32, u32, u32) {
    let days = (secs / 86_400) as i64;
    let rem = secs % 86_400;
    let hh = (rem / 3_600) as u32;
    let mm = ((rem % 3_600) / 60) as u32;
    let ss = (rem % 60) as u32;

    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = (if mp < 10 { mp + 3 } else { mp - 9 }) as u32;
    let year = y + if m <= 2 { 1 } else { 0 };
    (year, m, d, hh, mm, ss)
}

pub fn copy_dir_recursive(src: &Path, dst: &Path) -> io::Result<()> {
    fs::create_dir_all(dst)?;
    for entry in fs::read_dir(src)? {
        let entry = entry?;
        let ty = entry.file_type()?;
        let target = dst.join(entry.file_name());
        if ty.is_dir() {
            copy_dir_recursive(&entry.path(), &target)?;
        } else if ty.is_symlink() {
            let link_target = fs::read_link(entry.path())?;
            if target.exists() || fs::symlink_metadata(&target).is_ok() {
                let _ = fs::remove_file(&target);
            }
            std::os::unix::fs::symlink(link_target, &target)?;
        } else {
            if let Some(p) = target.parent() {
                fs::create_dir_all(p)?;
            }
            fs::copy(entry.path(), &target)?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ledger_atomic_roundtrip() {
        let dir = std::env::temp_dir().join(format!("lerp-up-ledger-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let ledger_path = dir.join("state/lerp/ledger.json");

        let ledger = InstallLedger {
            version: "0.2.0".to_string(),
            previous_version: Some("0.1.0".to_string()),
            prefix: PathBuf::from("/opt/lerp"),
            config_mode: ConfigMode::Isolated,
            profile: Profile::Core,
            user_only: false,
            distro: "arch".to_string(),
            installed_packages: vec!["xorg-xwayland".to_string()],
            installed_files: vec![InstalledFile {
                path: PathBuf::from("/etc/pam.d/lerp-lock"),
                sha256: "deadbeef".to_string(),
            }],
            backup_dir: Some(dir.join("backups/20261202-120000")),
            disabled_units: vec!["dunst.service".to_string()],
            runtime_sha256: Some("aaa".to_string()),
            desktop_sha256: Some("bbb".to_string()),
            assets_sha256: Some("ccc".to_string()),
            greeter_installed: true,
            updated_at: "2026-12-02T12:00:00Z".to_string(),
        };

        ledger.save_atomic(&ledger_path).unwrap();
        let loaded = InstallLedger::load(&ledger_path).unwrap();
        assert_eq!(ledger, loaded);

        // Ensure no stray .tmp files remain
        let parent = ledger_path.parent().unwrap();
        let leftovers: Vec<_> = fs::read_dir(parent)
            .unwrap()
            .filter_map(|e| e.ok())
            .filter(|e| e.file_name().to_string_lossy().contains(".tmp."))
            .collect();
        assert!(leftovers.is_empty());

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn civil_timestamp_format() {
        assert_eq!(format_unix_utc_compact(0), "19700101-000000");
        assert_eq!(format_unix_utc_compact(1_764_676_800), "20251202-120000");
    }
}
