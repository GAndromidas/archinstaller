# ArchInstaller

**A full Arch Linux installer plus a hardware-aware post-install configurator.**

`archiso-install.sh` installs Arch Linux from the official Arch ISO onto a
selected disk. `install.sh` remains the separate post-install configurator for
an existing Arch Linux or EndeavourOS system.

```
./install.sh
```

---

## Contents

- [Full installation from the Arch ISO](#full-installation-from-the-arch-iso)
- [Features](#features)
- [Requirements](#requirements)
- [Quick start](#quick-start)
- [Installation modes](#installation-modes)
- [Command-line options](#command-line-options)
- [What the post-install configurator does](#what-the-existing-post-install-configurator-does)
- [Resuming an interrupted install](#resuming-an-interrupted-install)
- [Logs](#logs)
- [Safety model](#safety-model)
- [Troubleshooting](#troubleshooting)
- [License](#license)

---

## Full installation from the Arch ISO

Boot the **official Arch Linux ISO in UEFI mode** and connect it to the
internet. The live ISO does not include Git or curl, so install the small
download/bootstrap tools first, then clone the project and launch the installer
as root. The installer installs Gum into the temporary live ISO session when
needed, then guides you through the choices with arrow-key menus:

```bash
pacman -Sy --needed git curl pciutils
git clone https://github.com/GAndromidas/archinstaller.git
cd archinstaller
bash ./archiso-install.sh
```

For Wi-Fi, connect from the ISO with `iwctl` before running these commands.
During installation, if `curl`, `git`, `lspci`, or `gum` is missing, the
installer installs its corresponding package into the temporary live ISO
environment before touching the target disk.

The recommended `Standard` profile reflects this project's current desktop
setup: KDE Plasma with KDE's Plasma Login Manager (`plasma-login-manager`,
`plasmalogin.service`), Btrfs subvolumes (`@`, `@home`, `@log`, `@pkg`),
systemd-boot, Athens timezone, US console keymap, English and Greek locales,
zstd-compressed zram, Snapper, and the project's app and shell configuration.
Standard and Minimal also use the Darkly desktop/widget style, Kora icons, and
the configured Plasma panels. The thermal-monitor widget is included. Personal
wallpapers, weather locations, and hardware-specific sensor selections are not
copied; the desktop uses Plasma's default wallpaper and those widgets can be
configured after installation.
The `Minimal` profile is a lean KDE Plasma desktop with essential apps; `Server`
is headless. Both desktop profiles include KDE's Plasma Login Manager and
automatically sign in to the new account. The installer selects CPU
microcode and firmware from detected hardware, and only adds a graphics stack
for desktop profiles and the detected GPU vendor. NVIDIA's open driver is
selected only when the card is identifiable as Turing or newer; older or
unidentified cards get a visible warning and the Mesa/Nouveau fallback.

| Profile | Installs |
|---|---|
| `standard` (default) | KDE Plasma desktop, audio, terminal, current app set, SSH, and project configuration |
| `minimal` | Lean KDE Plasma desktop, audio, terminal, and essential apps |
| `server` | Base system, SSH, Docker, and server utilities; no desktop |

The wizard uses arrow keys to choose the profile, filesystem, optional Gaming
Mode, optional AUR packages, and target disk. It asks for the account name and
computer name in short input fields and shows a full review before erasing
anything. Games are off by default and are offered only for Standard.
Advanced users can still choose options with `--profile standard|minimal|server`
and `--filesystem btrfs|ext4`; `host` remains a compatibility alias for
`standard`. `--gaming` / `--no-gaming` and `--aur` / `--no-aur` can also
preselect those choices. `--no-aur` skips optional AUR applications; the
Darkly/Kora appearance packages are always built from AUR for desktop profiles.
See `bash ./archiso-install.sh --help`.

**This is a destructive installer.** It supports UEFI/systemd-boot only,
offers Btrfs or ext4, and does not offer disk encryption. It erases every
partition on one explicitly selected whole disk, creates a 1 GiB EFI partition
and a root partition. The Gum disk menu excludes mounted disks and the ISO boot
disk; the installer never chooses a disk automatically. After reviewing the
plan, confirm the erase action and type the selected device path as a final
safeguard. Back up anything important and verify the device path carefully.
No swap partition is created. Network-dependent firewall and
Flatpak setup runs through a retrying first-boot service. AUR packages are
community-maintained. The required Darkly and Kora theme packages are also
community-maintained and are built during installation; review and trust their
PKGBUILDs before proceeding.

**Automatic sign-in:** Standard and Minimal start the new user's Plasma
session without showing a login prompt. Anyone with physical access can reach
that account's desktop, so this is unsuitable for shared or unattended
devices. To restore the login prompt after installation, remove the `User` and
`Session` entries under `[Autologin]` in `/etc/plasmalogin.conf`.

You can inspect the package and disk plan without formatting or requiring a
network connection. Hardware-specific details in this preview require
`pciutils` (`lspci`); otherwise the installer reports that it is using generic
hardware defaults:

```bash
bash ./archiso-install.sh --dry-run
```

The full installer stages the project in the ISO's RAM-backed `/run` before
partitioning and leaves its source files under `/opt/archinstaller` in the new
system. The target disk must still be unmounted and cannot be the ISO boot
disk. It does not copy system data, Wi-Fi credentials, or existing accounts.
Review the installer's final summary and exact disk confirmation before
continuing. The installer repeats the path prompt if the typed value does not
match exactly; cancelling before a match leaves the disk untouched.

After the target is unmounted, the installer asks whether to reboot into the
new system. Before rebooting, remove the Arch ISO/USB or select the installed
disk in your firmware boot menu; in a VM, detach the ISO or switch the boot
order to the installed disk. Otherwise the firmware boots the live installer
again instead of the new system.

---

## Features

- **Hardware-aware CPU configuration** — Intel/AMD detection with the correct microcode package
- **Hardware-aware GPU selection** — AMD/Intel stacks and supported NVIDIA open drivers; avoids unrelated vendor stacks
- **Storage detection** — NVMe/SSD/HDD reported, kernel scheduler defaults kept
- **Desktop environment detection** — KDE Plasma 6+, GNOME 46+, Cosmic get DE-specific tweaks
- **Laptop detection and configuration** — manufacturer/model-aware power and function-key handling
- **Security hardening** — UFW or Firewalld, plus Fail2ban with SSH jail protection
- **Gaming Mode** (optional) — Steam, Wine, Ananicy-Cpp, MangoHud, Goverlay, Heroic, LACT (AMD GPU control), and multilib setup for supported desktop profiles
- **AMD P-State detection** with kernel cmdline enablement where supported
- **Wake-on-LAN configuration** for wired desktops (explicit opt-in)
- **Zsh + Oh My Zsh + Starship prompt**, pre-configured
- **Three bootloaders supported by `install.sh`** — GRUB, systemd-boot, and Limine — each with configured timeouts and kernel params
- **Resumable installs** — re-running after an interruption skips completed steps
- **Dry-run mode** — preview every step with no changes made to your system

## Requirements

### Full installer (`archiso-install.sh`)

- The official Arch Linux ISO booted in UEFI mode
- Root shell (the official ISO logs in as root) and a working internet connection
- One explicitly selected whole disk whose contents can be erased
- A terminal for the Gum wizard, password entry, and disk confirmation

### Post-install configurator (`install.sh`)

- A fresh Arch Linux or EndeavourOS installation
- A regular (non-root) user account with `sudo` privileges and an active internet connection
- At least 2 GB of free disk space
- One supported bootloader already installed: GRUB, systemd-boot, or Limine

## Quick start

For an already installed Arch Linux or EndeavourOS system:

```bash
git clone https://github.com/GAndromidas/archinstaller.git
cd archinstaller
./install.sh
```

You'll be walked through an interactive menu to pick an installation mode, and
prompted before anything destructive (bootloader/kernel changes) happens. Everything
else proceeds automatically with progress shown in a live dashboard.

Want to see what would happen first, with zero changes to your system?

```bash
./install.sh --dry-run
```

## Installation modes (`install.sh` only)

| Mode         | Best for                              | What you get                                             |
|--------------|----------------------------------------|-----------------------------------------------------------|
| **Standard** | Intermediate users, daily-driver setups | Full package set, all recommended tools and configuration |
| **Minimal**  | New users, lightweight installs        | Essential tools only, smaller footprint                   |
| **Server**   | Headless machines                       | SSH, Docker-ready, server utilities — no desktop packages, no Gaming Mode |

The existing post-install configurator offers Gaming Mode during
Standard/Minimal runs (it is skipped automatically in Server mode). The full
installer offers Standard and Minimal KDE desktops plus a headless Server
profile; `host` remains a CLI alias for Standard. Gaming packages are offered
only in the full installer's Standard profile.

## Command-line options (`install.sh`)

```
-h, --help      Show the help message and exit
-v, --verbose   Enable verbose output (show all package installation details)
-q, --quiet     Quiet mode (minimal output)
-d, --dry-run   Preview what will be installed without making changes
-a, --auto      Automatically select the recommended installation mode
-y, --yes       Non-interactive mode: accept safe/default prompts automatically
-c, --check     Read-only health check (runs scripts/verify.sh, changes nothing)
```

`--yes` will never trigger the final automatic reboot — it always leaves that
decision to you. Destructive/irreversible choices (like bootloader and kernel
parameter changes) are still confirmed interactively even in `--yes` mode.

```bash
./install.sh --auto --yes     # fully unattended, recommended mode, no reboot prompt
./install.sh --verbose        # see full package manager output as it happens
```

## What the existing post-install configurator does

The installer runs 10 steps end to end, shown live in the dashboard. Steps marked
*(ask)* pause for confirmation before making changes:

| # | Step | Notes |
|---|------|-------|
| 1 | System Preparation *(ask)* | Mirrors, multilib repo, pacman display settings, locale generation |
| 2 | Shell Setup | Zsh, Oh My Zsh, Starship |
| 3 | Yay Installation | AUR helper build |
| 4 | Programs Installation | Mode- and DE-specific package set from `configs/programs.yaml` |
| 5 | Gaming Mode *(optional)* | Skipped in Server mode; declining is not treated as a failure |
| 6 | Bootloader & Kernel Configuration *(ask)* | GRUB / systemd-boot / Limine, kernel params, initramfs (GRUB: kernels, snapshots, second OS via os-prober, native resolution) |
| 7 | System Services | Hardware detection, laptop function-key/power handling, memory/storage reporting |
| 8 | Fail2ban Setup | SSH jail protection |
| 9 | Wake-on-LAN Configuration | Wired desktops only, explicit opt-in (default: off) |
| 10 | Maintenance | Cleanup, orphan removal, final system checks |

## Resuming an interrupted install

Progress is tracked in `/var/tmp/archinstaller.state`. If the installer is
interrupted (power loss, closed terminal, `Ctrl+C`), just run `./install.sh` again
— completed steps are detected and skipped automatically. (This state file is not
written in `--dry-run` mode.)

## Logs

| File | Contents |
|------|----------|
| `/var/tmp/archinstaller.log` | Full installation log — every command's output |
| `/var/tmp/archinstaller.state` | Step-by-step progress, used for resuming |

If something fails, the log is the first place to look — the dashboard shows a
short summary, but the log has full command output for the failing step.

## Verifying the install after reboot

The install log only shows what happened *during* setup — it can't confirm
things that only make sense on a fully booted system: whether the bootloader
actually works on a cold boot, whether the GPU driver actually loaded,
whether fail2ban's SSH jail is active under real (low) load, whether
Wake-on-LAN survived the reboot, whether snapshots actually mounted.

After rebooting, run:

```bash
bash scripts/verify.sh          # summary
bash scripts/verify.sh --verbose  # with extra detail (cmdline, driver names, etc.)
./install.sh --check            # same summary via the installer entry point (read-only)
```

It's entirely read-only — no writes, safe to run any time, as many times as
you like. It checks boot mode, kernel params, CPU/GPU drivers, storage
scheduler, firewall/fail2ban's actual live state, Wake-on-LAN, shell setup,
and (if installed) gaming tools, then prints a pass/warning/fail summary.

## Safety model

- **Nothing destructive happens without confirmation.** Steps that touch disk
  partitioning-adjacent things (bootloader config, kernel parameters) always pause
  for an explicit yes/no, even in `--yes` mode.
- **`--yes` never auto-reboots.** You always get to choose when to reboot.
- **`--dry-run` makes zero changes.** Every module has a hard preview guard at the
  top that prints what it *would* do and exits before touching your system.
- **Idempotent by design.** Config file edits (pacman.conf, GRUB, systemd-boot
  entries, sysctl, etc.) check for existing entries before writing, so re-running
  the installer doesn't produce duplicate config blocks.
- **Declining optional steps isn't a failure.** Gaming Mode, for example, can be
  skipped without affecting the rest of the install or being reported as an error.

## Troubleshooting

**The installer stopped partway through.**
Check `/var/tmp/archinstaller.log` for the failing step's output, fix the
underlying issue (usually a network blip or a package no longer in the
repos/AUR), then just re-run `./install.sh` — it resumes from where it left off.

**A package failed to install.**
Transient pacman/AUR failures (locked database, flaky mirror) are retried
automatically a few times before being reported as a failure. If a specific
package genuinely fails, it's listed in the final summary; everything else still
gets installed.

**I want to start over from scratch.**
Delete the state file and re-run: `rm /var/tmp/archinstaller.state`.

**Gum is unavailable in the Arch ISO.**
The full ISO installer installs Gum from the official Arch repositories into
the live session before opening the wizard. If that package install fails,
connect to the network and rerun the installer; it does not silently fall back
to text prompts. The separate post-install configurator retains its own
plain-text fallback.

## License

MIT — see [LICENSE](LICENSE).
