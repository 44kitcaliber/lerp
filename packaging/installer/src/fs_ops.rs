use crate::distro::PrivilegeElevator;
use crate::ledger::{sha256_bytes, InstalledFile};
use std::fs::{self, File};
use std::io::{self, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;

/// Returns `(real_uid, effective_uid)` parsed from `/proc/self/status`.
pub fn proc_uids() -> Option<(u32, u32)> {
    let status = fs::read_to_string("/proc/self/status").ok()?;
    for line in status.lines() {
        if let Some(rest) = line.strip_prefix("Uid:") {
            let mut cols = rest.split_whitespace();
            let real = cols.next()?.parse::<u32>().ok()?;
            let eff = cols.next()?.parse::<u32>().ok()?;
            return Some((real, eff));
        }
    }
    None
}

pub fn run_elevated_cmd(
    elevator: &PrivilegeElevator,
    program: &str,
    args: &[&str],
) -> Result<(), String> {
    let mut command = match elevator {
        PrivilegeElevator::Root => {
            let mut c = Command::new(program);
            c.args(args);
            c
        }
        PrivilegeElevator::Tool(tool) => {
            let mut c = Command::new(tool);
            c.arg(program);
            c.args(args);
            c
        }
        PrivilegeElevator::None => {
            return Err(format!(
                "root privilege required to run `{program} {}`, but no sudo/doas/pkexec found",
                args.join(" ")
            ));
        }
    };

    let status = command
        .status()
        .map_err(|e| format!("failed to execute `{program}`: {e}"))?;
    if !status.success() {
        return Err(format!(
            "command `{program} {}` exited with status {}",
            args.join(" "),
            status
        ));
    }
    Ok(())
}

pub fn ensure_dir_writable(dir: &Path, elevator: &PrivilegeElevator) -> Result<(), String> {
    if fs::create_dir_all(dir).is_ok() {
        let probe_file = dir.join(format!(".lerp-write-test.{}", std::process::id()));
        if File::create(&probe_file).is_ok() {
            let _ = fs::remove_file(&probe_file);
            return Ok(());
        }
    }
    match elevator {
        PrivilegeElevator::Root => {
            fs::create_dir_all(dir).map_err(|e| format!("failed to create {}: {e}", dir.display()))
        }
        PrivilegeElevator::Tool(_) => {
            let dir_str = dir.to_string_lossy();
            run_elevated_cmd(elevator, "mkdir", &["-p", &dir_str])?;
            if let Some((real_uid, _)) = proc_uids() {
                let uid_str = real_uid.to_string();
                run_elevated_cmd(elevator, "chown", &[&uid_str, &dir_str])?;
            }
            Ok(())
        }
        PrivilegeElevator::None => Err(format!(
            "directory {} is not writable and no privilege elevator is available",
            dir.display()
        )),
    }
}

fn temp_sibling<'a>(dest: &'a Path, fallback_name: &str) -> Result<(&'a Path, PathBuf), String> {
    let parent = dest
        .parent()
        .ok_or_else(|| format!("path has no parent: {}", dest.display()))?;
    let name = dest
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or(fallback_name);
    let tmp = parent.join(format!(".{name}.tmp.{}", std::process::id()));
    Ok((parent, tmp))
}

pub fn atomic_write_file(dest: &Path, contents: &[u8], mode: Option<u32>) -> Result<(), String> {
    let (parent, tmp) = temp_sibling(dest, "file")?;
    fs::create_dir_all(parent)
        .map_err(|e| format!("failed to create {}: {e}", parent.display()))?;

    let write_res = (|| -> io::Result<()> {
        let mut file = File::create(&tmp)?;
        file.write_all(contents)?;
        file.sync_all()?;
        drop(file);
        if let Some(m) = mode {
            let mut perms = fs::metadata(&tmp)?.permissions();
            perms.set_mode(m);
            fs::set_permissions(&tmp, perms)?;
        }
        fs::rename(&tmp, dest)?;
        Ok(())
    })();

    if let Err(e) = write_res {
        let _ = fs::remove_file(&tmp);
        return Err(format!("failed to write {}: {e}", dest.display()));
    }
    Ok(())
}

pub fn install_elevated_file(
    dest: &Path,
    contents: &[u8],
    mode: u32,
    elevator: &PrivilegeElevator,
) -> Result<InstalledFile, String> {
    let sha = sha256_bytes(contents);
    if atomic_write_file(dest, contents, Some(mode)).is_ok() {
        return Ok(InstalledFile {
            path: dest.to_path_buf(),
            sha256: sha,
        });
    }

    let tmp_stage = std::env::temp_dir().join(format!(
        "lerp-up-stage-{}-{}",
        dest.file_name().and_then(|n| n.to_str()).unwrap_or("file"),
        std::process::id()
    ));
    fs::write(&tmp_stage, contents)
        .map_err(|e| format!("failed to stage {}: {e}", dest.display()))?;
    let mode_str = format!("{mode:04o}");
    let res = run_elevated_cmd(
        elevator,
        "install",
        &[
            "-Dm",
            &mode_str,
            &tmp_stage.to_string_lossy(),
            &dest.to_string_lossy(),
        ],
    );
    let _ = fs::remove_file(&tmp_stage);
    res?;
    Ok(InstalledFile {
        path: dest.to_path_buf(),
        sha256: sha,
    })
}

pub fn remove_path_with_elevation(path: &Path, elevator: &PrivilegeElevator) -> Result<(), String> {
    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == io::ErrorKind::PermissionDenied => {
            let p = path.to_string_lossy();
            run_elevated_cmd(elevator, "rm", &["-f", &p])
        }
        Err(e) => Err(format!("failed to remove {}: {e}", path.display())),
    }
}

pub fn remove_dir_with_elevation(path: &Path, elevator: &PrivilegeElevator) -> Result<(), String> {
    match fs::remove_dir_all(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == io::ErrorKind::PermissionDenied => {
            let p = path.to_string_lossy();
            run_elevated_cmd(elevator, "rm", &["-rf", &p])
        }
        Err(e) => Err(format!("failed to remove {}: {e}", path.display())),
    }
}

pub fn atomic_symlink(target: &Path, link_path: &Path) -> Result<(), String> {
    let (parent, tmp) = temp_sibling(link_path, "link")?;
    fs::create_dir_all(parent)
        .map_err(|e| format!("failed to create {}: {e}", parent.display()))?;
    if fs::symlink_metadata(&tmp).is_ok() {
        let _ = fs::remove_file(&tmp);
    }
    std::os::unix::fs::symlink(target, &tmp).map_err(|e| {
        format!(
            "failed to create symlink {} -> {}: {e}",
            tmp.display(),
            target.display()
        )
    })?;
    fs::rename(&tmp, link_path).map_err(|e| {
        let _ = fs::remove_file(&tmp);
        format!(
            "failed to atomically replace symlink {}: {e}",
            link_path.display()
        )
    })
}

pub fn atomic_replace_dir(tmp_dir: &Path, final_dir: &Path) -> Result<(), String> {
    let backup_old = final_dir.with_extension(format!("old.{}", std::process::id()));
    match fs::symlink_metadata(final_dir) {
        Ok(meta) if meta.file_type().is_symlink() => {
            fs::remove_file(final_dir).map_err(|e| e.to_string())?;
        }
        Ok(_) => {
            fs::rename(final_dir, &backup_old).map_err(|e| {
                format!(
                    "failed to move aside existing {}: {e}",
                    final_dir.display()
                )
            })?;
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => {}
        Err(e) => return Err(format!("failed to stat {}: {e}", final_dir.display())),
    }
    if let Err(e) = fs::rename(tmp_dir, final_dir) {
        if fs::symlink_metadata(&backup_old).is_ok() {
            let _ = fs::rename(&backup_old, final_dir);
        }
        return Err(format!(
            "failed to rename {} -> {}: {e}",
            tmp_dir.display(),
            final_dir.display()
        ));
    }
    if backup_old.exists() {
        let _ = fs::remove_dir_all(&backup_old);
    }
    Ok(())
}
