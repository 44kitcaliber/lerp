# Security policy

Lerp is a **snapshot repository**, not a distribution or a
package. It has no release channel, no binary artefacts and no security-response team.
This file describes what is actually supported and what a report can expect.

## Supported versions

| Version | Supported |
| --- | --- |
| The current `HEAD` of this repository (or the latest tag, if any) | Best effort |
| Older commits, forks, downstream copies and distro packages | No |

There are no backports, LTS branches or advisory feed. Parts of the `mac` shell and lock
screen UI originate from [MacShell](https://github.com/0-ss/MacShell) (MIT) and are maintained in
that repository; see [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md). Fixes land on the
current tree only.

## Reporting a vulnerability

Use the **private vulnerability reporting / security advisory feature of the repository
host** (on GitHub: *Security → Advisories → Report a vulnerability*). Do not open a
public issue for an unpatched vulnerability.

Please include:

- the commit (`git rev-parse HEAD`) and the affected file or helper;
- the distribution, Hyprland version, Quickshell version and whether UWSM is in use;
- a minimal reproduction that does not contain secrets or personal paths;
- the impact you believe it has, and any suggested fix.

There is no guaranteed response time, no bounty and no paid support. Reports are
handled on a best-effort basis by whoever maintains the checkout. If the report concerns
imported upstream shell code, it may need to go upstream as well; say so in the report
rather than assuming this repository can patch every upstream surface.

**Do not include** credentials, tokens, full home paths, monitor serial numbers or
private session state. `scripts/export.sh --check` rejects those in the repository, and
issues/advisories should follow the same rule.

## Trust model, without marketing

Lerp installs into an existing user session. It is not sandboxed and does not
try to be.

- **Installer.** `install.sh`/`uninstall.sh` run as the user and never use root. They
  copy files, build one compositor plugin and keep backups. They do not install
  packages, enable services or write outside the configured XDG roots (plus the
  documented `$HOME` fallbacks).
- **Runtime shell.** Lerp is one long-lived Quickshell process with the user's full
  rights. LerpLock is a separate process by design so a shell crash cannot drop the lock;
  that is isolation between two processes, not a security boundary.
- **Plugins.** Plugin QML runs in-process and unsandboxed. Manifest *capabilities* are a
  review aid, not a sandbox. Review a plugin before enabling it, exactly as you would
  review any script you run. See `mac/config/quickshell/Mac/docs/TRUST.md`.
- **Window plugin.** `hyprdecor` is a native C++ plugin loaded into the compositor.
  A bug there has compositor privileges. It is built from source (`hyprdecor`); the
  installer does not download a prebuilt binary. It is ABI-fragile: rebuild after every
  Hyprland update, as `build-hyprdecor` does.
- **Network.** The installer and the lifecycle helpers do not call the network
  themselves, with two deliberate exceptions: `bin/lerp-update` runs
  `git fetch`/`git pull` against the configured remote, and
  `bin/lerp-bootstrap --packages/--aur` invokes pacman/paru, which download
  packages. An update additionally runs the newly fetched `install.sh` and migrations
  as your user: treat the remote and its history as trusted code, exactly as you would
  for any dotfiles repository. `scripts/release.sh` never uploads and never uses the network. The shell itself has user-visible widgets (weather, app store,
  updates) that make their own requests; review those like any other app integration.
- **Privilege escalation is explicit.** `bin/lerp-bootstrap` uses `sudo` only for
  `--system` or `--packages`, and only after confirmation (or `--yes` in a script
  you wrote). Default and `--check` modes never elevate. `bin/lerp-setup` prints
  `localectl`/`timedatectl` commands and asks before running them; `--yes` never
  elevates.
- **Releases and signatures.** There is no package, installer binary or automatic
  updater. Tags created with `scripts/release.sh --tag` are annotated, and GPG-signed
  only when `git tag -s` works on the maintainer's machine. An annotated tag that is not
  signed is a normal possible outcome: verify with `git tag -v` and do not assume a
  signature exists. Tarballs are plain `git archive` output with a local `SHA256SUMS`
  file; anyone can rebuild them from the same commit.
- **No telemetry.** Nothing in this repository phones home, and there is no crash
  reporter, analytics endpoint or update server.

## What is not a vulnerability

- The desktop looks like macOS, or a theme/plugin changes colours: cosmetic.
- A plugin you enabled can do what the manifest declares it can do. Capabilities are
  review metadata, not enforcement.
- Missing AppArmor/SELinux profiles, missing sandboxing, or the absence of a security
  team: documented design limits, not hidden bugs.
- A deleted backup, a changed `config.json` or an edited user file caused by you: see
  [`docs/install.md`](docs/install.md) and restore from
  `$XDG_STATE_HOME/lerp/backups/`.
- Third-party packages, Quickshell, Hyprland, portals or fonts: report those to their
  maintainers. This repository only records the package names it expects.

## Recovery and rollback

Security incidents and ordinary breakage share the same recovery paths:

- `bin/lerp-update --rollback` restores the commit recorded before the previous
  update, then reinstalls. It is a git operation, not a package transaction.
- Installer backups and update config tarballs live under
  `$XDG_STATE_HOME/lerp/backups/`.
- A system-level snapshot (Snapper, Limine, btrfs snapshots) is an optional extra you
  configure yourself; this repository does not install or require one.

See [`docs/release.md`](docs/release.md) and
`lerp-reload` and `lerp-session` logs.
