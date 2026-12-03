use crate::ledger::{copy_dir_recursive, ConfigMode};
use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};

pub const USER_BLOCK_START: &str = "# >>> Lerp user block";
pub const USER_BLOCK_END: &str = "# <<< Lerp user block";

#[derive(Debug, Clone, Serialize, Deserialize)]
struct BackupRecord {
    backup_rel: PathBuf,
    original_dest: PathBuf,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct BackupManifest {
    records: Vec<BackupRecord>,
}

/// Preserves user customizations inside `# >>> Lerp user block` ... `# <<< Lerp user block`.
/// Returns `None` if the existing file does not contain both markers in order (caller writes `.new`).
pub fn merge_user_block(existing: &str, new_template: &str) -> Option<String> {
    let (es, ee) = find_marked_span(existing)?;
    let existing_block = &existing[es..ee];

    if let Some((start_idx, end_idx)) = find_marked_span(new_template) {
        let mut out = String::with_capacity(new_template.len() + existing_block.len());
        out.push_str(&new_template[..start_idx]);
        out.push_str(existing_block);
        out.push_str(&new_template[end_idx..]);
        Some(out)
    } else {
        let mut out = new_template.to_string();
        if !out.ends_with('\n') && !out.is_empty() {
            out.push('\n');
        }
        if !out.is_empty() {
            out.push('\n');
        }
        out.push_str(existing_block);
        if !out.ends_with('\n') {
            out.push('\n');
        }
        Some(out)
    }
}

fn find_marked_span(text: &str) -> Option<(usize, usize)> {
    let start_line_pos = text.find(USER_BLOCK_START)?;
    let line_start = text[..start_line_pos]
        .rfind('\n')
        .map_or(0, |idx| idx + 1);
    let after_start = start_line_pos + USER_BLOCK_START.len();
    let end_marker_rel = text[after_start..].find(USER_BLOCK_END)?;
    let end_marker_pos = after_start + end_marker_rel;
    let line_end = text[end_marker_pos..]
        .find('\n')
        .map_or(text.len(), |idx| end_marker_pos + idx + 1);
    Some((line_start, line_end))
}

pub fn sync_desktop_configs(
    desktop_dir: &Path,
    config_home: &Path,
    data_home: &Path,
    config_mode: ConfigMode,
    backup_root: &Path,
) -> Result<bool, String> {
    let mut records = Vec::new();
    let mut files_to_sync: Vec<(PathBuf, PathBuf, bool)> = Vec::new();

    for (src_sub, is_config) in [
        ("config", true),
        (".config", true),
        ("share", false),
        (".local/share", false),
    ] {
        let root = desktop_dir.join(src_sub);
        if root.is_dir() {
            collect_files_recursive(&root, &root, &mut |rel, src_file| {
                let is_hypr =
                    is_config && rel.components().next().is_some_and(|c| c.as_os_str() == "hypr");
                let dest = if is_config {
                    if is_hypr && config_mode == ConfigMode::Isolated {
                        config_home.join("lerp").join(rel)
                    } else {
                        config_home.join(rel)
                    }
                } else {
                    data_home.join(rel)
                };
                files_to_sync.push((src_file.to_path_buf(), dest, is_hypr));
            })?;
        }
    }

    if !desktop_dir.join("config").exists() && !desktop_dir.join(".config").exists() {
        for top in ["hypr", "lerp"] {
            let root = desktop_dir.join(top);
            if root.is_dir() {
                collect_files_recursive(&root, &root, &mut |rel, src_file| {
                    let is_hypr = top == "hypr";
                    let dest = if is_hypr && config_mode == ConfigMode::Isolated {
                        config_home.join("lerp/hypr").join(rel)
                    } else {
                        config_home.join(top).join(rel)
                    };
                    files_to_sync.push((src_file.to_path_buf(), dest, is_hypr));
                })?;
            }
        }
    }

    let mut backup_idx = 0usize;
    for (src, dest, is_hypr) in files_to_sync {
        if let Some(parent) = dest.parent() {
            fs::create_dir_all(parent)
                .map_err(|e| format!("failed to create {}: {e}", parent.display()))?;
        }

        if dest.exists() {
            let rel_backup = if let Ok(r) = dest.strip_prefix(config_home) {
                PathBuf::from("config").join(r)
            } else if let Ok(r) = dest.strip_prefix(data_home) {
                PathBuf::from("data").join(r)
            } else {
                backup_idx += 1;
                PathBuf::from(format!("misc/{backup_idx}"))
            };
            let backup_dest = backup_root.join(&rel_backup);
            if let Some(bp) = backup_dest.parent() {
                fs::create_dir_all(bp)
                    .map_err(|e| format!("failed to create {}: {e}", bp.display()))?;
            }
            fs::copy(&dest, &backup_dest).map_err(|e| {
                format!(
                    "failed to backup {} -> {}: {e}",
                    dest.display(),
                    backup_dest.display()
                )
            })?;
            records.push(BackupRecord {
                backup_rel: rel_backup,
                original_dest: dest.clone(),
            });

            if is_hypr && config_mode == ConfigMode::Merge {
                if let (Ok(existing_str), Ok(new_str)) =
                    (fs::read_to_string(&dest), fs::read_to_string(&src))
                {
                    if let Some(merged) = merge_user_block(&existing_str, &new_str) {
                        fs::write(&dest, merged).map_err(|e| {
                            format!("failed to write merged {}: {e}", dest.display())
                        })?;
                    } else {
                        let new_path = PathBuf::from(format!("{}.new", dest.display()));
                        fs::copy(&src, &new_path).map_err(|e| {
                            format!("failed to write {}: {e}", new_path.display())
                        })?;
                    }
                    continue;
                }
            }
        }

        fs::copy(&src, &dest).map_err(|e| {
            format!("failed to copy {} -> {}: {e}", src.display(), dest.display())
        })?;
    }

    if !records.is_empty() {
        let manifest = BackupManifest { records };
        let json = serde_json::to_string_pretty(&manifest)
            .map_err(|e| format!("failed to serialize backup manifest: {e}"))?;
        fs::write(backup_root.join("backup-manifest.json"), json)
            .map_err(|e| format!("failed to write backup-manifest.json: {e}"))?;
        Ok(true)
    } else {
        Ok(false)
    }
}

fn collect_files_recursive<F: FnMut(&Path, &Path)>(
    root: &Path,
    cur: &Path,
    cb: &mut F,
) -> Result<(), String> {
    let entries = fs::read_dir(cur)
        .map_err(|e| format!("failed to read {}: {e}", cur.display()))?;
    for entry in entries {
        let entry = entry.map_err(|e| e.to_string())?;
        let path = entry.path();
        let ty = entry.file_type().map_err(|e| e.to_string())?;
        if ty.is_dir() {
            collect_files_recursive(root, &path, cb)?;
        } else if ty.is_file() {
            let rel = path.strip_prefix(root).map_err(|e| e.to_string())?;
            cb(rel, &path);
        }
    }
    Ok(())
}

pub fn restore_backup_snapshot(
    backup_root: &Path,
    config_home: &Path,
    data_home: &Path,
) -> Result<(), String> {
    let manifest_path = backup_root.join("backup-manifest.json");
    if manifest_path.is_file() {
        let raw = fs::read_to_string(&manifest_path)
            .map_err(|e| format!("failed to read {}: {e}", manifest_path.display()))?;
        let manifest: BackupManifest = serde_json::from_str(&raw)
            .map_err(|e| format!("failed to parse {}: {e}", manifest_path.display()))?;
        for rec in manifest.records {
            let src = backup_root.join(&rec.backup_rel);
            if src.is_file() {
                if let Some(p) = rec.original_dest.parent() {
                    fs::create_dir_all(p)
                        .map_err(|e| format!("failed to create {}: {e}", p.display()))?;
                }
                fs::copy(&src, &rec.original_dest).map_err(|e| {
                    format!(
                        "failed to restore {} -> {}: {e}",
                        src.display(),
                        rec.original_dest.display()
                    )
                })?;
            }
        }
        return Ok(());
    }

    if backup_root.join("config").is_dir() {
        copy_dir_recursive(&backup_root.join("config"), config_home)
            .map_err(|e| format!("failed to restore config backup: {e}"))?;
    }
    if backup_root.join("data").is_dir() {
        copy_dir_recursive(&backup_root.join("data"), data_home)
            .map_err(|e| format!("failed to restore data backup: {e}"))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn merge_user_block_preserves_markers_or_falls_back_to_none() {
        let existing = "\
# header
monitor=,preferred,auto,1

# >>> Lerp user block
bind = SUPER, Return, exec, kitty
# <<< Lerp user block

# trailing
";
        let template_with_markers = "\
# new lerp template v2
monitor=,preferred,auto,1.25

# >>> Lerp user block
# default placeholder
# <<< Lerp user block
";
        let merged = merge_user_block(existing, template_with_markers).expect("markers present");
        assert!(merged.contains("monitor=,preferred,auto,1.25"));
        assert!(merged.contains("bind = SUPER, Return, exec, kitty"));
        assert!(!merged.contains("# default placeholder"));

        let template_without_markers = "# new template without markers\nanimation = on\n";
        let appended =
            merge_user_block(existing, template_without_markers).expect("markers in existing");
        assert!(appended.contains("animation = on"));
        assert!(appended.contains("bind = SUPER, Return, exec, kitty"));

        let no_markers = "monitor=,preferred,auto,1\n";
        assert_eq!(merge_user_block(no_markers, template_with_markers), None);
    }
}
