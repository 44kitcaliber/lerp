use crate::fs_ops::atomic_replace_dir;
use crate::ledger::sha256_file;
use ruzstd::decoding::StreamingDecoder;
use serde::Deserialize;
use std::fs::{self, File};
use std::io::{BufReader, Read, Seek};
use std::path::{Path, PathBuf};
use std::sync::{Arc, OnceLock};
use tar::Archive;

static HTTP_AGENT: OnceLock<ureq::Agent> = OnceLock::new();

#[derive(Debug, Clone, Deserialize)]
pub struct Manifest {
    pub version: Option<String>,
    pub runtime: Option<ManifestArtifact>,
    pub desktop: Option<ManifestArtifact>,
    pub assets: Option<ManifestArtifact>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct ManifestArtifact {
    pub url: String,
    pub sha256: Option<String>,
}

fn http_agent() -> &'static ureq::Agent {
    HTTP_AGENT.get_or_init(|| {
        let _ = rustls_rustcrypto::provider().install_default();
        let provider = Arc::new(rustls_rustcrypto::provider());
        ureq::Agent::config_builder()
            .tls_config(
                ureq::tls::TlsConfig::builder()
                    .provider(ureq::tls::TlsProvider::Rustls)
                    .unversioned_rustls_crypto_provider(provider)
                    .build(),
            )
            .build()
            .new_agent()
    })
}

pub fn http_get_bytes(url: &str) -> Result<Vec<u8>, String> {
    let mut resp = http_agent()
        .get(url)
        .header("User-Agent", "lerp-up/0.1")
        .call()
        .map_err(|e| format!("HTTP GET {url} failed: {e}"))?;
    resp.body_mut()
        .with_config()
        .limit(64 * 1024 * 1024)
        .read_to_vec()
        .map_err(|e| format!("failed reading HTTP body from {url}: {e}"))
}

pub fn http_download_file(url: &str, dest: &Path) -> Result<(), String> {
    let mut resp = http_agent()
        .get(url)
        .header("User-Agent", "lerp-up/0.1")
        .call()
        .map_err(|e| format!("HTTP GET {url} failed: {e}"))?;
    let parent = dest
        .parent()
        .ok_or_else(|| format!("download path has no parent: {}", dest.display()))?;
    fs::create_dir_all(parent)
        .map_err(|e| format!("failed to create {}: {e}", parent.display()))?;
    let tmp = parent.join(format!(
        ".{}.part.{}",
        dest.file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("download"),
        std::process::id()
    ));
    let mut out = File::create(&tmp)
        .map_err(|e| format!("failed to create {}: {e}", tmp.display()))?;
    let mut reader = resp.body_mut().as_reader();
    if let Err(e) = std::io::copy(&mut reader, &mut out) {
        let _ = fs::remove_file(&tmp);
        return Err(format!("failed downloading {url}: {e}"));
    }
    drop(out);
    fs::rename(&tmp, dest).map_err(|e| {
        let _ = fs::remove_file(&tmp);
        format!("failed moving {} to {}: {e}", tmp.display(), dest.display())
    })
}

pub fn load_manifest(source: &str) -> Result<(Manifest, Option<PathBuf>), String> {
    if source.starts_with("http://") || source.starts_with("https://") {
        let bytes = http_get_bytes(source)?;
        let manifest: Manifest = serde_json::from_slice(&bytes)
            .map_err(|e| format!("failed to parse manifest from {source}: {e}"))?;
        Ok((manifest, None))
    } else {
        let p = Path::new(source);
        let raw = fs::read_to_string(p)
            .map_err(|e| format!("failed to read manifest {}: {e}", p.display()))?;
        let manifest: Manifest = serde_json::from_str(&raw)
            .map_err(|e| format!("failed to parse manifest {}: {e}", p.display()))?;
        Ok((manifest, p.parent().map(Path::to_path_buf)))
    }
}

fn resolve_local_sha(
    path: &Path,
    manifest_art: Option<&ManifestArtifact>,
) -> Result<Option<String>, String> {
    if let Some(sidecar) = read_sha256_sidecar(path)? {
        return Ok(Some(sidecar));
    }
    Ok(manifest_art.and_then(|a| a.sha256.clone()))
}

pub fn resolve_artifact(
    local: Option<&Path>,
    manifest_art: Option<&ManifestArtifact>,
    manifest_base: Option<&Path>,
    download_dir: &Path,
    kind: &str,
    dry_run: bool,
) -> Result<Option<(PathBuf, Option<String>)>, String> {
    if let Some(p) = local {
        if !p.is_file() {
            return Err(format!("{kind} tarball not found: {}", p.display()));
        }
        let sha = resolve_local_sha(p, manifest_art)?;
        return Ok(Some((p.to_path_buf(), sha)));
    }

    let Some(art) = manifest_art else {
        return Ok(None);
    };

    if art.url.starts_with("http://") || art.url.starts_with("https://") {
        let filename = art
            .url
            .rsplit('/')
            .next()
            .filter(|s| !s.is_empty())
            .unwrap_or(kind);
        let dest = download_dir.join(filename);
        if !dry_run {
            http_download_file(&art.url, &dest)?;
        }
        return Ok(Some((dest, art.sha256.clone())));
    }

    let rel = Path::new(&art.url);
    let resolved = if rel.is_relative() {
        manifest_base.map_or_else(|| rel.to_path_buf(), |b| b.join(rel))
    } else {
        rel.to_path_buf()
    };
    if !resolved.is_file() {
        return Err(format!("{kind} artifact not found: {}", resolved.display()));
    }
    let sha = resolve_local_sha(&resolved, Some(art))?;
    Ok(Some((resolved, sha)))
}

pub fn read_sha256_sidecar(tarball: &Path) -> Result<Option<String>, String> {
    let sidecar_path = PathBuf::from(format!("{}.sha256", tarball.display()));
    if !sidecar_path.is_file() {
        return Ok(None);
    }
    let raw = fs::read_to_string(&sidecar_path)
        .map_err(|e| format!("failed to read {}: {e}", sidecar_path.display()))?;
    let token = raw
        .split_whitespace()
        .next()
        .map(|s| s.to_lowercase())
        .ok_or_else(|| format!("empty sha256 sidecar: {}", sidecar_path.display()))?;
    Ok(Some(token))
}

pub fn verify_sha256(path: &Path, expected: Option<&str>) -> Result<String, String> {
    let actual = sha256_file(path)?;
    if let Some(exp) = expected {
        let exp_norm = exp.trim().to_lowercase();
        if actual != exp_norm {
            return Err(format!(
                "SHA-256 mismatch for {}: expected {exp_norm}, got {actual}",
                path.display()
            ));
        }
    }
    Ok(actual)
}

pub fn unpack_archive_atomic(
    archive: &Path,
    final_dir: &Path,
    post_extract: Option<fn(&Path) -> Result<(), String>>,
) -> Result<(), String> {
    let parent = final_dir
        .parent()
        .ok_or_else(|| format!("target dir has no parent: {}", final_dir.display()))?;
    fs::create_dir_all(parent)
        .map_err(|e| format!("failed to create {}: {e}", parent.display()))?;

    let tmp_dir = parent.join(format!(
        ".{}.tmp.{}",
        final_dir
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("extract"),
        std::process::id()
    ));
    if tmp_dir.exists() {
        let _ = fs::remove_dir_all(&tmp_dir);
    }
    fs::create_dir_all(&tmp_dir)
        .map_err(|e| format!("failed to create {}: {e}", tmp_dir.display()))?;

    let work = (|| -> Result<(), String> {
        extract_archive(archive, &tmp_dir)?;
        if let Some(hook) = post_extract {
            hook(&tmp_dir)?;
        }
        atomic_replace_dir(&tmp_dir, final_dir)
    })();

    if work.is_err() && tmp_dir.exists() {
        let _ = fs::remove_dir_all(&tmp_dir);
    }
    work
}

pub fn extract_archive(archive_path: &Path, dest_dir: &Path) -> Result<(), String> {
    let mut file = File::open(archive_path)
        .map_err(|e| format!("failed to open {}: {e}", archive_path.display()))?;
    let mut magic = [0u8; 4];
    let n = file
        .read(&mut magic)
        .map_err(|e| format!("failed reading {}: {e}", archive_path.display()))?;
    let is_zstd = (n == 4 && magic == [0x28, 0xB5, 0x2F, 0xFD])
        || archive_path.to_string_lossy().ends_with(".zst");
    file.rewind()
        .map_err(|e| format!("failed to rewind {}: {e}", archive_path.display()))?;

    let buf = BufReader::new(file);
    if is_zstd {
        let decoder = StreamingDecoder::new(buf).map_err(|e| {
            format!(
                "failed to initialize zstd decoder for {}: {e}",
                archive_path.display()
            )
        })?;
        unpack_tar_reader(decoder, dest_dir, archive_path)
    } else {
        unpack_tar_reader(buf, dest_dir, archive_path)
    }
}

fn unpack_tar_reader<R: Read>(
    reader: R,
    dest_dir: &Path,
    archive_path: &Path,
) -> Result<(), String> {
    let mut tar = Archive::new(reader);
    tar.set_preserve_permissions(true);
    tar.set_unpack_xattrs(false);
    tar.unpack(dest_dir)
        .map_err(|e| format!("failed to unpack {}: {e}", archive_path.display()))
}
