# Arch Linux Bootable Container (bootc) for Hetzner Cloud

Deploy **Arch Linux** as an **immutable, image-based OS** on **Hetzner Cloud VPS** servers using [bootc](https://github.com/bootc-dev/bootc) (bootable containers). Build your OS as an OCI container image, flash it to a Hetzner server, and manage upgrades atomically with built-in rollback.

Based on [bootcrew/arch-bootc](https://github.com/bootcrew/arch-bootc) with systemd-boot.

## Why Use This?

- **Immutable infrastructure** - your server OS is defined in a `Containerfile`, versioned in git, and reproducible
- **Atomic upgrades** - `bootc upgrade` stages a new image; reboot switches to it; previous image stays as rollback
- **No manual package management** - packages are baked into the image at build time
- **Hetzner-ready** - scripts handle UEFI boot, EFI partition setup, disk flashing from rescue mode, and network config
- **OCI-native** - the OS image is a standard container image stored in any OCI registry

## Features

- Arch Linux running as a bootable OCI container on Hetzner Cloud
- Automated disk image generation and flashing via rescue mode
- systemd-boot with automatic kernel and EFI sync
- Atomic OS upgrades with rollback via `bootc upgrade`
- k3s (lightweight Kubernetes) with systemd service
- Tailscale VPN integration
- UFW firewall with cloud-safe defaults
- SSH key-only authentication, root login disabled
- Pre-configured dev environment (Go, Node.js, Neovim, tmux, zsh)

## Architecture

```
Containerfile.base      # bootcrew/arch-bootc base (compiles bootc from source)
Containerfile           # Your custom image (packages, users, dotfiles, SSH keys)
scripts/
  build.sh              # Build and push container image to registry
  generate-disk.sh      # Generate bootable.img and push via oras
  flash-disk.sh         # Flash disk from Hetzner rescue mode (handles EFI fix)
  verify-disk.sh        # Verify disk setup before rebooting
  post-boot.sh          # Post-boot verification and setup
```

## Quick Start

### 1. Fork and customize

Fork this repo and edit the `Containerfile`:
- Replace the SSH public key with yours
- Change the username from `bupd` to yours
- If you change the default username, update any matching paths/users in boot-time services such as `files/tmux-main.service`
- The git config comes from the dotfiles; change it there
- Add/remove packages as needed
- Update or remove the dotfiles clone

### 2. Build

```sh
# Build base + custom image and push to GHCR
cp .env.example .env
# Edit .env with a GHCR token
./scripts/build.sh

# One-off single-registry push
./scripts/build.sh ghcr.io/bupd/bootc your-github-username your-ghcr-token
```

This takes 20-40 minutes (compiles bootc from source with Rust).

GHCR packages are created on first push to `ghcr.io/<owner>/<image>`. For local pushes, use a GitHub token with `write:packages`; for private pulls, it also needs `read:packages`.

GitHub Actions publishes to `ghcr.io/${{ github.repository_owner }}/bootc` using the built-in `GITHUB_TOKEN`. It runs when a merge to main changes the image, or by hand with a tag of your choice. `latest` always gets a dated tag with the same digest, such as `20261227`. Pushing needs `skopeo`. A second build on the same day replaces that day's tag.

Before anything is pushed, `check-image.sh` stops the build if root is not locked, if it finds credential files or private keys outside `/usr`, or if `bootc container lint` fails.

### 3. Generate bootable disk image

```sh
# Generate disk image, compress, and push to configured BOOTC_IMAGE_REFS via oras
./scripts/generate-disk.sh

# One-off single-registry push
./scripts/generate-disk.sh ghcr.io/bupd/bootc your-github-username your-ghcr-token
```

The first `BOOTC_IMAGE_REFS` entry is used as the source image. The compressed disk image (~1.7 GiB) gets pushed as `<image-ref>:disk-latest` and `<image-ref>:disk-<YYYYMMDD>` for each configured registry, after `check-disk.sh` has found the bootloader, kernel, and initrd on the ESP. This needs `mtools`. To flash an older build, set `DISK_TAG=disk-<YYYYMMDD>` for `flash-disk.sh`.

### 4. Flash to Hetzner server

From the Hetzner Cloud Console:
1. Enable rescue mode (Rescue tab, choose linux64)
2. Power Cycle the server (Power tab)
3. SSH into rescue: `ssh root@<server-ip>`

Then run the flash script:

```sh
curl -sL https://raw.githubusercontent.com/bupd/arch-bootc-hetzner/main/scripts/flash-disk.sh -o flash-disk.sh
chmod +x flash-disk.sh
./flash-disk.sh <registry/repo> <username> <password>
```

This script:
- Pulls the compressed disk image via oras
- Writes it to `/dev/sda` with dd
- Resizes the root partition to fill the disk
- Checks that the ESP holds `EFI/BOOT/BOOTX64.EFI`, and stops if it does not. Do not reboot in that case
- On an older image with the OSTree layout, copies systemd-boot, kernel, initramfs, and loader config to the ESP

### 5. Verify before rebooting

```sh
curl -sL https://raw.githubusercontent.com/bupd/arch-bootc-hetzner/main/scripts/verify-disk.sh -o verify-disk.sh
chmod +x verify-disk.sh
./verify-disk.sh
```

Checks: EFI bootloader, loader config, kernel/initramfs, root UUID (if the boot entry names one), deployment, SSH keys, networkd, partition size.

### 6. Reboot into Arch

1. Disable rescue mode (Hetzner Console, Rescue tab)
2. Power Cycle (Power tab)
3. Wait 1-2 minutes
4. `ssh <your-user>@<server-ip>`

### 7. Post-boot setup

```sh
./scripts/post-boot.sh
```

Then manually:
```sh
# Re-authenticate tailscale
sudo tailscale up

# Import GPG key (for git signing)
gpg --import your-private-key.asc

# Change hostname
sudo hostnamectl set-hostname <new-name>
```

## Upgrades

After updating the Containerfile:

```sh
# Rebuild and push
./scripts/build.sh <registry/repo> <username> <password>

# On the server
sudo bootc upgrade
sudo reboot
```

A host follows `ghcr.io/bupd/bootc:latest`. If a running host still tracks another source, for example a local build, switch it once:

```sh
# Use a GitHub token with read:packages if the GHCR package is private.
printf '%s\n' "$GHCR_TOKEN" | sudo podman login --authfile /etc/ostree/auth.json ghcr.io -u <github-user> --password-stdin
sudo chmod 0600 /etc/ostree/auth.json
sudo bootc switch ghcr.io/bupd/bootc:latest
sudo reboot
```

After that, `sudo bootc upgrade` pulls from GHCR.

With the composefs layout, bootc writes to the ESP itself. On hosts with the OSTree layout, the image keeps the ESP in sync twice:
- on every successful boot (`bootc-sync-esp.service`) as a repair path
- on shutdown after `ostree-finalize-staged.service` (`bootc-sync-esp-finalize.service`) so staged upgrades copy the correct loader state before the next boot

The previous image remains as a rollback entry in systemd-boot.

If a build is bad, go back to a dated one, and return to `latest` once it is fixed:

```sh
sudo bootc switch ghcr.io/bupd/bootc:<YYYYMMDD>
sudo reboot
```

## Known Issues

### EFI bootloader on older images

`generate-disk.sh` uses the composefs backend. With it, bootc writes systemd-boot, the loader entry, kernel, and initramfs to the EFI System Partition (ESP) itself.

Images with the older OSTree layout have these files on the root partition, where UEFI firmware does not look. `flash-disk.sh` still copies them to the ESP for such images. See [bootc-dev/bootc#865](https://github.com/bootc-dev/bootc/issues/865).

### Why upgrades could previously fail to boot

OSTree staged deployments delay bootloader updates until shutdown in `ostree-finalize-staged.service`. Syncing the ESP immediately after `bootc upgrade` is therefore too early and can leave the ESP with stale loader entries or the wrong default entry. This repo now syncs the ESP after OSTree finalization and preserves the exact `loader.conf` generated under `/boot` instead of guessing a default entry.

See:
- [OSTree staged deployments](https://ostreedev.github.io/ostree/deployment/)
- [OSTree bootloader flow](https://ostreedev.github.io/ostree/bootloaders/)

## Recover a broken Hetzner host after a bad upgrade

Root has no password, so emergency mode gives no shell. Recovery always goes through the Hetzner rescue system.

If the machine drops into emergency mode with an error like `couldn't find specified OSTree root`, repair the ESP from Hetzner rescue mode instead of reflashing:

```sh
curl -sL https://raw.githubusercontent.com/bupd/arch-bootc-hetzner/main/scripts/repair-esp.sh -o repair-esp.sh
chmod +x repair-esp.sh
./repair-esp.sh /dev/sda
./verify-disk.sh /dev/sda
reboot
```

This rebuilds the ESP from the installed root filesystem's active `/boot/loader*` state.

This works only on hosts with the OSTree layout. With the composefs layout, which `generate-disk.sh` installs, the boot files exist only on the ESP and the script stops without changing anything. Pick the previous entry in the boot menu, or reflash.

### Arch is not officially supported by bootc

bootc officially targets Fedora/CentOS. Arch support is community-maintained via [bootcrew/arch-bootc](https://github.com/bootcrew/arch-bootc). Key workarounds:
- Uses systemd-boot instead of GRUB (Arch GRUB lacks BLS support)
- Builds bootc from source (AUR package is incomplete)
- Relocates `/var` to `/usr/lib/sysimage` for pacman compatibility

### Hetzner-specific notes

- Hetzner Cloud VPS uses UEFI (not legacy BIOS)
- Default disk is `/dev/sda` (305 GiB QEMU HARDDISK)
- Rescue mode is Debian-based with oras/zstd available via apt
- If SSH breaks, use the rescue system. Root is locked and no user has a password, so the VNC console shows boot messages but does not let you log in
- `qemu-guest-agent` is included for Hetzner integration (graceful shutdown, IP reporting)

## Included Software

### Packages
base-devel, bat, bind, bind-tools, buildah, btop, chromium, crane, curl, fastfetch, fd, fzf, gcc, git, github-cli, gnupg, go, gopls, grub, helm, htop, iproute2, jq, k3s, k9s, kubectl, lazygit, less, lsof, lua, luarocks, make, man-db, mosh, neovim, net-tools, nodejs, npm, openssh, podman-compose, podman-docker, python, qemu-full, qemu-guest-agent, ripgrep, rsync, skopeo, stow, sudo, tailscale, tmux, traceroute, tree, ufw, unzip, vim, wget, yq, zsh

### Services (enabled)
sshd, systemd-networkd, systemd-resolved, systemd-timesyncd, tailscaled, qemu-guest-agent, ufw, ensure-mosh-firewall, ensure-homebrew, tmux-main, k3s, bootc-sync-esp

### Developer CLIs
- Claude Code (`claude`)
- OpenAI Codex CLI (`codex`)
- GitHub CLI (`gh`)
- fastfetch, btop
- Homebrew (`brew`) via `/home/linuxbrew/.linuxbrew`
- `docker` is provided by `podman-docker`, and `/etc/containers/nodocker` is precreated to suppress Podman's compatibility banner

### Mosh + tmux
- `mosh-server` is installed in the image via the `mosh` package
- UFW allows UDP `60000:61000` for mosh sessions
- `ensure-mosh-firewall.service` re-applies the Mosh UFW rule at boot if it is missing from either IPv4 or IPv6 rules
- `tmux-main.service` creates a detached `main` tmux session for `bupd` on every boot
- Standard Mosh usage is still `mosh <user>@<server-ip>` because `mosh-server` is launched per connection over SSH
- Upstream `mosh-server` is intentionally not run as a boot-persistent daemon because it exits if no client connects within 60 seconds
- After login, attach to the boot-created workspace with `tmux attach -t main`

### Homebrew
- Homebrew is installed into `/home/linuxbrew/.linuxbrew` to keep it in the writable user space layer
- `/etc/profile.d/homebrew.sh` exposes `brew` in login shells without relying on a user-specific shell rc file
- `ensure-homebrew.service` bootstraps Homebrew and applies the managed Brewfile on boot
- The managed Brewfile tracks host Homebrew formulae, casks, Go tools, and npm packages

### Security
- Root account locked, no emergency shell
- Password auth disabled (key-only SSH)
- Wheel group with passwordless sudo
- UFW firewall enabled

## Credits

- [bootcrew/arch-bootc](https://github.com/bootcrew/arch-bootc) for the base Arch bootc image
- [bootc](https://github.com/bootc-dev/bootc) for image-based Linux
- [oras](https://oras.land/) for OCI artifact distribution
- [Yorick Peterse's blog post](https://yorickpeterse.com/articles/self-hosting-my-websites-using-bootable-containers/) for inspiration

## License

[MIT](LICENSE)
