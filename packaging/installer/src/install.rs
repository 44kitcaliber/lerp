use crate::archive::{
    http_get_bytes, load_manifest, resolve_artifact, unpack_archive_atomic, verify_sha256, Manifest,
};
use crate::codecs::{self, CodecAction};
use crate::config_sync::{restore_backup_snapshot, sync_desktop_configs};
use crate::distro::{
    detect_privilege_elevator, detect_vm, find_cmd_in_path, is_usr_read_only, probe_system,
    PrivilegeElevator, ProbeReport, SelinuxMode,
};
use crate::fs_ops::{
    atomic_symlink, atomic_write_file, ensure_dir_writable, install_elevated_file,
    remove_dir_with_elevation, remove_path_with_elevation, run_elevated_cmd,
};
use crate::ledger::{
    home_dir, sha256_file, utc_timestamp_compact, utc_timestamp_iso, xdg_config_home,
    xdg_data_home, xdg_state_home, ConfigMode, InstallLedger, InstalledFile,
};
use crate::packages::{format_gpu_vendors, DistroSpec, PackagesCatalog, Profile};
use crate::session::{
    ensure_gsr_kms_cap, gsr_needs_cap_sys_admin, install_pam_config, install_session_script,
    install_user_portal_wiring, install_wayland_desktop_entry, run_restorecon, GSR_KMS_SERVER_PATH,
};
use std::collections::HashSet;
use std::fs;
use std::io::{self, IsTerminal, Write};
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Debug, Clone)]
pub struct InstallPaths {
    pub prefix: PathBuf,
    pub ledger_path: PathBuf,
    pub state_dir: PathBuf,
    pub config_home: PathBuf,
    pub data_home: PathBuf,
    pub local_bin_dir: PathBuf,
    pub wallpapers_dir: PathBuf,
    pub etc_pam_dir: PathBuf,
    pub sys_bin_dir: PathBuf,
    pub sys_sessions_dir: PathBuf,
    pub gsr_kms_server_path: Option<PathBuf>,
    pub usr_read_only_override: Option<bool>,
    pub run_fc_cache: bool,
}

impl InstallPaths {
    pub fn from_env(prefix: PathBuf) -> Result<Self, String> {
        let home = home_dir()?;
        let state_dir = xdg_state_home()?.join("lerp");
        Ok(Self {
            prefix,
            ledger_path: state_dir.join("ledger.json"),
            state_dir,
            config_home: xdg_config_home()?,
            data_home: xdg_data_home()?,
            local_bin_dir: home.join(".local/bin"),
            wallpapers_dir: home.join("Pictures/Wallpapers"),
            etc_pam_dir: PathBuf::from("/etc/pam.d"),
            sys_bin_dir: PathBuf::from("/usr/local/bin"),
            sys_sessions_dir: PathBuf::from("/usr/share/wayland-sessions"),
            gsr_kms_server_path: Some(PathBuf::from(GSR_KMS_SERVER_PATH)),
            usr_read_only_override: None,
            run_fc_cache: true,
        })
    }

    #[cfg(test)]
    pub fn for_test(root: &Path, prefix: PathBuf) -> Self {
        let state_dir = root.join("state/lerp");
        Self {
            prefix,
            ledger_path: state_dir.join("ledger.json"),
            state_dir,
            config_home: root.join("config"),
            data_home: root.join("data"),
            local_bin_dir: root.join(".local/bin"),
            wallpapers_dir: root.join("Pictures/Wallpapers"),
            etc_pam_dir: root.join("etc/pam.d"),
            sys_bin_dir: root.join("usr/local/bin"),
            sys_sessions_dir: root.join("usr/share/wayland-sessions"),
            gsr_kms_server_path: None,
            usr_read_only_override: Some(false),
            run_fc_cache: false,
        }
    }

    fn is_usr_read_only(&self) -> bool {
        self.usr_read_only_override
            .unwrap_or_else(is_usr_read_only)
    }
}

#[derive(Debug, Clone, clap::Args)]
pub struct InstallOptions {
    /// Path to local lerp-runtime tarball (.tar.zst or .tar)
    #[arg(long)]
    pub local_runtime: Option<PathBuf>,

    /// Path to local lerp-desktop tarball (.tar.zst or .tar)
    #[arg(long)]
    pub local_desktop: Option<PathBuf>,

    /// Path to local lerp-assets tarball (.tar.zst or .tar)
    #[arg(long)]
    pub local_assets: Option<PathBuf>,

    /// Path to local AppleColorEmoji.ttf font file
    #[arg(long)]
    pub local_apple_emoji: Option<PathBuf>,

    /// Path or HTTP(S) URL to release manifest JSON
    #[arg(long)]
    pub manifest: Option<String>,

    /// Release version label
    #[arg(long, default_value = "dev")]
    pub version: String,

    /// Installation prefix (defaults to /opt/lerp, or ~/.local/share/lerp with --user-only)
    #[arg(long)]
    pub prefix: Option<PathBuf>,

    /// Install into user directories only without system PAM/session files
    #[arg(long)]
    pub user_only: bool,

    /// Host package profile
    #[arg(long, value_enum, default_value_t = Profile::Core)]
    pub profile: Profile,

    /// Desktop configuration sync mode
    #[arg(long, value_enum, default_value_t = ConfigMode::Isolated)]
    pub config_mode: ConfigMode,

    /// Skip installing missing host packages
    #[arg(long)]
    pub skip_packages: bool,

    /// Skip installing PAM and Wayland session files
    #[arg(long)]
    pub skip_session: bool,

    /// Opt in to third-party hardware H.264/HEVC codecs (Packman on openSUSE, RPM Fusion Free on Fedora)
    #[arg(long)]
    pub codecs: bool,

    /// Install the Lerp login screen (greetd greeter)
    #[arg(long)]
    pub greeter: bool,

    /// Print planned actions without modifying the system
    #[arg(long)]
    pub dry_run: bool,

    /// Assume yes for confirmation prompts
    #[arg(long, short = 'y')]
    pub yes: bool,
}

#[derive(Debug, Clone, clap::Args)]
pub struct UpdateOptions {
    /// Path to local lerp-runtime tarball (.tar.zst or .tar)
    #[arg(long)]
    pub local_runtime: Option<PathBuf>,

    /// Path to local lerp-desktop tarball (.tar.zst or .tar)
    #[arg(long)]
    pub local_desktop: Option<PathBuf>,

    /// Path to local lerp-assets tarball (.tar.zst or .tar)
    #[arg(long)]
    pub local_assets: Option<PathBuf>,

    /// Path to local AppleColorEmoji.ttf font file
    #[arg(long)]
    pub local_apple_emoji: Option<PathBuf>,

    /// Path or HTTP(S) URL to release manifest JSON
    #[arg(long)]
    pub manifest: Option<String>,

    /// Target release version label
    #[arg(long)]
    pub version: Option<String>,

    /// Print planned actions without modifying the system
    #[arg(long)]
    pub dry_run: bool,

    /// Assume yes for confirmation prompts
    #[arg(long, short = 'y')]
    pub yes: bool,
}

type ResolvedArtifact = (PathBuf, Option<String>);

struct ReleaseInputs {
    manifest: Option<Manifest>,
    runtime: Option<ResolvedArtifact>,
    desktop: Option<ResolvedArtifact>,
    assets: Option<ResolvedArtifact>,
}

struct InstallPlan<'a> {
    opts: &'a InstallOptions,
    paths: &'a InstallPaths,
    distro_key: &'a str,
    distro_spec: &'a DistroSpec,
    probe: &'a ProbeReport,
    version: &'a str,
    missing_packages: &'a [String],
    codec_action: CodecAction,
    runtime_input: Option<&'a ResolvedArtifact>,
    desktop_input: Option<&'a ResolvedArtifact>,
    assets_input: Option<&'a ResolvedArtifact>,
}

pub fn default_prefix(user_only: bool) -> Result<PathBuf, String> {
    if user_only {
        Ok(xdg_data_home()?.join("lerp"))
    } else {
        Ok(PathBuf::from("/opt/lerp"))
    }
}

pub fn run_install(opts: InstallOptions) -> Result<(), String> {
    let catalog = PackagesCatalog::load_embedded()?;
    let probe = probe_system(&catalog)?;
    let prefix = match opts.prefix.clone() {
        Some(p) => p,
        None => default_prefix(opts.user_only)?,
    };
    let paths = InstallPaths::from_env(prefix)?;
    run_install_with_context(&opts, &paths, &catalog, &probe)
}

pub fn run_install_with_context(
    opts: &InstallOptions,
    paths: &InstallPaths,
    catalog: &PackagesCatalog,
    probe: &ProbeReport,
) -> Result<(), String> {
    let distro_key = probe.distro_key.as_deref().ok_or_else(|| {
        format!(
            "unsupported Linux distribution: id='{}', id_like={:?}",
            probe.os_release.id, probe.os_release.id_like
        )
    })?;
    let distro_spec = catalog
        .distro(distro_key)
        .ok_or_else(|| format!("missing distro spec for {distro_key}"))?;

    let inputs = resolve_release_inputs(
        opts.manifest.as_deref(),
        opts.local_runtime.as_deref(),
        opts.local_desktop.as_deref(),
        opts.local_assets.as_deref(),
        &paths.state_dir.join("downloads"),
        opts.dry_run,
    )?;

    if let Some(ref emoji_path) = opts.local_apple_emoji {
        if !emoji_path.is_file() {
            return Err(format!(
                "AppleColorEmoji font not found: {}",
                emoji_path.display()
            ));
        }
    }

    let version = if opts.version == "dev" {
        inputs
            .manifest
            .as_ref()
            .and_then(|m| m.version.clone())
            .unwrap_or_else(|| opts.version.clone())
    } else {
        opts.version.clone()
    };

    let missing_packages = if opts.skip_packages {
        Vec::new()
    } else {
        compute_missing_packages(probe, catalog, distro_key, distro_spec, opts.profile)
    };
    let codec_action = if opts.skip_packages {
        CodecAction::NotNeeded
    } else {
        codecs::decide_action(distro_key, opts.codecs, opts.yes, can_prompt_interactive())
    };

    if opts.dry_run {
        print_install_plan(&InstallPlan {
            opts,
            paths,
            distro_key,
            distro_spec,
            probe,
            version: &version,
            missing_packages: &missing_packages,
            codec_action,
            runtime_input: inputs.runtime.as_ref(),
            desktop_input: inputs.desktop.as_ref(),
            assets_input: inputs.assets.as_ref(),
        });
        return Ok(());
    }

    if !missing_packages.is_empty() && !opts.yes {
        confirm_or_abort(&format!(
            "Install {} missing host package(s) via {}? ({})",
            missing_packages.len(),
            distro_spec.package_manager,
            missing_packages.join(" ")
        ))?;
    }

    let mut installed_packages = Vec::new();
    if !missing_packages.is_empty() {
        if distro_key == "fedora" && missing_packages.iter().any(|p| p == "ghostty") {
            enable_fedora_ghostty_copr(probe)?;
        }
        let mut defer_apt_ghostty = false;
        let mut pkgs_for_pm: Vec<String> = if matches!(distro_key, "ubuntu" | "debian")
            && missing_packages.iter().any(|p| p == "ghostty")
        {
            defer_apt_ghostty = true;
            missing_packages
                .iter()
                .filter(|p| p.as_str() != "ghostty")
                .cloned()
                .collect()
        } else {
            missing_packages.clone()
        };

        // On openSUSE, libva-nvidia-driver may not exist in default repo-oss unless a non-free/OBS repo is enabled.
        if distro_key == "opensuse" && pkgs_for_pm.iter().any(|p| p == "libva-nvidia-driver")
            && !is_zypper_package_available("libva-nvidia-driver")
        {
            eprintln!(
                "Note: libva-nvidia-driver is not available in currently enabled openSUSE repos; skipping (enable the NVIDIA/non-free repo if you need NVIDIA VA-API)."
            );
            pkgs_for_pm.retain(|p| p != "libva-nvidia-driver");
        }

        if !pkgs_for_pm.is_empty() {
            install_host_packages(distro_spec, &pkgs_for_pm, &probe.privilege_elevator)?;
            installed_packages.extend(pkgs_for_pm);
        }
        if defer_apt_ghostty {
            install_apt_ghostty(probe, &paths.state_dir.join("downloads"))?;
            installed_packages.push("ghostty".to_string());
        }
    }

    let mut show_codec_followup = false;
    match codec_action {
        CodecAction::NotNeeded => {}
        CodecAction::Enable => codecs::enable_distro_codecs(distro_key, probe)?,
        CodecAction::PromptInteractive => {
            if let Some(prompt) = codecs::interactive_prompt(distro_key) {
                if confirm_optional(prompt)? {
                    codecs::enable_distro_codecs(distro_key, probe)?;
                } else {
                    show_codec_followup = true;
                }
            }
        }
        CodecAction::SkipWithHint => show_codec_followup = true,
    }

    let mut installed_files = Vec::new();
    let mut runtime_sha256 = None;
    let mut desktop_sha256 = None;
    let mut assets_sha256 = None;

    if let Some((rt_path, expected_sha)) = inputs.runtime {
        let actual_sha = verify_sha256(&rt_path, expected_sha.as_deref())?;
        ensure_dir_writable(&paths.prefix, &probe.privilege_elevator)?;
        deploy_runtime_layer(&rt_path, paths, &version, &mut installed_files)?;
        runtime_sha256 = Some(actual_sha);
    }

    let mut backup_dir_used: Option<PathBuf> = None;
    if let Some((dt_path, expected_sha)) = inputs.desktop {
        let actual_sha = verify_sha256(&dt_path, expected_sha.as_deref())?;
        ensure_dir_writable(&paths.prefix, &probe.privilege_elevator)?;
        backup_dir_used = deploy_desktop_layer(
            &dt_path,
            paths,
            &version,
            opts.config_mode,
            &mut installed_files,
        )?;
        desktop_sha256 = Some(actual_sha);
    }

    let mut fonts_updated = false;
    if let Some((assets_path, expected_sha)) = inputs.assets {
        let actual_sha = verify_sha256(&assets_path, expected_sha.as_deref())?;
        ensure_dir_writable(&paths.prefix, &probe.privilege_elevator)?;
        deploy_assets_layer(&assets_path, paths, &version, &mut installed_files)?;
        assets_sha256 = Some(actual_sha);
        fonts_updated = true;
    }

    if let Some(ref emoji_path) = opts.local_apple_emoji {
        install_apple_emoji(emoji_path, &paths.data_home, &mut installed_files)?;
        fonts_updated = true;
    }

    if fonts_updated {
        refresh_fontconfig_cache(paths.run_fc_cache);
    }

    if let Some(vm_name) = detect_vm() {
        if seed_vm_shell_defaults(&paths.config_home)? {
            println!(
                "Detected virtual machine ({vm_name}): applied lite visual defaults (switch anytime in Lerp Settings)."
            );
        }
    }

    record_user_portal_files(paths, &mut installed_files)?;

    if !opts.user_only && !opts.skip_session {
        let mut system_files = Vec::new();
        let pam_file = install_pam_config(
            &paths.etc_pam_dir,
            &distro_spec.pam_auth_include,
            &probe.privilege_elevator,
        )?;
        system_files.push(pam_file);

        if paths.is_usr_read_only() {
            eprintln!(
                "Warning: /usr is read-only (immutable OS). Skipping /usr/local/bin/hyprlerp-session and /usr/share/wayland-sessions/hyprlerp.desktop."
            );
            eprintln!(
                "Guidance: re-run with --user-only or configure your display manager / ~/.local/bin/hyprlerp-session manually."
            );
        } else {
            let session_script = install_session_script(
                &paths.sys_bin_dir,
                &paths.prefix,
                opts.config_mode,
                &probe.privilege_elevator,
            )?;
            system_files.push(session_script);

            let desktop_entry = install_wayland_desktop_entry(
                &paths.sys_sessions_dir,
                &paths.sys_bin_dir.join("hyprlerp-session"),
                &probe.privilege_elevator,
            )?;
            system_files.push(desktop_entry);

            if matches!(probe.selinux, SelinuxMode::Enforcing | SelinuxMode::Permissive) {
                run_restorecon(&system_files, &probe.privilege_elevator);
            }

            if let Some(ref gsr_path) = paths.gsr_kms_server_path {
                if let Err(e) = ensure_gsr_kms_cap(gsr_path, &probe.privilege_elevator) {
                    eprintln!(
                        "Warning: could not set cap_sys_admin+ep on {} ({e}); Lerp will use wf-recorder without root prompts.",
                        gsr_path.display()
                    );
                }
            }
        }

        for f in system_files {
            record_installed_file(&mut installed_files, f);
        }
    }

    let mut greeter_installed = false;
    let mut show_greeter_followup = false;
    let greeter_script = paths
        .prefix
        .join("releases")
        .join(&version)
        .join("desktop/share/lerp/greeter/scripts/install.sh");
    let greeter_theme = paths
        .prefix
        .join("releases")
        .join(&version)
        .join("desktop/config/quickshell/LerpGreeter");
    if !opts.user_only
        && !opts.skip_session
        && !paths.is_usr_read_only()
        && greeter_script.is_file()
    {
        let want_greeter = if opts.greeter {
            true
        } else if !opts.yes && can_prompt_interactive() {
            confirm_optional("Install Lerp login screen (greetd greeter)?")?
        } else {
            show_greeter_followup = true;
            false
        };
        if want_greeter {
            install_bundled_greeter(
                &greeter_script,
                &greeter_theme,
                distro_spec,
                opts.skip_packages,
                &probe.privilege_elevator,
                &mut installed_packages,
            )?;
            greeter_installed = true;
        }
    }

    let previous_version = InstallLedger::load(&paths.ledger_path)
        .ok()
        .map(|old| old.version)
        .filter(|prev| prev != &version);

    let ledger = InstallLedger {
        version,
        previous_version,
        prefix: paths.prefix.clone(),
        config_mode: opts.config_mode,
        profile: opts.profile,
        user_only: opts.user_only,
        distro: distro_key.to_string(),
        installed_packages,
        installed_files,
        backup_dir: backup_dir_used,
        disabled_units: Vec::new(),
        runtime_sha256,
        desktop_sha256,
        assets_sha256,
        greeter_installed,
        updated_at: utc_timestamp_iso(),
    };
    ledger.save_atomic(&paths.ledger_path)?;

    println!("Lerp {} installed at {}", ledger.version, paths.prefix.display());
    if show_codec_followup {
        if let Some(note) = codecs::followup_note(distro_key) {
            println!("{note}");
        }
    }
    if show_greeter_followup {
        println!("Tip: pass --greeter to also install the Lerp login screen (greetd).");
    }
    Ok(())
}

pub fn run_update(opts: UpdateOptions) -> Result<(), String> {
    let ledger_path = InstallLedger::default_path()?;
    let ledger = InstallLedger::load(&ledger_path).map_err(|_| {
        format!(
            "no existing installation ledger found at {} (run `lerp-up install` first)",
            ledger_path.display()
        )
    })?;
    let paths = InstallPaths::from_env(ledger.prefix.clone())?;
    let elevator = detect_privilege_elevator();
    run_update_with_context(&opts, &paths, &elevator)
}

pub fn run_update_with_context(
    opts: &UpdateOptions,
    paths: &InstallPaths,
    elevator: &PrivilegeElevator,
) -> Result<(), String> {
    let old_ledger = InstallLedger::load(&paths.ledger_path)?;
    let inputs = resolve_release_inputs(
        opts.manifest.as_deref(),
        opts.local_runtime.as_deref(),
        opts.local_desktop.as_deref(),
        opts.local_assets.as_deref(),
        &paths.state_dir.join("downloads"),
        opts.dry_run,
    )?;

    if let Some(ref emoji_path) = opts.local_apple_emoji {
        if !emoji_path.is_file() {
            return Err(format!(
                "AppleColorEmoji font not found: {}",
                emoji_path.display()
            ));
        }
    }

    let new_version = opts
        .version
        .clone()
        .or_else(|| inputs.manifest.as_ref().and_then(|m| m.version.clone()))
        .unwrap_or_else(|| format!("{}-next", old_ledger.version));

    let existing_runtime_dir = resolve_active_runtime_dir(&paths.prefix, &old_ledger.version);
    let mut reuse_runtime = false;
    let mut new_runtime_sha = old_ledger.runtime_sha256.clone();

    if let Some((ref rt_path, ref expected_sha)) = inputs.runtime {
        let actual_sha = verify_sha256(rt_path, expected_sha.as_deref())?;
        if old_ledger.runtime_sha256.as_deref() == Some(actual_sha.as_str())
            && existing_runtime_dir.is_some()
        {
            reuse_runtime = true;
        }
        new_runtime_sha = Some(actual_sha);
    } else if existing_runtime_dir.is_some() {
        reuse_runtime = true;
    }

    if opts.dry_run {
        println!("Dry-run update plan:");
        println!("  Current version:  {}", old_ledger.version);
        println!("  Target version:   {new_version}");
        println!("  Prefix:           {}", paths.prefix.display());
        if reuse_runtime {
            println!(
                "  Runtime layer:    REUSE existing runtime (SHA-256 unchanged, skipping extraction)"
            );
        } else if let Some((ref p, _)) = inputs.runtime {
            println!(
                "  Runtime layer:    extract {} -> {}/releases/{new_version}/runtime",
                p.display(),
                paths.prefix.display()
            );
        } else {
            println!("  Runtime layer:    none");
        }
        if let Some((ref p, _)) = inputs.desktop {
            println!(
                "  Desktop layer:    extract {} -> {}/releases/{new_version}/desktop",
                p.display(),
                paths.prefix.display()
            );
        } else {
            println!("  Desktop layer:    none");
        }
        if let Some((ref p, _)) = inputs.assets {
            println!(
                "  Assets layer:     extract {} -> {}/releases/{new_version}/assets",
                p.display(),
                paths.prefix.display()
            );
        } else {
            println!("  Assets layer:     none");
        }
        if let Some(ref p) = opts.local_apple_emoji {
            println!(
                "  Apple Emoji:      copy {} -> {}/fonts/apple-emoji/AppleColorEmoji.ttf",
                p.display(),
                paths.data_home.display()
            );
        }
        return Ok(());
    }

    if !opts.yes {
        confirm_or_abort(&format!(
            "Update Lerp from {} to {}?",
            old_ledger.version, new_version
        ))?;
    }

    ensure_dir_writable(&paths.prefix, elevator)?;

    let mut installed_files = old_ledger.installed_files;

    if reuse_runtime {
        if let Some(src_rt) = existing_runtime_dir {
            let rel_rt = PathBuf::from("releases").join(&new_version).join("runtime");
            let new_rt_link = paths.prefix.join(&rel_rt);
            if new_rt_link != src_rt {
                atomic_symlink(&src_rt, &new_rt_link)?;
            }
            flip_current_symlink(&paths.prefix, &rel_rt)?;
            wire_runtime_links(&paths.prefix, &paths.data_home, &mut installed_files)?;
            println!("Reused existing runtime (SHA-256 match); skipped extraction.");
        }
    } else if let Some((rt_path, _)) = inputs.runtime {
        deploy_runtime_layer(&rt_path, paths, &new_version, &mut installed_files)?;
    }

    let mut new_desktop_sha = old_ledger.desktop_sha256.clone();
    let mut backup_dir_used = old_ledger.backup_dir.clone();

    if let Some((dt_path, expected_sha)) = inputs.desktop {
        let actual_sha = verify_sha256(&dt_path, expected_sha.as_deref())?;
        if let Some(new_backup) = deploy_desktop_layer(
            &dt_path,
            paths,
            &new_version,
            old_ledger.config_mode,
            &mut installed_files,
        )? {
            backup_dir_used = Some(new_backup);
        }
        new_desktop_sha = Some(actual_sha);
    }

    let mut new_assets_sha = old_ledger.assets_sha256.clone();
    let mut fonts_updated = false;
    if let Some((assets_path, expected_sha)) = inputs.assets {
        let actual_sha = verify_sha256(&assets_path, expected_sha.as_deref())?;
        deploy_assets_layer(&assets_path, paths, &new_version, &mut installed_files)?;
        new_assets_sha = Some(actual_sha);
        fonts_updated = true;
    }

    if let Some(ref emoji_path) = opts.local_apple_emoji {
        install_apple_emoji(emoji_path, &paths.data_home, &mut installed_files)?;
        fonts_updated = true;
    }

    if fonts_updated {
        refresh_fontconfig_cache(paths.run_fc_cache);
    }

    if let Some(vm_name) = detect_vm() {
        if seed_vm_shell_defaults(&paths.config_home)? {
            println!(
                "Detected virtual machine ({vm_name}): applied lite visual defaults (switch anytime in Lerp Settings)."
            );
        }
    }

    record_user_portal_files(paths, &mut installed_files)?;

    let updated = InstallLedger {
        version: new_version.clone(),
        previous_version: Some(old_ledger.version.clone()),
        prefix: paths.prefix.clone(),
        config_mode: old_ledger.config_mode,
        profile: old_ledger.profile,
        user_only: old_ledger.user_only,
        distro: old_ledger.distro,
        installed_packages: old_ledger.installed_packages,
        installed_files,
        backup_dir: backup_dir_used,
        disabled_units: old_ledger.disabled_units,
        runtime_sha256: new_runtime_sha,
        desktop_sha256: new_desktop_sha,
        assets_sha256: new_assets_sha,
        greeter_installed: old_ledger.greeter_installed,
        updated_at: utc_timestamp_iso(),
    };
    updated.save_atomic(&paths.ledger_path)?;
    println!("Updated Lerp {} -> {}", old_ledger.version, new_version);
    Ok(())
}

pub fn run_rollback(dry_run: bool, yes: bool) -> Result<(), String> {
    let ledger_path = InstallLedger::default_path()?;
    let ledger = InstallLedger::load(&ledger_path)?;
    let paths = InstallPaths::from_env(ledger.prefix.clone())?;
    run_rollback_with_context(&paths, dry_run, yes)
}

pub fn run_rollback_with_context(
    paths: &InstallPaths,
    dry_run: bool,
    yes: bool,
) -> Result<(), String> {
    let ledger = InstallLedger::load(&paths.ledger_path)?;
    let prev = ledger
        .previous_version
        .as_deref()
        .ok_or_else(|| "no previous_version recorded in ledger.json; cannot rollback".to_string())?;

    let prev_runtime = paths.prefix.join("releases").join(prev).join("runtime");
    let prev_release = paths.prefix.join("releases").join(prev);
    let target_rel = if prev_runtime.exists() {
        PathBuf::from("releases").join(prev).join("runtime")
    } else if prev_release.exists() {
        PathBuf::from("releases").join(prev)
    } else {
        return Err(format!(
            "previous release directory does not exist at {}",
            prev_release.display()
        ));
    };

    if dry_run {
        println!("Dry-run rollback plan:");
        println!("  Current version:  {}", ledger.version);
        println!("  Rollback target:  {prev}");
        println!(
            "  Symlink flip:     {}/current -> {}",
            paths.prefix.display(),
            target_rel.display()
        );
        if let Some(ref bdir) = ledger.backup_dir {
            println!("  Restore backup:   {}", bdir.display());
        }
        return Ok(());
    }

    if !yes {
        confirm_or_abort(&format!("Rollback Lerp from {} to {}?", ledger.version, prev))?;
    }

    flip_current_symlink(&paths.prefix, &target_rel)?;
    restore_ledger_backup(&ledger, paths)?;

    let mut installed_files = ledger.installed_files;
    wire_runtime_links(&paths.prefix, &paths.data_home, &mut installed_files)?;
    let prev_desktop = prev_release.join("desktop");
    if prev_desktop.is_dir() {
        wire_desktop_links(&prev_desktop, paths, &mut installed_files)?;
    }

    let rolled = InstallLedger {
        version: prev.to_string(),
        previous_version: None,
        installed_files,
        updated_at: utc_timestamp_iso(),
        ..ledger
    };
    rolled.save_atomic(&paths.ledger_path)?;
    println!("Rolled back Lerp to {prev}");
    Ok(())
}

pub fn run_uninstall(purge_config: bool, dry_run: bool, yes: bool) -> Result<(), String> {
    let ledger_path = InstallLedger::default_path()?;
    let ledger = InstallLedger::load(&ledger_path)?;
    let paths = InstallPaths::from_env(ledger.prefix.clone())?;
    let elevator = detect_privilege_elevator();
    run_uninstall_with_context(&paths, purge_config, dry_run, yes, &elevator)
}

pub fn run_uninstall_with_context(
    paths: &InstallPaths,
    purge_config: bool,
    dry_run: bool,
    yes: bool,
    elevator: &PrivilegeElevator,
) -> Result<(), String> {
    let ledger = InstallLedger::load(&paths.ledger_path)?;

    if dry_run {
        println!("Dry-run uninstall plan:");
        println!("  Remove symlink:   {}/current", paths.prefix.display());
        println!("  Remove releases:  {}/releases", paths.prefix.display());
        for f in &ledger.installed_files {
            println!("  Remove file:      {}", f.path.display());
        }
        if let Some(ref bdir) = ledger.backup_dir {
            println!("  Restore backup:   {}", bdir.display());
        }
        if purge_config {
            println!(
                "  Purge config:     {}",
                paths.config_home.join("lerp").display()
            );
        }
        for unit in &ledger.disabled_units {
            println!("  Re-enable unit:   {unit}");
        }
        println!("  Packages untouched (never removes user packages)");
        return Ok(());
    }

    if !yes {
        confirm_or_abort(&format!(
            "Uninstall Lerp {} from {}?",
            ledger.version,
            paths.prefix.display()
        ))?;
    }

    if ledger.greeter_installed {
        let greeter_script = paths
            .prefix
            .join("releases")
            .join(&ledger.version)
            .join("desktop/share/lerp/greeter/scripts/install.sh");
        if greeter_script.is_file() {
            let status = Command::new("bash")
                .arg(&greeter_script)
                .arg("--uninstall")
                .status();
            if let Err(e) = status {
                eprintln!("Warning: failed running greeter uninstall ({e})");
            }
        }
    }

    let current = paths.prefix.join("current");
    if fs::symlink_metadata(&current).is_ok() {
        remove_path_with_elevation(&current, elevator)?;
    }
    let share_link = paths.prefix.join("share");
    if fs::symlink_metadata(&share_link).is_ok_and(|m| m.file_type().is_symlink()) {
        remove_path_with_elevation(&share_link, elevator)?;
    }
    let releases = paths.prefix.join("releases");
    if releases.exists() {
        remove_dir_with_elevation(&releases, elevator)?;
    }
    if paths.prefix.is_dir()
        && fs::read_dir(&paths.prefix)
            .map(|mut it| it.next().is_none())
            .unwrap_or(false)
    {
        let _ = fs::remove_dir(&paths.prefix);
    }

    for f in &ledger.installed_files {
        if fs::symlink_metadata(&f.path).is_ok() {
            remove_path_with_elevation(&f.path, elevator)?;
        }
    }

    restore_ledger_backup(&ledger, paths)?;

    if purge_config {
        let lerp_cfg = paths.config_home.join("lerp");
        if lerp_cfg.exists() {
            fs::remove_dir_all(&lerp_cfg)
                .map_err(|e| format!("failed to purge {}: {e}", lerp_cfg.display()))?;
        }
    }

    for unit in &ledger.disabled_units {
        let _ = Command::new("systemctl")
            .args(["--user", "enable", "--now", unit])
            .status();
    }

    if paths.ledger_path.exists() {
        fs::remove_file(&paths.ledger_path).map_err(|e| {
            format!(
                "failed to remove ledger {}: {e}",
                paths.ledger_path.display()
            )
        })?;
    }

    println!("Uninstalled Lerp {} (host packages untouched).", ledger.version);
    Ok(())
}

fn resolve_release_inputs(
    manifest_src: Option<&str>,
    local_runtime: Option<&Path>,
    local_desktop: Option<&Path>,
    local_assets: Option<&Path>,
    download_dir: &Path,
    dry_run: bool,
) -> Result<ReleaseInputs, String> {
    let (manifest, manifest_base) = match manifest_src {
        Some(m) => {
            let (parsed, base) = load_manifest(m)?;
            (Some(parsed), base)
        }
        None => (None, None),
    };
    let runtime = resolve_artifact(
        local_runtime,
        manifest.as_ref().and_then(|m| m.runtime.as_ref()),
        manifest_base.as_deref(),
        download_dir,
        "runtime",
        dry_run,
    )?;
    let desktop = resolve_artifact(
        local_desktop,
        manifest.as_ref().and_then(|m| m.desktop.as_ref()),
        manifest_base.as_deref(),
        download_dir,
        "desktop",
        dry_run,
    )?;
    let assets = resolve_artifact(
        local_assets,
        manifest.as_ref().and_then(|m| m.assets.as_ref()),
        manifest_base.as_deref(),
        download_dir,
        "assets",
        dry_run,
    )?;
    Ok(ReleaseInputs {
        manifest,
        runtime,
        desktop,
        assets,
    })
}

fn record_installed_file(files: &mut Vec<InstalledFile>, file: InstalledFile) {
    if let Some(existing) = files.iter_mut().find(|f| f.path == file.path) {
        *existing = file;
    } else {
        files.push(file);
    }
}

fn record_installed_symlink(files: &mut Vec<InstalledFile>, path: PathBuf, target: &Path) {
    record_installed_file(
        files,
        InstalledFile {
            path,
            sha256: format!("symlink:{}", target.display()),
        },
    );
}

fn is_non_symlink_dir(path: &Path) -> bool {
    fs::symlink_metadata(path).is_ok_and(|m| !m.file_type().is_symlink() && m.is_dir())
}

fn is_non_symlink_existing(path: &Path) -> bool {
    fs::symlink_metadata(path).is_ok_and(|m| !m.file_type().is_symlink())
}

fn init_abi_shims(runtime_dir: &Path) -> Result<(), String> {
    let shim_init = runtime_dir.join("bin/lerp-init-abi-shims");
    if shim_init.is_file() {
        let status = Command::new(&shim_init)
            .status()
            .map_err(|e| format!("failed to run {}: {e}", shim_init.display()))?;
        if !status.success() {
            return Err(format!(
                "{} exited with status {status}",
                shim_init.display()
            ));
        }
    }
    Ok(())
}

fn wire_runtime_links(
    prefix: &Path,
    data_home: &Path,
    installed_files: &mut Vec<InstalledFile>,
) -> Result<(), String> {
    let share_link = prefix.join("share");
    if !is_non_symlink_dir(&share_link) {
        let share_target = Path::new("current/share");
        atomic_symlink(share_target, &share_link)?;
        record_installed_symlink(installed_files, share_link, share_target);
    }

    let qml_dest_root = data_home.join("lerp/qml");
    for mod_name in ["SettingsCore", "LerpFiles", "LerpPlugins", "LerpSystem"] {
        let src = prefix.join("current/qml").join(mod_name);
        if src.exists() {
            let dest = qml_dest_root.join(mod_name);
            if is_non_symlink_dir(&dest) {
                eprintln!(
                    "Warning: {} is an existing directory; skipping symlink",
                    dest.display()
                );
                continue;
            }
            atomic_symlink(&src, &dest)?;
            record_installed_symlink(installed_files, dest, &src);
        }
    }
    Ok(())
}

fn deploy_runtime_layer(
    rt_path: &Path,
    paths: &InstallPaths,
    version: &str,
    installed_files: &mut Vec<InstalledFile>,
) -> Result<(), String> {
    let rel_runtime = PathBuf::from("releases").join(version).join("runtime");
    let rt_dest = paths.prefix.join(&rel_runtime);
    unpack_archive_atomic(rt_path, &rt_dest, Some(init_abi_shims))?;
    flip_current_symlink(&paths.prefix, &rel_runtime)?;
    wire_runtime_links(&paths.prefix, &paths.data_home, installed_files)
}

fn wire_desktop_links(
    dt_dest: &Path,
    paths: &InstallPaths,
    installed_files: &mut Vec<InstalledFile>,
) -> Result<(), String> {
    let bin_src = dt_dest.join("bin");
    if bin_src.is_dir() {
        fs::create_dir_all(&paths.local_bin_dir)
            .map_err(|e| format!("failed to create {}: {e}", paths.local_bin_dir.display()))?;
        let entries = fs::read_dir(&bin_src)
            .map_err(|e| format!("failed to read {}: {e}", bin_src.display()))?;
        for entry in entries {
            let entry = entry.map_err(|e| e.to_string())?;
            let ty = entry.file_type().map_err(|e| e.to_string())?;
            if ty.is_file() || ty.is_symlink() {
                let src = entry.path();
                let dest = paths.local_bin_dir.join(entry.file_name());
                if is_non_symlink_dir(&dest) {
                    eprintln!(
                        "Warning: {} is a directory; skipping helper symlink",
                        dest.display()
                    );
                    continue;
                }
                atomic_symlink(&src, &dest)?;
                record_installed_symlink(installed_files, dest, &src);
            }
        }
    }

    let qs_dir = paths.config_home.join("quickshell");
    let mac_dir = qs_dir.join("Mac");
    let lerp_link = qs_dir.join("Lerp");
    if mac_dir.exists() && fs::symlink_metadata(&lerp_link).is_err() {
        atomic_symlink(Path::new("Mac"), &lerp_link)?;
        record_installed_symlink(installed_files, lerp_link, Path::new("Mac"));
    }

    let ui_dir = qs_dir.join("Lerp/ui");
    if ui_dir.join("qmldir").is_file() {
        let ui_link = paths.data_home.join("lerp/qml/UI");
        if !is_non_symlink_dir(&ui_link) {
            atomic_symlink(&ui_dir, &ui_link)?;
            record_installed_symlink(installed_files, ui_link, &ui_dir);
        }
    }

    Ok(())
}

fn seed_default_wallpapers(dt_dest: &Path, wallpapers_dir: &Path) -> Result<(), String> {
    let src_dir = dt_dest.join("config/quickshell/Mac/assets/wallpapers");
    if !src_dir.is_dir() {
        return Ok(());
    }
    fs::create_dir_all(wallpapers_dir)
        .map_err(|e| format!("failed to create {}: {e}", wallpapers_dir.display()))?;
    let entries = fs::read_dir(&src_dir)
        .map_err(|e| format!("failed to read {}: {e}", src_dir.display()))?;
    for entry in entries {
        let entry = entry.map_err(|e| e.to_string())?;
        let ty = entry.file_type().map_err(|e| e.to_string())?;
        if !ty.is_file() {
            continue;
        }
        let dest = wallpapers_dir.join(entry.file_name());
        if fs::symlink_metadata(&dest).is_ok() {
            continue;
        }
        let tmp = wallpapers_dir.join(format!(
            ".{}.lerp-tmp.{}",
            entry.file_name().to_string_lossy(),
            std::process::id()
        ));
        fs::copy(entry.path(), &tmp).map_err(|e| {
            format!(
                "failed to copy default wallpaper {} -> {}: {e}",
                entry.path().display(),
                dest.display()
            )
        })?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&tmp, fs::Permissions::from_mode(0o644));
        }
        fs::rename(&tmp, &dest).map_err(|e| {
            let _ = fs::remove_file(&tmp);
            format!(
                "failed to place default wallpaper {}: {e}",
                dest.display()
            )
        })?;
    }
    Ok(())
}

fn deploy_desktop_layer(
    dt_path: &Path,
    paths: &InstallPaths,
    version: &str,
    config_mode: ConfigMode,
    installed_files: &mut Vec<InstalledFile>,
) -> Result<Option<PathBuf>, String> {
    let dt_dest = paths.prefix.join("releases").join(version).join("desktop");
    unpack_archive_atomic(dt_path, &dt_dest, None)?;

    let backup_root = paths
        .state_dir
        .join("backups")
        .join(utc_timestamp_compact());
    let synced_backup = sync_desktop_configs(
        &dt_dest,
        &paths.config_home,
        &paths.data_home,
        config_mode,
        &backup_root,
    )?;
    wire_desktop_links(&dt_dest, paths, installed_files)?;
    seed_default_wallpapers(&dt_dest, &paths.wallpapers_dir)?;
    Ok(synced_backup.then_some(backup_root))
}

fn deploy_assets_layer(
    assets_path: &Path,
    paths: &InstallPaths,
    version: &str,
    installed_files: &mut Vec<InstalledFile>,
) -> Result<(), String> {
    let assets_dest = paths.prefix.join("releases").join(version).join("assets");
    unpack_archive_atomic(assets_path, &assets_dest, None)?;

    let src_fonts = assets_dest.join("share/fonts");
    if src_fonts.is_dir() {
        let dest_fonts = paths.data_home.join("fonts");
        fs::create_dir_all(&dest_fonts)
            .map_err(|e| format!("failed to create {}: {e}", dest_fonts.display()))?;
        let entries = fs::read_dir(&src_fonts)
            .map_err(|e| format!("failed to read {}: {e}", src_fonts.display()))?;
        for entry in entries {
            let entry = entry.map_err(|e| e.to_string())?;
            let link_name = format!("lerp-{}", entry.file_name().to_string_lossy());
            let dest = dest_fonts.join(link_name);
            if is_non_symlink_existing(&dest) {
                continue;
            }
            let src = entry.path();
            atomic_symlink(&src, &dest)?;
            record_installed_symlink(installed_files, dest, &src);
        }
    }

    let src_icons = assets_dest.join("share/icons");
    if src_icons.is_dir() {
        let dest_icons = paths.data_home.join("icons");
        fs::create_dir_all(&dest_icons)
            .map_err(|e| format!("failed to create {}: {e}", dest_icons.display()))?;
        let entries = fs::read_dir(&src_icons)
            .map_err(|e| format!("failed to read {}: {e}", src_icons.display()))?;
        for entry in entries {
            let entry = entry.map_err(|e| e.to_string())?;
            let dest = dest_icons.join(entry.file_name());
            if is_non_symlink_existing(&dest) {
                continue;
            }
            let src = entry.path();
            atomic_symlink(&src, &dest)?;
            record_installed_symlink(installed_files, dest, &src);
        }
    }

    Ok(())
}

fn install_apple_emoji(
    src: &Path,
    data_home: &Path,
    installed_files: &mut Vec<InstalledFile>,
) -> Result<(), String> {
    if !src.is_file() {
        return Err(format!("AppleColorEmoji font not found: {}", src.display()));
    }
    let dest = data_home.join("fonts/apple-emoji/AppleColorEmoji.ttf");
    let bytes = fs::read(src).map_err(|e| format!("failed to read {}: {e}", src.display()))?;
    atomic_write_file(&dest, &bytes, Some(0o644))?;
    let sha256 = sha256_file(&dest)?;
    record_installed_file(installed_files, InstalledFile { path: dest, sha256 });
    Ok(())
}

fn refresh_fontconfig_cache(run_fc_cache: bool) {
    if run_fc_cache && find_cmd_in_path("fc-cache").is_some() {
        let _ = Command::new("fc-cache").arg("-f").status();
    }
}

fn record_user_portal_files(
    paths: &InstallPaths,
    installed_files: &mut Vec<InstalledFile>,
) -> Result<(), String> {
    for path in install_user_portal_wiring(&paths.prefix, &paths.config_home, &paths.data_home)? {
        let sha256 = sha256_file(&path).unwrap_or_else(|_| "portal-file".to_string());
        record_installed_file(installed_files, InstalledFile { path, sha256 });
    }
    Ok(())
}

fn restore_ledger_backup(ledger: &InstallLedger, paths: &InstallPaths) -> Result<(), String> {
    if let Some(ref bdir) = ledger.backup_dir {
        if bdir.is_dir() {
            restore_backup_snapshot(bdir, &paths.config_home, &paths.data_home)?;
        }
    }
    Ok(())
}

pub fn compute_missing_packages(
    probe: &ProbeReport,
    catalog: &PackagesCatalog,
    distro_key: &str,
    distro_spec: &DistroSpec,
    profile: Profile,
) -> Vec<String> {
    let mut seen = HashSet::new();
    let mut pkgs = Vec::new();
    for cap in &probe.capabilities {
        if cap.tier.included_in(profile) && !cap.satisfied {
            for pkg in &cap.distro_packages {
                if seen.insert(pkg.clone()) && !is_package_installed(distro_spec, pkg) {
                    pkgs.push(pkg.clone());
                }
            }
        }
    }
    for pkg in catalog.gpu_vaapi_packages(distro_key, &probe.gpu_vendors) {
        if seen.insert(pkg.clone()) && !is_package_installed(distro_spec, &pkg) {
            pkgs.push(pkg);
        }
    }
    pkgs
}

fn is_package_installed(spec: &DistroSpec, pkg: &str) -> bool {
    let Some((cmd, args)) = spec.query_cmd.split_first() else {
        return false;
    };
    if find_cmd_in_path(cmd).is_none() {
        return false;
    }
    let Ok(out) = Command::new(cmd).args(args).arg(pkg).output() else {
        return false;
    };
    if out.status.success() {
        if spec.package_manager == "apt" {
            return String::from_utf8_lossy(&out.stdout).contains("install ok installed");
        }
        return true;
    }
    // On RPM distros, virtual provides (e.g. Fedora 45's mesa-dri-drivers providing mesa-va-drivers
    // or openSUSE's ffmpeg-7/ffmpeg-8 providing ffmpeg) satisfy the requirement cleanly.
    if cmd == "rpm" {
        return Command::new("rpm")
            .args(["-q", "--whatprovides", pkg])
            .output()
            .is_ok_and(|o| o.status.success());
    }
    false
}

fn is_zypper_package_available(pkg: &str) -> bool {
    if find_cmd_in_path("zypper").is_none() {
        return false;
    }
    Command::new("zypper")
        .args(["--non-interactive", "info", pkg])
        .output()
        .is_ok_and(|o| {
            o.status.success()
                && String::from_utf8_lossy(&o.stdout)
                    .lines()
                    .any(|l| l.starts_with("Name"))
        })
}

fn install_host_packages(
    spec: &DistroSpec,
    packages: &[String],
    elevator: &PrivilegeElevator,
) -> Result<(), String> {
    if spec.package_manager == "apt" {
        run_elevated_cmd(
            elevator,
            "env",
            &["DEBIAN_FRONTEND=noninteractive", "apt-get", "update"],
        )?;
        let (_, base_args) = spec
            .install_cmd
            .split_first()
            .ok_or_else(|| "install_cmd in packages.toml is empty".to_string())?;
        let mut args: Vec<String> = vec![
            "DEBIAN_FRONTEND=noninteractive".to_string(),
            "apt-get".to_string(),
        ];
        args.extend(base_args.iter().cloned());
        args.extend(packages.iter().cloned());
        let arg_refs: Vec<&str> = args.iter().map(String::as_str).collect();
        return run_elevated_cmd(elevator, "env", &arg_refs);
    }

    let (cmd, base_args) = spec
        .install_cmd
        .split_first()
        .ok_or_else(|| "install_cmd in packages.toml is empty".to_string())?;

    let mut args: Vec<String> = base_args.to_vec();
    args.extend(packages.iter().cloned());
    let arg_refs: Vec<&str> = args.iter().map(String::as_str).collect();
    run_elevated_cmd(elevator, cmd, &arg_refs)
}

fn enable_fedora_ghostty_copr(probe: &ProbeReport) -> Result<(), String> {
    let repo_path = Path::new("/etc/yum.repos.d/scottames-ghostty.repo");
    if repo_path.exists() {
        return Ok(());
    }
    let ver = probe
        .os_release
        .version_id
        .as_deref()
        .unwrap_or("rawhide");
    let url = format!(
        "https://copr.fedorainfracloud.org/coprs/scottames/ghostty/repo/fedora-{ver}/scottames-ghostty-fedora-{ver}.repo"
    );
    let bytes = http_get_bytes(&url)?;
    install_elevated_file(repo_path, &bytes, 0o644, &probe.privilege_elevator)?;
    println!("Enabled Fedora COPR scottames/ghostty ({})", repo_path.display());
    Ok(())
}

fn ghostty_deb_suffix(probe: &ProbeReport) -> Option<String> {
    let arch = if cfg!(target_arch = "aarch64") {
        "arm64"
    } else {
        "amd64"
    };
    let os_raw = fs::read_to_string("/etc/os-release").unwrap_or_default();
    let get_key = |k: &str| -> Option<String> {
        os_raw.lines().find_map(|line| {
            let val = line.strip_prefix(&format!("{k}="))?;
            Some(val.trim().trim_matches('"').trim_matches('\'').to_string())
        })
    };

    if probe.distro_key.as_deref() == Some("debian") {
        let codename = get_key("VERSION_CODENAME").or_else(|| {
            match probe.os_release.version_id.as_deref() {
                Some("13") => Some("trixie".to_string()),
                Some("14") => Some("forky".to_string()),
                _ => None,
            }
        })?;
        return Some(format!("{arch}_{codename}.deb"));
    }

    let ver = get_key("UBUNTU_VERSION_ID")
        .or_else(|| probe.os_release.version_id.clone())?;
    Some(format!("{arch}_{ver}.deb"))
}

fn install_apt_ghostty(probe: &ProbeReport, download_dir: &Path) -> Result<(), String> {
    // Ubuntu 26.04+ includes ghostty directly in official repositories.
    let in_apt = Command::new("apt-cache")
        .args(["show", "ghostty"])
        .output()
        .is_ok_and(|o| o.status.success() && !o.stdout.is_empty());
    if in_apt {
        return run_elevated_cmd(
            &probe.privilege_elevator,
            "env",
            &[
                "DEBIAN_FRONTEND=noninteractive",
                "apt-get",
                "install",
                "-y",
                "--no-install-recommends",
                "ghostty",
            ],
        );
    }

    let suffix = ghostty_deb_suffix(probe).ok_or_else(|| {
        "cannot determine Debian/Ubuntu version suffix for mkasberg/ghostty-ubuntu .deb".to_string()
    })?;
    let api_bytes =
        http_get_bytes("https://api.github.com/repos/mkasberg/ghostty-ubuntu/releases?per_page=10")?;
    let releases: serde_json::Value = serde_json::from_slice(&api_bytes)
        .map_err(|e| format!("failed to parse ghostty-ubuntu releases JSON: {e}"))?;

    let mut found: Option<(String, String)> = None;
    if let Some(arr) = releases.as_array() {
        'outer: for rel in arr {
            if let Some(assets) = rel.get("assets").and_then(|v| v.as_array()) {
                for asset in assets {
                    let name = asset.get("name").and_then(|v| v.as_str()).unwrap_or("");
                    let url = asset
                        .get("browser_download_url")
                        .and_then(|v| v.as_str())
                        .unwrap_or("");
                    if name.ends_with(&suffix) && !url.is_empty() {
                        found = Some((name.to_string(), url.to_string()));
                        break 'outer;
                    }
                }
            }
        }
    }

    let (deb_name, deb_url) = found.ok_or_else(|| {
        format!("no matching Ghostty .deb ending in '{suffix}' found in mkasberg/ghostty-ubuntu")
    })?;
    fs::create_dir_all(download_dir)
        .map_err(|e| format!("failed to create {}: {e}", download_dir.display()))?;
    let deb_path = download_dir.join(&deb_name);
    if !deb_path.is_file() {
        println!("Downloading {deb_name} from mkasberg/ghostty-ubuntu...");
        let deb_bytes = http_get_bytes(&deb_url)?;
        fs::write(&deb_path, &deb_bytes)
            .map_err(|e| format!("failed to write {}: {e}", deb_path.display()))?;
    }
    // Stage a world-readable copy in /tmp so apt's `_apt` user can read it without warning.
    let tmp_deb = PathBuf::from(format!("/tmp/lerp-ghostty-{}.deb", std::process::id()));
    fs::copy(&deb_path, &tmp_deb)
        .map_err(|e| format!("failed to stage {}: {e}", tmp_deb.display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&tmp_deb, fs::Permissions::from_mode(0o644));
    }
    let deb_str = tmp_deb.to_string_lossy();
    let res = run_elevated_cmd(
        &probe.privilege_elevator,
        "env",
        &[
            "DEBIAN_FRONTEND=noninteractive",
            "apt-get",
            "install",
            "-y",
            "--no-install-recommends",
            &deb_str,
        ],
    );
    let _ = fs::remove_file(&tmp_deb);
    res
}

fn seed_vm_shell_defaults(config_home: &Path) -> Result<bool, String> {
    let cfg_path = config_home.join("lerp/config.json");
    if cfg_path.exists() {
        return Ok(false);
    }
    let payload = concat!(
        "{\n",
        "  \"schemaVersion\": 4,\n",
        "  \"glass\": {\n",
        "    \"enabled\": true,\n",
        "    \"style\": \"frost\",\n",
        "    \"blurEnabled\": false,\n",
        "    \"liquid\": 0.0,\n",
        "    \"liveWindows\": false\n",
        "  },\n",
        "  \"bar\": {\n",
        "    \"profile\": \"lite\",\n",
        "    \"reduceMotion\": true\n",
        "  }\n",
        "}\n"
    );
    atomic_write_file(&cfg_path, payload.as_bytes(), Some(0o644))?;
    Ok(true)
}

fn flip_current_symlink(prefix: &Path, target: &Path) -> Result<(), String> {
    atomic_symlink(target, &prefix.join("current"))
}

fn resolve_active_runtime_dir(prefix: &Path, current_ver: &str) -> Option<PathBuf> {
    let current = prefix.join("current");
    if let Ok(resolved) = fs::canonicalize(&current) {
        if resolved.join("bin").is_dir() {
            return Some(resolved);
        }
    }
    let ver_rt = prefix.join("releases").join(current_ver).join("runtime");
    if ver_rt.join("bin").is_dir() {
        return Some(ver_rt);
    }
    None
}

fn can_prompt_interactive() -> bool {
    io::stdin().is_terminal() || fs::File::open("/dev/tty").is_ok()
}

fn has_greetd_binary() -> bool {
    find_cmd_in_path("greetd").is_some()
        || Path::new("/usr/sbin/greetd").is_file()
        || Path::new("/sbin/greetd").is_file()
}

fn install_bundled_greeter(
    script_path: &Path,
    theme_dir: &Path,
    distro_spec: &DistroSpec,
    skip_packages: bool,
    elevator: &PrivilegeElevator,
    installed_packages: &mut Vec<String>,
) -> Result<(), String> {
    if !has_greetd_binary() && !skip_packages {
        let pkg = vec!["greetd".to_string()];
        install_host_packages(distro_spec, &pkg, elevator)?;
        installed_packages.push("greetd".to_string());
    }

    let mut cmd = Command::new("bash");
    cmd.arg(script_path);
    if theme_dir.join("shell.qml").is_file() {
        cmd.arg("--theme").arg(theme_dir);
    }
    if !Path::new("/run/systemd/system").is_dir() {
        cmd.arg("--no-enable");
    }
    let status = cmd
        .status()
        .map_err(|e| format!("failed to launch greeter installer {}: {e}", script_path.display()))?;
    if !status.success() {
        return Err(format!(
            "greeter installer failed with status {}",
            status.code().unwrap_or(1)
        ));
    }
    Ok(())
}

fn confirm_optional(prompt: &str) -> Result<bool, String> {
    use std::io::BufRead;

    print!("{prompt} [y/N] ");
    io::stdout().flush().map_err(|e| e.to_string())?;
    let mut line = String::new();
    if io::stdin().is_terminal() {
        io::stdin()
            .read_line(&mut line)
            .map_err(|e| format!("failed reading confirmation: {e}"))?;
    } else if let Ok(tty) = fs::File::open("/dev/tty") {
        let mut reader = io::BufReader::new(tty);
        reader
            .read_line(&mut line)
            .map_err(|e| format!("failed reading confirmation from /dev/tty: {e}"))?;
    } else {
        return Err(
            "non-interactive stdin (cannot prompt); re-run with --yes to confirm automatically"
                .to_string(),
        );
    }
    let ans = line.trim().to_lowercase();
    Ok(ans == "y" || ans == "yes")
}

fn confirm_or_abort(prompt: &str) -> Result<(), String> {
    if confirm_optional(prompt)? {
        Ok(())
    } else {
        Err("aborted by user".to_string())
    }
}

fn print_install_plan(plan: &InstallPlan<'_>) {
    println!("Dry-run install plan:");
    println!(
        "  Distro:       {} ({})",
        plan.distro_key, plan.distro_spec.package_manager
    );
    println!("  Version:      {}", plan.version);
    println!("  Prefix:       {}", plan.paths.prefix.display());
    println!("  Profile:      {}", plan.opts.profile);
    println!("  Config mode:  {}", plan.opts.config_mode);
    println!("  User-only:    {}", plan.opts.user_only);
    println!("  GPU vendors:  {}", format_gpu_vendors(&plan.probe.gpu_vendors));

    if plan.missing_packages.is_empty() {
        println!(
            "  Packages:     none missing (all {} capabilities satisfied)",
            plan.opts.profile
        );
    } else {
        let prefix_elev = match &plan.probe.privilege_elevator {
            PrivilegeElevator::Root => String::new(),
            PrivilegeElevator::Tool(t) => format!("{t} "),
            PrivilegeElevator::None => "<root> ".to_string(),
        };
        if plan.distro_spec.package_manager == "apt" {
            println!("  Command:      {prefix_elev}apt-get update");
        }
        println!(
            "  Command:      {prefix_elev}{} {}",
            plan.distro_spec.install_cmd.join(" "),
            plan.missing_packages.join(" ")
        );
    }

    println!(
        "  Codecs:       {}",
        codecs::plan_summary(plan.distro_key, plan.codec_action)
    );
    let greeter_summary = if plan.opts.user_only || plan.opts.skip_session {
        "skipped (--user-only / --skip-session)"
    } else if plan.opts.greeter {
        "install Lerp login screen (greetd)"
    } else if !plan.opts.yes && can_prompt_interactive() {
        "interactive [y/N] prompt (greetd greeter)"
    } else {
        "skipped (pass --greeter to install)"
    };
    println!("  Greeter:      {greeter_summary}");

    if let Some((rt, sha)) = plan.runtime_input {
        println!(
            "  Runtime:      {} -> {}/releases/{}/runtime (sha256={})",
            rt.display(),
            plan.paths.prefix.display(),
            plan.version,
            sha.as_deref().unwrap_or("computed-on-unpack")
        );
        println!(
            "  Symlink:      {}/current -> releases/{}/runtime",
            plan.paths.prefix.display(),
            plan.version
        );
    }
    if let Some((dt, _)) = plan.desktop_input {
        let cfg_dest = if plan.opts.config_mode == ConfigMode::Isolated {
            plan.paths.config_home.join("lerp/hypr")
        } else {
            plan.paths.config_home.join("hypr")
        };
        println!(
            "  Desktop:      {} -> {}/releases/{}/desktop (hypr cfg -> {})",
            dt.display(),
            plan.paths.prefix.display(),
            plan.version,
            cfg_dest.display()
        );
    }
    if let Some((assets, sha)) = plan.assets_input {
        println!(
            "  Assets:       {} -> {}/releases/{}/assets (sha256={})",
            assets.display(),
            plan.paths.prefix.display(),
            plan.version,
            sha.as_deref().unwrap_or("computed-on-unpack")
        );
    }
    if let Some(ref emoji) = plan.opts.local_apple_emoji {
        println!(
            "  Apple Emoji:  {} -> {}/fonts/apple-emoji/AppleColorEmoji.ttf",
            emoji.display(),
            plan.paths.data_home.display()
        );
    }
    println!(
        "  User portals: {}/dbus-1/services & {}/systemd/user",
        plan.paths.data_home.display(),
        plan.paths.config_home.display()
    );
    if !plan.opts.user_only && !plan.opts.skip_session {
        println!(
            "  PAM file:     {}/lerp-lock (include {})",
            plan.paths.etc_pam_dir.display(),
            plan.distro_spec.pam_auth_include
        );
        if plan.paths.is_usr_read_only() {
            println!("  Session:      SKIPPED (/usr is read-only; immutable OS)");
        } else {
            println!(
                "  Session bin:  {}/hyprlerp-session",
                plan.paths.sys_bin_dir.display()
            );
            println!(
                "  Session file: {}/hyprlerp.desktop",
                plan.paths.sys_sessions_dir.display()
            );
            if let Some(ref gsr_path) = plan.paths.gsr_kms_server_path {
                if gsr_needs_cap_sys_admin(gsr_path) {
                    println!(
                        "  GSR hygiene:  setcap cap_sys_admin+ep {}",
                        gsr_path.display()
                    );
                }
            }
        }
    }
    println!("  Ledger:       {}", plan.paths.ledger_path.display());
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::distro::{ImmutableStatus, InitSystem, OsRelease};
    use crate::packages::Tier;
    use std::fs::File;

    struct TempDir(PathBuf);

    impl TempDir {
        fn new(name: &str) -> Self {
            let path = std::env::temp_dir().join(format!("{name}-{}", std::process::id()));
            let _ = fs::remove_dir_all(&path);
            fs::create_dir_all(&path).unwrap();
            Self(path)
        }

        fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn make_tar_file(dest_tar: &Path, entries: &[(&str, &str, u32)]) {
        if let Some(p) = dest_tar.parent() {
            fs::create_dir_all(p).unwrap();
        }
        let f = File::create(dest_tar).unwrap();
        let mut builder = tar::Builder::new(f);
        for (path, content, mode) in entries {
            let mut header = tar::Header::new_gnu();
            let bytes = content.as_bytes();
            header.set_size(bytes.len() as u64);
            header.set_mode(*mode);
            header.set_cksum();
            builder.append_data(&mut header, path, bytes).unwrap();
        }
        builder.finish().unwrap();
    }

    fn fake_probe(root: &Path) -> ProbeReport {
        ProbeReport {
            os_release: OsRelease {
                id: "arch".to_string(),
                id_like: vec![],
                pretty_name: "Arch Linux".to_string(),
                version_id: None,
                variant_id: None,
            },
            distro_key: Some("arch".to_string()),
            distro_family: Some("arch".to_string()),
            package_manager: Some("pacman".to_string()),
            immutable: ImmutableStatus {
                is_immutable: false,
                usr_read_only: false,
                ostree_booted: false,
                reasons: vec![],
            },
            init_system: InitSystem::Systemd,
            selinux: SelinuxMode::Disabled,
            privilege_elevator: PrivilegeElevator::Root,
            glibc_version: Some("2.40".to_string()),
            host_glibcxx_max: Some("GLIBCXX_3.4.33".to_string()),
            display_manager: None,
            conflicting_notification_daemons: vec![],
            existing_hypr_config: Some(root.join("config/hypr")),
            gpu_vendors: vec![],
            capabilities: vec![crate::distro::CapabilityProbe {
                id: "xwayland".to_string(),
                tier: Tier::Required,
                description: "XWayland".to_string(),
                satisfied: true,
                missing_cmds: vec![],
                missing_libs: vec![],
                missing_portals: vec![],
                missing_python_modules: vec![],
                distro_packages: vec!["xorg-xwayland".to_string()],
            }],
        }
    }

    #[test]
    fn install_dry_run_and_lifecycle_update_rollback_uninstall() {
        let tmp = TempDir::new("lerp-up-life-test");
        let root = tmp.path();

        let prefix = root.join("opt/lerp");
        let paths = InstallPaths::for_test(root, prefix.clone());
        let catalog = PackagesCatalog::load_embedded().unwrap();
        let probe = fake_probe(root);

        fs::create_dir_all(paths.config_home.join("hypr")).unwrap();
        fs::write(
            paths.config_home.join("hypr/hyprland.lua"),
            "# my existing hypr config\n",
        )
        .unwrap();

        let rt_tar_v1 = root.join("artifacts/runtime-v1.tar");
        make_tar_file(
            &rt_tar_v1,
            &[
                ("bin/Hyprland", "#!/bin/sh\necho Hyprland v1\n", 0o755),
                (
                    "bin/lerp-init-abi-shims",
                    "#!/bin/sh\nmkdir -p \"$(dirname \"$0\")/../abi-shims\"\ntouch \"$(dirname \"$0\")/../abi-shims/.initialized\"\n",
                    0o755,
                ),
            ],
        );
        let dt_tar_v1 = root.join("artifacts/desktop-v1.tar");
        make_tar_file(
            &dt_tar_v1,
            &[
                ("config/hypr/hyprland.lua", "-- lerp desktop v1\n", 0o644),
                ("config/lerp/settings.json", "{\"v\":1}\n", 0o644),
            ],
        );

        let dry_opts = InstallOptions {
            local_runtime: Some(rt_tar_v1.clone()),
            local_desktop: Some(dt_tar_v1),
            local_assets: None,
            local_apple_emoji: None,
            manifest: None,
            version: "0.1.0".to_string(),
            prefix: Some(prefix.clone()),
            user_only: false,
            profile: Profile::Core,
            config_mode: ConfigMode::Isolated,
            skip_packages: true,
            skip_session: false,
            codecs: false,
            greeter: false,
            dry_run: true,
            yes: true,
        };
        run_install_with_context(&dry_opts, &paths, &catalog, &probe).unwrap();
        assert!(!prefix.exists());
        assert!(!paths.ledger_path.exists());

        let mut real_opts = dry_opts.clone();
        real_opts.dry_run = false;
        run_install_with_context(&real_opts, &paths, &catalog, &probe).unwrap();

        assert!(prefix.join("current/bin/Hyprland").is_file());
        assert!(prefix.join("current/abi-shims/.initialized").is_file());
        assert_eq!(
            fs::read_to_string(paths.config_home.join("hypr/hyprland.lua")).unwrap(),
            "# my existing hypr config\n"
        );
        assert_eq!(
            fs::read_to_string(paths.config_home.join("lerp/hypr/hyprland.lua")).unwrap(),
            "-- lerp desktop v1\n"
        );
        assert!(paths.etc_pam_dir.join("lerp-lock").is_file());
        assert!(paths.sys_bin_dir.join("hyprlerp-session").is_file());
        assert!(paths.sys_sessions_dir.join("hyprlerp.desktop").is_file());

        let dt_tar_v2 = root.join("artifacts/desktop-v2.tar");
        make_tar_file(
            &dt_tar_v2,
            &[
                ("config/hypr/hyprland.lua", "-- lerp desktop v2\n", 0o644),
                ("config/lerp/settings.json", "{\"v\":2}\n", 0o644),
            ],
        );
        let upd_opts = UpdateOptions {
            local_runtime: Some(rt_tar_v1),
            local_desktop: Some(dt_tar_v2),
            local_assets: None,
            local_apple_emoji: None,
            manifest: None,
            version: Some("0.2.0".to_string()),
            dry_run: false,
            yes: true,
        };
        run_update_with_context(&upd_opts, &paths, &PrivilegeElevator::Root).unwrap();

        let ledger_v2 = InstallLedger::load(&paths.ledger_path).unwrap();
        assert_eq!(ledger_v2.version, "0.2.0");
        assert_eq!(ledger_v2.previous_version.as_deref(), Some("0.1.0"));
        assert_eq!(
            fs::read_to_string(paths.config_home.join("lerp/hypr/hyprland.lua")).unwrap(),
            "-- lerp desktop v2\n"
        );
        assert!(
            fs::symlink_metadata(prefix.join("releases/0.2.0/runtime"))
                .unwrap()
                .file_type()
                .is_symlink()
        );

        run_rollback_with_context(&paths, false, true).unwrap();
        let ledger_rb = InstallLedger::load(&paths.ledger_path).unwrap();
        assert_eq!(ledger_rb.version, "0.1.0");
        assert_eq!(
            fs::read_link(prefix.join("current")).unwrap(),
            PathBuf::from("releases/0.1.0/runtime")
        );
        assert_eq!(
            fs::read_to_string(paths.config_home.join("lerp/hypr/hyprland.lua")).unwrap(),
            "-- lerp desktop v1\n"
        );

        run_uninstall_with_context(&paths, true, false, true, &PrivilegeElevator::Root).unwrap();
        assert!(!prefix.join("current").exists());
        assert!(!prefix.join("releases").exists());
        assert!(!paths.etc_pam_dir.join("lerp-lock").exists());
        assert!(!paths.sys_bin_dir.join("hyprlerp-session").exists());
        assert!(!paths.sys_sessions_dir.join("hyprlerp.desktop").exists());
        assert!(!paths.ledger_path.exists());
        assert!(!paths.config_home.join("lerp").exists());
        assert_eq!(
            fs::read_to_string(paths.config_home.join("hypr/hyprland.lua")).unwrap(),
            "# my existing hypr config\n"
        );
    }

    #[test]
    fn merge_mode_creates_backup_and_new_fallback() {
        let tmp = TempDir::new("lerp-up-merge-test");
        let root = tmp.path();

        let prefix = root.join("opt/lerp");
        let paths = InstallPaths::for_test(root, prefix.clone());
        let catalog = PackagesCatalog::load_embedded().unwrap();
        let probe = fake_probe(root);

        let hypr_dir = paths.config_home.join("hypr");
        fs::create_dir_all(&hypr_dir).unwrap();
        fs::write(
            hypr_dir.join("hyprland.lua"),
            "-- old lerp\n# >>> Lerp user block\nmy_custom_var = 42\n# <<< Lerp user block\n",
        )
        .unwrap();
        fs::write(hypr_dir.join("custom.conf"), "# hand-crafted config\n").unwrap();

        let dt_tar = root.join("desktop-merge.tar");
        make_tar_file(
            &dt_tar,
            &[
                (
                    "config/hypr/hyprland.lua",
                    "-- new lerp v2\n# >>> Lerp user block\n# default\n# <<< Lerp user block\n",
                    0o644,
                ),
                ("config/hypr/custom.conf", "# upstream lerp custom\n", 0o644),
            ],
        );

        let opts = InstallOptions {
            local_runtime: None,
            local_desktop: Some(dt_tar),
            local_assets: None,
            local_apple_emoji: None,
            manifest: None,
            version: "0.1.0".to_string(),
            prefix: Some(prefix),
            user_only: true,
            profile: Profile::Core,
            config_mode: ConfigMode::Merge,
            skip_packages: true,
            skip_session: true,
            codecs: false,
            greeter: false,
            dry_run: false,
            yes: true,
        };
        run_install_with_context(&opts, &paths, &catalog, &probe).unwrap();

        let merged = fs::read_to_string(hypr_dir.join("hyprland.lua")).unwrap();
        assert!(merged.contains("-- new lerp v2"));
        assert!(merged.contains("my_custom_var = 42"));
        assert!(!merged.contains("# default"));

        assert_eq!(
            fs::read_to_string(hypr_dir.join("custom.conf")).unwrap(),
            "# hand-crafted config\n"
        );
        assert_eq!(
            fs::read_to_string(hypr_dir.join("custom.conf.new")).unwrap(),
            "# upstream lerp custom\n"
        );

        run_uninstall_with_context(&paths, false, false, true, &PrivilegeElevator::Root).unwrap();
        assert_eq!(
            fs::read_to_string(hypr_dir.join("hyprland.lua")).unwrap(),
            "-- old lerp\n# >>> Lerp user block\nmy_custom_var = 42\n# <<< Lerp user block\n"
        );
    }

    #[test]
    fn local_assets_apple_emoji_user_wiring_and_portal_cleanup() {
        let tmp = TempDir::new("lerp-up-assets-portal-test");
        let root = tmp.path();

        let prefix = root.join("opt/lerp");
        let paths = InstallPaths::for_test(root, prefix.clone());
        let catalog = PackagesCatalog::load_embedded().unwrap();
        let probe = fake_probe(root);

        // Pre-existing user icon directory should NOT be overwritten by assets symlink
        let user_adwaita = paths.data_home.join("icons/Adwaita");
        fs::create_dir_all(&user_adwaita).unwrap();
        fs::write(user_adwaita.join("user-marker"), "keep-me\n").unwrap();

        // Pre-existing user hyprland-portals.conf should NOT be overwritten
        let portals_conf = paths.config_home.join("xdg-desktop-portal/hyprland-portals.conf");
        fs::create_dir_all(portals_conf.parent().unwrap()).unwrap();
        fs::write(&portals_conf, "[preferred]\ndefault=custom\n").unwrap();

        let rt_tar = root.join("artifacts/runtime.tar");
        make_tar_file(
            &rt_tar,
            &[
                ("bin/Hyprland", "#!/bin/sh\nexit 0\n", 0o755),
                ("share/libinput/99-lerp.quirks", "[Quirk]\n", 0o644),
                ("qml/SettingsCore/qmldir", "module SettingsCore\n", 0o644),
                ("qml/LerpFiles/qmldir", "module LerpFiles\n", 0o644),
                (
                    "share/xdg-desktop-portal/portals/hyprland.portal",
                    "[portal]\nDBusName=org.freedesktop.impl.portal.desktop.hyprland\n",
                    0o644,
                ),
            ],
        );

        let dt_tar = root.join("artifacts/desktop.tar");
        make_tar_file(
            &dt_tar,
            &[
                ("config/hypr/hyprland.lua", "-- isolated\n", 0o644),
                ("config/quickshell/Mac/ui/qmldir", "module UI\n", 0o644),
                ("bin/lerp-start", "#!/bin/sh\necho start\n", 0o755),
                ("bin/hyprdecor-apply", "#!/bin/sh\necho decor\n", 0o755),
            ],
        );

        let assets_tar = root.join("artifacts/assets.tar");
        make_tar_file(
            &assets_tar,
            &[
                ("share/fonts/inter/Inter.ttc", "font-bytes", 0o644),
                ("share/fonts/jetbrains-mono/JB.ttf", "mono-bytes", 0o644),
                ("share/icons/MacOS-Like-Dark/index.theme", "[Icon Theme]\n", 0o644),
                ("share/icons/Adwaita/index.theme", "[Icon Theme]\n", 0o644),
            ],
        );

        let emoji_src = root.join("downloads/AppleColorEmoji.ttf");
        fs::create_dir_all(emoji_src.parent().unwrap()).unwrap();
        fs::write(&emoji_src, b"fake-emoji-ttf").unwrap();

        let opts = InstallOptions {
            local_runtime: Some(rt_tar),
            local_desktop: Some(dt_tar),
            local_assets: Some(assets_tar),
            local_apple_emoji: Some(emoji_src),
            manifest: None,
            version: "1.0.0".to_string(),
            prefix: Some(prefix.clone()),
            user_only: true,
            profile: Profile::Core,
            config_mode: ConfigMode::Isolated,
            skip_packages: true,
            skip_session: true,
            codecs: false,
            greeter: false,
            dry_run: false,
            yes: true,
        };
        run_install_with_context(&opts, &paths, &catalog, &probe).unwrap();

        // Runtime symlinks
        assert_eq!(
            fs::read_link(prefix.join("share")).unwrap(),
            PathBuf::from("current/share")
        );
        assert!(prefix.join("share/libinput/99-lerp.quirks").is_file());
        assert_eq!(
            fs::read_link(paths.data_home.join("lerp/qml/SettingsCore")).unwrap(),
            prefix.join("current/qml/SettingsCore")
        );
        assert_eq!(
            fs::read_link(paths.data_home.join("lerp/qml/LerpFiles")).unwrap(),
            prefix.join("current/qml/LerpFiles")
        );
        assert!(fs::symlink_metadata(paths.data_home.join("lerp/qml/LerpSystem")).is_err());

        // Desktop bin + quickshell/Lerp + UI symlinks
        assert_eq!(
            fs::read_link(paths.local_bin_dir.join("lerp-start")).unwrap(),
            prefix.join("releases/1.0.0/desktop/bin/lerp-start")
        );
        assert_eq!(
            fs::read_link(paths.local_bin_dir.join("hyprdecor-apply")).unwrap(),
            prefix.join("releases/1.0.0/desktop/bin/hyprdecor-apply")
        );
        assert_eq!(
            fs::read_link(paths.config_home.join("quickshell/Lerp")).unwrap(),
            PathBuf::from("Mac")
        );
        assert_eq!(
            fs::read_link(paths.data_home.join("lerp/qml/UI")).unwrap(),
            paths.config_home.join("quickshell/Lerp/ui")
        );

        // Assets symlinks + preserved non-symlink Adwaita dir + AppleColorEmoji
        assert_eq!(
            fs::read_link(paths.data_home.join("fonts/lerp-inter")).unwrap(),
            prefix.join("releases/1.0.0/assets/share/fonts/inter")
        );
        assert_eq!(
            fs::read_link(paths.data_home.join("fonts/lerp-jetbrains-mono")).unwrap(),
            prefix.join("releases/1.0.0/assets/share/fonts/jetbrains-mono")
        );
        assert_eq!(
            fs::read_link(paths.data_home.join("icons/MacOS-Like-Dark")).unwrap(),
            prefix.join("releases/1.0.0/assets/share/icons/MacOS-Like-Dark")
        );
        assert!(!fs::symlink_metadata(&user_adwaita)
            .unwrap()
            .file_type()
            .is_symlink());
        assert_eq!(
            fs::read_to_string(user_adwaita.join("user-marker")).unwrap(),
            "keep-me\n"
        );
        assert_eq!(
            fs::read(paths.data_home.join("fonts/apple-emoji/AppleColorEmoji.ttf")).unwrap(),
            b"fake-emoji-ttf"
        );

        // User portal wiring created even in --user-only mode, existing portals.conf untouched
        let dbus_svc = paths
            .data_home
            .join("dbus-1/services/org.freedesktop.impl.portal.desktop.hyprland.service");
        let systemd_unit = paths
            .config_home
            .join("systemd/user/xdg-desktop-portal-hyprland.service");
        let portal_file = paths
            .data_home
            .join("xdg-desktop-portal/portals/hyprland.portal");
        assert!(dbus_svc.is_file());
        assert!(systemd_unit.is_file());
        assert!(portal_file.is_file());
        let dbus_text = fs::read_to_string(&dbus_svc).unwrap();
        assert!(dbus_text.contains(&format!(
            "Exec={}/current/libexec/xdg-desktop-portal-hyprland",
            prefix.display()
        )));
        let unit_text = fs::read_to_string(&systemd_unit).unwrap();
        assert!(unit_text.contains(&format!(
            "ExecStart={}/current/libexec/xdg-desktop-portal-hyprland",
            prefix.display()
        )));
        assert_eq!(
            fs::read_to_string(&portals_conf).unwrap(),
            "[preferred]\ndefault=custom\n"
        );

        // Uninstall removes all Lerp-managed files/symlinks, keeps user Adwaita & pre-existing portals.conf
        run_uninstall_with_context(&paths, true, false, true, &PrivilegeElevator::Root).unwrap();
        assert!(!prefix.exists());
        assert!(fs::symlink_metadata(paths.local_bin_dir.join("lerp-start")).is_err());
        assert!(fs::symlink_metadata(paths.data_home.join("fonts/lerp-inter")).is_err());
        assert!(fs::symlink_metadata(paths.data_home.join("icons/MacOS-Like-Dark")).is_err());
        assert!(!paths.data_home.join("fonts/apple-emoji/AppleColorEmoji.ttf").exists());
        assert!(fs::symlink_metadata(paths.config_home.join("quickshell/Lerp")).is_err());
        assert!(fs::symlink_metadata(paths.data_home.join("lerp/qml/UI")).is_err());
        assert!(fs::symlink_metadata(paths.data_home.join("lerp/qml/SettingsCore")).is_err());
        assert!(!dbus_svc.exists());
        assert!(!systemd_unit.exists());
        assert!(!portal_file.exists());
        assert_eq!(
            fs::read_to_string(user_adwaita.join("user-marker")).unwrap(),
            "keep-me\n"
        );
        assert_eq!(
            fs::read_to_string(&portals_conf).unwrap(),
            "[preferred]\ndefault=custom\n"
        );
    }

    #[test]
    fn user_portal_wiring_creates_and_cleans_default_portals_conf() {
        let tmp = TempDir::new("lerp-up-portal-default-test");
        let root = tmp.path();
        let prefix = root.join("opt/lerp");
        let paths = InstallPaths::for_test(root, prefix.clone());
        let catalog = PackagesCatalog::load_embedded().unwrap();
        let probe = fake_probe(root);

        let opts = InstallOptions {
            local_runtime: None,
            local_desktop: None,
            local_assets: None,
            local_apple_emoji: None,
            manifest: None,
            version: "1.0.0".to_string(),
            prefix: Some(prefix),
            user_only: true,
            profile: Profile::Core,
            config_mode: ConfigMode::Isolated,
            skip_packages: true,
            skip_session: true,
            codecs: false,
            greeter: false,
            dry_run: false,
            yes: true,
        };
        run_install_with_context(&opts, &paths, &catalog, &probe).unwrap();

        let portals_conf = paths.config_home.join("xdg-desktop-portal/hyprland-portals.conf");
        let conf_text = fs::read_to_string(&portals_conf).unwrap();
        assert!(conf_text.contains("default=hyprland;gtk"));
        assert!(conf_text.contains("org.freedesktop.impl.portal.ScreenCast=hyprland"));
        assert!(conf_text.contains("org.freedesktop.impl.portal.Screenshot=hyprland"));

        run_uninstall_with_context(&paths, false, false, true, &PrivilegeElevator::Root).unwrap();
        assert!(!portals_conf.exists());
    }

    #[test]
    fn session_script_nvidia_and_isolated_config_generation() {
        let iso = crate::session::render_session_script(Path::new("/opt/lerp"), ConfigMode::Isolated);
        assert!(iso.contains(r#"export PATH="$prefix/bin:$HOME/.local/bin:$PATH""#));
        assert!(iso.contains(
            r#"export QML_IMPORT_PATH="${XDG_DATA_HOME:-$HOME/.local/share}/lerp/qml:$prefix/qml${QML_IMPORT_PATH:+:$QML_IMPORT_PATH}""#
        ));
        assert!(iso.contains("export XDG_SESSION_TYPE=wayland"));
        assert!(iso.contains("export XDG_CURRENT_DESKTOP=Hyprland"));
        assert!(iso.contains("export XDG_SESSION_DESKTOP=Hyprland"));
        assert!(iso.contains("export QT_QPA_PLATFORM=wayland"));
        assert!(iso.contains("MacOS-Like-Dark"));
        assert!(iso.contains("export XCURSOR_THEME=MacOS-Like-Dark"));
        assert!(iso.contains("export HYPRCURSOR_THEME=MacOS-Like-Dark"));
        assert!(iso.contains("export QS_ICON_THEME=MacOS-Like-Dark"));
        assert!(iso.contains("export XCURSOR_SIZE=24"));
        assert!(iso.contains("export HYPRCURSOR_SIZE=24"));
        assert!(iso.contains("[ -d /sys/module/nvidia_drm ] || [ -e /dev/nvidia0 ]"));
        assert!(iso.contains("export GBM_BACKEND=nvidia-drm"));
        assert!(iso.contains("export __GLX_VENDOR_LIBRARY_NAME=nvidia"));
        assert!(iso.contains("export LIBVA_DRIVER_NAME=nvidia"));
        assert!(iso.contains("export NVD_BACKEND=direct"));
        assert!(iso.contains(
            r#"export LERP_HYPR_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/lerp/hypr""#
        ));
        assert!(iso.contains(r#"-- -c "$LERP_HYPR_CONFIG_DIR/hyprland.lua""#));
        assert!(iso.contains(r#"exec "$prefix/bin/Hyprland" -c "$LERP_HYPR_CONFIG_DIR/hyprland.lua""#));

        let merge = crate::session::render_session_script(Path::new("/opt/lerp"), ConfigMode::Merge);
        assert!(!merge.contains("LERP_HYPR_CONFIG_DIR"));
        assert!(merge.contains(r#"exec "$prefix/bin/start-hyprland" --no-nixgl --path "$prefix/bin/Hyprland" "$@""#));
        assert!(merge.contains(r#"exec "$prefix/bin/Hyprland" "$@""#));
    }

    #[test]
    fn gpu_vendor_detection_and_vaapi_package_resolution_across_all_distros() {
        use crate::packages::GpuVendor;

        let tmp = TempDir::new("lerp-up-pci-gpu-test");
        let pci = tmp.path();
        let add_pci = |slot: &str, vendor: &str, class: &str| {
            let dir = pci.join(slot);
            fs::create_dir_all(&dir).unwrap();
            fs::write(dir.join("vendor"), format!("{vendor}\n")).unwrap();
            fs::write(dir.join("class"), format!("{class}\n")).unwrap();
        };

        // Non-display Intel PCI devices (host bridge, NIC) must not trigger Intel VA-API.
        add_pci("0000:00:00.0", "0x8086", "0x060000");
        add_pci("0000:00:1f.6", "0x8086", "0x020000");
        assert!(crate::distro::detect_gpu_vendors_in(pci).is_empty());

        add_pci("0000:03:00.0", "0x1002", "0x030000");
        assert_eq!(crate::distro::detect_gpu_vendors_in(pci), vec![GpuVendor::Amd]);

        add_pci("0000:01:00.0", "0x10de", "0x030200");
        assert_eq!(
            crate::distro::detect_gpu_vendors_in(pci),
            vec![GpuVendor::Amd, GpuVendor::Nvidia]
        );

        add_pci("0000:00:02.0", "0x8086", "0x038000");
        assert_eq!(
            crate::distro::detect_gpu_vendors_in(pci),
            vec![GpuVendor::Intel, GpuVendor::Amd, GpuVendor::Nvidia]
        );

        let catalog = PackagesCatalog::load_embedded().unwrap();
        let expected: &[(&str, GpuVendor, &[&str])] = &[
            ("arch", GpuVendor::Intel, &["intel-media-driver"]),
            ("fedora", GpuVendor::Intel, &["libva-intel-media-driver"]),
            ("ubuntu", GpuVendor::Intel, &["intel-media-va-driver"]),
            ("debian", GpuVendor::Intel, &["intel-media-va-driver"]),
            ("opensuse", GpuVendor::Intel, &["intel-media-driver"]),
            ("arch", GpuVendor::Amd, &[]),
            ("fedora", GpuVendor::Amd, &["mesa-va-drivers"]),
            ("ubuntu", GpuVendor::Amd, &["mesa-va-drivers"]),
            ("debian", GpuVendor::Amd, &["mesa-va-drivers"]),
            ("opensuse", GpuVendor::Amd, &["Mesa-libva"]),
            ("arch", GpuVendor::Nvidia, &["libva-nvidia-driver"]),
            ("fedora", GpuVendor::Nvidia, &["libva-nvidia-driver"]),
            ("ubuntu", GpuVendor::Nvidia, &["nvidia-vaapi-driver"]),
            ("debian", GpuVendor::Nvidia, &["nvidia-vaapi-driver"]),
            ("opensuse", GpuVendor::Nvidia, &["libva-nvidia-driver"]),
        ];
        for &(distro, vendor, want) in expected {
            assert_eq!(
                catalog.gpu_vaapi_packages(distro, &[vendor]),
                want,
                "mismatch for {distro}/{vendor}"
            );
        }
        assert_eq!(
            catalog.gpu_vaapi_packages("fedora", &[GpuVendor::Intel, GpuVendor::Nvidia]),
            vec!["libva-intel-media-driver", "libva-nvidia-driver"]
        );

        let mut fake_fedora = fake_probe(pci);
        fake_fedora.distro_key = Some("fedora".to_string());
        fake_fedora.gpu_vendors = vec![GpuVendor::Intel, GpuVendor::Amd];
        let mut fake_spec = catalog.distro("fedora").unwrap().clone();
        fake_spec.query_cmd = vec!["nonexistent-query-tool-for-test".to_string()];
        let missing = compute_missing_packages(
            &fake_fedora,
            &catalog,
            "fedora",
            &fake_spec,
            Profile::Core,
        );
        assert!(missing.contains(&"libva-intel-media-driver".to_string()));
        assert!(missing.contains(&"mesa-va-drivers".to_string()));

        let rec = catalog
            .capabilities
            .iter()
            .find(|c| c.id == "screen-recording")
            .expect("screen-recording capability missing");
        assert_eq!(rec.tier, Tier::Required);
        for d in ["arch", "fedora", "ubuntu", "debian", "opensuse"] {
            let pkgs = rec.packages_for(d);
            assert!(pkgs.iter().any(|p| p == "wf-recorder"), "{d} missing wf-recorder");
            assert!(
                pkgs.iter().any(|p| p == "ffmpeg" || p == "ffmpeg-free"),
                "{d} missing ffmpeg"
            );
        }
        for cap in &catalog.capabilities {
            for d in ["arch", "fedora", "ubuntu", "debian", "opensuse"] {
                assert!(
                    !cap.packages_for(d).iter().any(|p| p.contains("gpu-screen-recorder")),
                    "gpu-screen-recorder must not be auto-installed ({}/{d})",
                    cap.id
                );
            }
        }
    }

    #[test]
    fn seed_default_wallpapers_copies_missing_and_preserves_existing() {
        let tmp = TempDir::new("lerp-test-wallpapers");
        let dt_dest = tmp.path().join("desktop");
        let src_dir = dt_dest.join("config/quickshell/Mac/assets/wallpapers");
        fs::create_dir_all(&src_dir).unwrap();
        fs::write(src_dir.join("Golden Gate-dark.png"), b"dark-default").unwrap();
        fs::write(src_dir.join("Golden Gate-light.png"), b"light-default").unwrap();

        let wp_dir = tmp.path().join("Pictures/Wallpapers");
        fs::create_dir_all(&wp_dir).unwrap();
        fs::write(wp_dir.join("Golden Gate-dark.png"), b"user-custom").unwrap();

        seed_default_wallpapers(&dt_dest, &wp_dir).unwrap();

        assert_eq!(
            fs::read(wp_dir.join("Golden Gate-dark.png")).unwrap(),
            b"user-custom"
        );
        assert_eq!(
            fs::read(wp_dir.join("Golden Gate-light.png")).unwrap(),
            b"light-default"
        );
    }
}
