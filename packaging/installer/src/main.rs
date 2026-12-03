mod archive;
mod codecs;
mod config_sync;
mod distro;
mod doctor;
mod fs_ops;
mod install;
mod ledger;
mod packages;
mod session;

use clap::{Parser, Subcommand};
use distro::probe_system;
use doctor::run_doctor;
use install::{
    run_install, run_rollback, run_uninstall, run_update, InstallOptions, UpdateOptions,
};
use packages::PackagesCatalog;
use std::path::PathBuf;
use std::process::ExitCode;

#[derive(Parser)]
#[command(
    name = "lerp-up",
    version,
    about = "Zero-dependency static multi-distro installer and manager for Lerp"
)]
struct Cli {
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    /// Inspect host distro, ABI, portals, conflicts, and package capabilities
    Probe {
        /// Output machine-readable JSON
        #[arg(long)]
        json: bool,
    },

    /// Install Lerp runtime, desktop configs, host dependencies, and session integration
    Install(InstallOptions),

    /// Update an existing Lerp installation (reuses runtime when SHA-256 is unchanged)
    Update(UpdateOptions),

    /// Roll back to the previous Lerp release recorded in ledger.json
    Rollback {
        /// Print planned actions without modifying the system
        #[arg(long)]
        dry_run: bool,

        /// Assume yes for confirmation prompts
        #[arg(long, short = 'y')]
        yes: bool,
    },

    /// Remove Lerp runtime, session files, and restore backed-up user configs
    Uninstall {
        /// Also remove Lerp-specific config directory (~/.config/lerp)
        #[arg(long)]
        purge_config: bool,

        /// Print planned actions without modifying the system
        #[arg(long)]
        dry_run: bool,

        /// Assume yes for confirmation prompts
        #[arg(long, short = 'y')]
        yes: bool,
    },

    /// Verify runtime integrity, ABI shims, portals, PAM, and session configuration
    Doctor {
        /// Installation prefix override
        #[arg(long)]
        prefix: Option<PathBuf>,
    },
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    match dispatch(cli.command) {
        Ok(code) => code,
        Err(err) => {
            eprintln!("error: {err}");
            ExitCode::from(1)
        }
    }
}

fn dispatch(cmd: Commands) -> Result<ExitCode, String> {
    match cmd {
        Commands::Probe { json } => {
            let catalog = PackagesCatalog::load_embedded()?;
            let report = probe_system(&catalog)?;
            if json {
                let out = serde_json::to_string_pretty(&report)
                    .map_err(|e| format!("failed to serialize probe JSON: {e}"))?;
                println!("{out}");
            } else {
                report.print_human();
            }
            Ok(ExitCode::SUCCESS)
        }
        Commands::Install(opts) => {
            run_install(opts)?;
            Ok(ExitCode::SUCCESS)
        }
        Commands::Update(opts) => {
            run_update(opts)?;
            Ok(ExitCode::SUCCESS)
        }
        Commands::Rollback { dry_run, yes } => {
            run_rollback(dry_run, yes)?;
            Ok(ExitCode::SUCCESS)
        }
        Commands::Uninstall {
            purge_config,
            dry_run,
            yes,
        } => {
            run_uninstall(purge_config, dry_run, yes)?;
            Ok(ExitCode::SUCCESS)
        }
        Commands::Doctor { prefix } => {
            let report = run_doctor(prefix)?;
            report.print();
            if report.passed() {
                Ok(ExitCode::SUCCESS)
            } else {
                Ok(ExitCode::from(1))
            }
        }
    }
}
