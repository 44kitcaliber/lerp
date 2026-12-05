# Publishing `lerp-bin` to the AUR

`lerp-bin` packages Lerp's versioned GitHub Release tarballs (`lerp-runtime`, `lerp-desktop`, `lerp-assets`, and `lerp-up`) cleanly into `/opt/lerp` and `/usr` without touching `$HOME` inside `PKGBUILD`. On first login, `hyprlerp-session` automatically runs `lerp-user-setup --auto` to initialize `~/.config`, portals, default wallpapers, and VM defaults.

## One-time AUR account setup

1. Create an account at https://aur.archlinux.org/register (if you don't already have one).
2. Generate a dedicated SSH key and add the public key to your AUR account settings:
   ```sh
   ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_aur -C "me@dpejoh.com"
   cat ~/.ssh/id_ed25519_aur.pub
   ```
3. Add an SSH host entry in `~/.ssh/config`:
   ```sshconfig
   Host aur.archlinux.org
     IdentityFile ~/.ssh/id_ed25519_aur
     User aur
   ```
4. Verify SSH access:
   ```sh
   ssh -T aur@aur.archlinux.org
   ```

## Publishing a tagged release (e.g. `v0.1.0`)

AUR forbids rolling/unversioned `-bin` packages (`SKIP` checksums), so always publish from a real GitHub Release tag (`v0.1.0`, `v0.2.0`, etc.):

```sh
# 1. Update PKGBUILD + .SRCINFO from GitHub Release SHA256SUMS
./packaging/aur/update-aur.sh v0.1.0

# 2. Optional: test-build the package locally
(cd packaging/aur/lerp-bin && makepkg -f)

# 3. Publish to aur.archlinux.org/lerp-bin.git
./packaging/aur/update-aur.sh v0.1.0 --push
```

Once pushed, Arch users install Lerp with:

```sh
paru -S lerp-bin
# or
yay -S lerp-bin
```
