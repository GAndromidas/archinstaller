#!/usr/bin/env bash
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROFILE="standard"
PROFILE_SPECIFIED=false
FILESYSTEM="btrfs"
FILESYSTEM_SPECIFIED=false
TARGET_DISK=""
DRY_RUN=false
GAMING=""
AUR_INSTALL=false
AUR_CHOICE=""
AUR_INSTALL_FAILED=false
THEME_INSTALL_FAILED=false
INSTALL_USER=""
HOSTNAME=""
TARGET_ROOT="/mnt/archinstaller-target"
TARGET_IS_SSD=false
TARGET_HAS_DISCARD=false
STAGE_DIR=""
TEMP_SUDOERS=""
LOG_FILE="/tmp/archinstaller-iso.log"

usage() {
  cat <<'EOF'
ArchInstaller full installation from the official Arch ISO

Usage: bash ./archiso-install.sh [options]

Options:
  --profile standard|minimal|server
                           Select the install profile (default: standard)
  --filesystem btrfs|ext4 Select the root filesystem (default: btrfs)
  --disk /dev/DEVICE      Select the whole disk; still requires confirmation
  --gaming                Include the optional gaming package set
  --no-gaming             Skip the optional gaming package set
  --aur                   Install optional AUR applications
  --no-aur                Skip optional AUR applications (default)
  --dry-run               Show the plan without mounting, formatting or installing
  -h, --help              Show this help

This script must be run as root from the official Arch ISO in UEFI mode.
Interactive installation uses Gum menus; the disk is never selected
automatically. Standard and Minimal always install the requested Darkly/Kora
desktop theme from AUR; --no-aur only skips optional AUR applications. The final
wipe shows the target disk and requires typing yes to confirm.
EOF
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

info() {
  printf '%s\n' "$*"
  printf '%s\n' "$*" >>"$LOG_FILE" 2>/dev/null || true
}

log_command() {
  info "+ $*"
  "$@" 2>&1 | tee -a "$LOG_FILE"
}

cleanup() {
  local rc=$?
  if [[ -n "$TEMP_SUDOERS" && -f "$TEMP_SUDOERS" ]]; then
    rm -f -- "$TEMP_SUDOERS"
  fi
  if [[ -n "$STAGE_DIR" && "$STAGE_DIR" == /run/archinstaller-stage.* && -d "$STAGE_DIR" ]]; then
    rm -rf -- "$STAGE_DIR"
  fi
  if (( rc != 0 )); then
    printf '\nInstallation stopped (exit %d). The target may remain mounted at %s for inspection.\n' "$rc" "$TARGET_ROOT" >&2
    printf 'Installer log: %s\n' "$LOG_FILE" >&2
  fi
}
trap cleanup EXIT

while (($#)); do
  case "$1" in
    --profile)
      (($# >= 2)) || die "--profile needs a value"
      PROFILE="$2"
      PROFILE_SPECIFIED=true
      shift 2
      ;;
    --filesystem)
      (($# >= 2)) || die "--filesystem needs a value"
      FILESYSTEM="$2"
      FILESYSTEM_SPECIFIED=true
      shift 2
      ;;
    --disk)
      (($# >= 2)) || die "--disk needs a value"
      TARGET_DISK="$2"
      shift 2
      ;;
    --gaming)
      GAMING=true
      shift
      ;;
    --no-gaming)
      GAMING=false
      shift
      ;;
    --aur)
      AUR_INSTALL=true
      AUR_CHOICE=specified
      shift
      ;;
    --no-aur)
      AUR_INSTALL=false
      AUR_CHOICE=specified
      shift
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $1 (use --help)"
      ;;
  esac
done

case "$PROFILE" in
  host) PROFILE="standard" ;;
  standard|minimal|server) ;;
  *) die "Unsupported profile: $PROFILE" ;;
esac
case "$FILESYSTEM" in btrfs|ext4) ;; *) die "Unsupported filesystem: $FILESYSTEM" ;; esac

if (( EUID != 0 )); then
  die "Run this installer as root from the Arch ISO (the ISO already logs in as root)."
fi
if [[ ! -d /sys/firmware/efi ]]; then
  die "This full-installer release supports UEFI systems only."
fi
if ! mountpoint -q /run/archiso/bootmnt; then
  die "Arch ISO boot media was not detected at /run/archiso/bootmnt; refusing to run on an installed system."
fi
[[ -f "$PROJECT_DIR/scripts/lib/archiso.sh" ]] ||
  die "Could not find scripts/lib/archiso.sh next to this installer."
source "$PROJECT_DIR/scripts/lib/archiso.sh"

for required in pacstrap genfstab arch-chroot sfdisk wipefs partprobe udevadm \
  lsblk findmnt mount umount mkfs.fat blkid systemctl pacman; do
  command -v "$required" >/dev/null 2>&1 || die "Required Arch ISO tool is missing: $required"
done

if [[ "$DRY_RUN" != true ]]; then
  declare -a ISO_TOOL_PACKAGES=()
  for tool in curl git lspci gum; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      ISO_TOOL_PACKAGES+=("$(archiso_iso_package_for_tool "$tool")")
    fi
  done
  if ((${#ISO_TOOL_PACKAGES[@]})); then
    info "Installing missing Arch ISO runtime tools into the live environment: ${ISO_TOOL_PACKAGES[*]}"
    log_command pacman -Sy --needed --noconfirm "${ISO_TOOL_PACKAGES[@]}" ||
      die "Could not install required ISO tools; no target disk has been changed."
  fi
  for required in curl git lspci gum; do
    command -v "$required" >/dev/null 2>&1 || die "Required Arch ISO tool is unavailable after bootstrap: $required"
  done
elif ! command -v lspci >/dev/null 2>&1; then
  info "WARNING: pciutils/lspci is unavailable; dry-run hardware detection will use generic defaults."
fi

if [[ ! -f "$PROJECT_DIR/configs/programs.yaml" ]]; then
  die "Could not find configs/programs.yaml next to this script."
fi

# Stage the project in RAM before disk changes and preserve the installer files
# on the new system. The chosen target itself must still be unmounted.
STAGE_DIR="$(mktemp -d /run/archinstaller-stage.XXXXXX)"
mkdir -p "$STAGE_DIR/project"
cp -a "$PROJECT_DIR/archiso-install.sh" "$PROJECT_DIR/install.sh" \
  "$PROJECT_DIR/README.md" "$PROJECT_DIR/LICENSE" "$STAGE_DIR/project/"
cp -a "$PROJECT_DIR/configs" "$STAGE_DIR/project/"
cp -a "$PROJECT_DIR/scripts" "$STAGE_DIR/project/"
PROJECT_DIR="$STAGE_DIR/project"

archiso_source_disk() {
  local source parent
  source="$(findmnt -rn -o SOURCE --target /run/archiso/bootmnt 2>/dev/null || true)"
  source="${source%%[*}"
  [[ -b "$source" ]] || return 0
  parent="$(lsblk -s -nrpo NAME "$source" 2>/dev/null | tail -n 1)"
  printf '%s\n' "${parent:-$source}"
}

disk_is_safe() {
  local disk="$1" disk_type source_disk child mountpoints mounted=false is_iso_source=false
  local is_readonly=false readonly_field size_bytes has_active_swap=false swap_entry swap_source
  [[ -b "$disk" ]] || return 1
  disk_type="$(lsblk -dnro TYPE "$disk" 2>/dev/null || true)"
  readonly_field="$(lsblk -dnro RO "$disk" 2>/dev/null || true)"
  if [[ "$readonly_field" == 1 ]]; then
    is_readonly=true
  fi
  size_bytes="$(lsblk --bytes -dnro SIZE "$disk" 2>/dev/null || true)"
  source_disk="$(archiso_source_disk)"
  if [[ -n "$source_disk" && "$(readlink -f "$disk")" == "$(readlink -f "$source_disk")" ]]; then
    is_iso_source=true
  fi
  mountpoints="$(lsblk -nrpo MOUNTPOINTS "$disk" 2>/dev/null | sed '/^[[:space:]]*$/d')"
  [[ -z "$mountpoints" ]] || mounted=true
  while IFS= read -r child; do
    [[ -n "$child" ]] || continue
    if findmnt -rn -S "$child" >/dev/null 2>&1; then
      mounted=true
      break
    fi
  done < <(lsblk -nrpo NAME "$disk" 2>/dev/null)
  while IFS= read -r swap_entry; do
    [[ -n "$swap_entry" ]] || continue
    swap_entry="${swap_entry//\\040/ }"
    swap_source="$swap_entry"
    if [[ ! -b "$swap_source" ]]; then
      swap_source="$(findmnt -rn -o SOURCE --target "$swap_source" 2>/dev/null || true)"
      swap_source="${swap_source%%[*}"
    fi
    [[ -b "$swap_source" ]] || continue
    while IFS= read -r child; do
      [[ -n "$child" ]] || continue
      if [[ "$(readlink -f "$child" 2>/dev/null || true)" == \
        "$(readlink -f "$swap_source" 2>/dev/null || true)" ]]; then
        has_active_swap=true
        break 2
      fi
    done < <(lsblk -nrpo NAME "$disk" 2>/dev/null)
  done < <(awk 'NR > 1 {print $1}' /proc/swaps 2>/dev/null)
  archiso_disk_candidate_from_fields "$disk_type" "$mounted" "$is_iso_source" \
    "$is_readonly" "$size_bytes" "$has_active_swap"
}

list_candidate_disks() {
  local disk details size model
  local found=false
  while IFS= read -r disk; do
    [[ -n "$disk" ]] || continue
    disk_is_safe "$disk" || continue
    details="$(lsblk -dnpo SIZE,MODEL "$disk" 2>/dev/null || true)"
    size="${details%% *}"
    model="${details#* }"
    [[ "$model" == "$details" ]] && model="(model not reported)"
    printf '  %-18s %-8s %s\n' "$disk" "$size" "$model"
    found=true
  done < <(lsblk -dpn -o NAME 2>/dev/null)
  [[ "$found" == true ]]
}

declare -a BASE_PACKAGES=()
declare -a APP_PACKAGES=()
declare -a DESKTOP_AUR_PACKAGES=()
declare -a AUR_PACKAGES=()
declare -a AUR_BUILD_PACKAGES=()
declare -a FLATPAK_PACKAGES=()
declare -a GAMING_PACMAN=()
declare -a GAMING_AUR=()
declare -a GAMING_FLATPAK=()
declare -a FIRMWARE_PACKAGES=()
declare -a GPU_PACKAGES=()
declare -a GPU_NOTICES=()
declare -a FINAL_PACKAGES=()

log_error() { printf 'ERROR: %s\n' "$*" >&2; }
log_debug() { :; }
# shellcheck source=scripts/lib/config.sh
source "$PROJECT_DIR/scripts/lib/config.sh"

load_profile_packages() {
  local programs="$PROJECT_DIR/configs/programs.yaml"
  local gaming="$PROJECT_DIR/configs/gaming_mode.yaml"
  local descriptions=()
  case "$PROFILE" in
  host|standard)
      read_yaml_packages_with_desc "$programs" ".pacman.packages" APP_PACKAGES descriptions
      local essentials=()
      read_yaml_packages_with_desc "$programs" ".essential.default" essentials descriptions
      APP_PACKAGES+=("${essentials[@]}")
      local kde_packages=()
      read_yaml_packages "$programs" ".desktop_environments.kde.install" kde_packages
      APP_PACKAGES+=(plasma-meta "${kde_packages[@]}" plymouth)
      read_yaml_packages_with_desc "$programs" ".aur.desktop" DESKTOP_AUR_PACKAGES descriptions
      read_yaml_packages_with_desc "$programs" ".aur.default" AUR_PACKAGES descriptions
      read_yaml_packages_with_desc "$programs" ".flatpak.kde.default" FLATPAK_PACKAGES descriptions
      ;;
    minimal)
      read_yaml_packages_with_desc "$programs" ".essential.minimal" APP_PACKAGES descriptions
      read_yaml_packages_with_desc "$programs" ".aur.desktop" DESKTOP_AUR_PACKAGES descriptions
      read_yaml_packages_with_desc "$programs" ".aur.minimal" AUR_PACKAGES descriptions
      read_yaml_packages_with_desc "$programs" ".flatpak.kde.minimal" FLATPAK_PACKAGES descriptions
      ;;
    server)
      read_yaml_packages_with_desc "$programs" ".essential.server" APP_PACKAGES descriptions
      ;;
  esac

  BASE_PACKAGES=(base linux linux-headers mkinitcpio sudo networkmanager dosfstools
    zsh zsh-autosuggestions zsh-syntax-highlighting starship git curl fastfetch)
  case "$PROFILE" in
    host|standard)
      BASE_PACKAGES+=(bluez-utils cups cups-filters power-profiles-daemon pacman-contrib flatpak
        bc cronie ethtool eza fzf rate-mirrors rsync usbutils yq zoxide
        ufw fail2ban openssh zram-generator plasma-meta plasma-login-manager pciutils)
      ;;
    minimal)
      BASE_PACKAGES+=(plasma-desktop plasma-login-manager konsole dolphin ark plasma-nm plasma-pa
        pipewire-audio pipewire-alsa pipewire-pulse wireplumber xdg-desktop-portal-kde
        bat btop eza fzf zoxide ttf-hack-nerd kdeplasma-addons kdeconnect bluedevil bluez-utils
        cups cups-filters kscreen plasma-systemmonitor plasma-vault power-profiles-daemon
        powerdevil print-manager flatpak)
      ;;
    server)
      BASE_PACKAGES+=(openssh ufw fail2ban pciutils)
      ;;
  esac
  if [[ "$FILESYSTEM" == btrfs ]]; then
    BASE_PACKAGES+=(btrfs-progs snapper snap-pac)
  fi

  local cpu_vendor="unknown" is_vm=false package line gpu_vendor
  HAVE_AMD_GPU=false
  if grep -q "AuthenticAMD" /proc/cpuinfo; then cpu_vendor="amd"; fi
  if grep -q "GenuineIntel" /proc/cpuinfo; then cpu_vendor="intel"; fi
  if command -v systemd-detect-virt >/dev/null 2>&1 && systemd-detect-virt --quiet --vm; then
    is_vm=true
  fi
  if [[ "$is_vm" != true ]]; then
    package="$(archiso_cpu_microcode_package "$cpu_vendor" 2>/dev/null || true)"
    if [[ -n "$package" ]]; then
      archiso_add_unique BASE_PACKAGES "$package"
    fi
  fi

  local lspci_lines usb_lines gpu_multilib=false
  lspci_lines="$(lspci -nn 2>/dev/null || true)"
  usb_lines=""
  command -v lsusb >/dev/null 2>&1 && usb_lines="$(lsusb 2>/dev/null || true)"

  if [[ "$GAMING" == true ]]; then
    gpu_multilib=true
  fi

  scan_hardware_lines() {
    local detect_gpu="$1" detected_line detected_package detected_vendor
    while IFS= read -r detected_line; do
      [[ -n "$detected_line" ]] || continue
      while IFS= read -r detected_package; do
        [[ -n "$detected_package" ]] && archiso_add_unique FIRMWARE_PACKAGES "$detected_package"
      done < <(archiso_firmware_packages_for_line "$detected_line")
      if [[ "$detect_gpu" == true ]] &&
        [[ "$detected_line" =~ (VGA.compatible.controller|3D.controller|Display.controller) ]]; then
        detected_vendor="$(archiso_gpu_vendor_from_line "$detected_line")"
        [[ "$detected_vendor" == amd ]] && HAVE_AMD_GPU=true
        if [[ "$detected_vendor" == nvidia ]] &&
          ! archiso_nvidia_open_supported "$detected_line"; then
          GPU_NOTICES+=("NVIDIA GPU is older or could not be identified as Turing+; using Mesa/Nouveau fallback. Install a matching legacy driver manually if needed.")
        fi
        while IFS= read -r detected_package; do
          [[ -n "$detected_package" ]] && archiso_add_unique GPU_PACKAGES "$detected_package"
        done < <(archiso_gpu_packages "$detected_vendor" "$gpu_multilib" "$detected_line" 2>/dev/null || true)
      fi
    done
  }
  local desktop_profile=false
  if [[ "$PROFILE" == host || "$PROFILE" == standard || "$PROFILE" == minimal ]]; then
    desktop_profile=true
  fi
  scan_hardware_lines "$desktop_profile" <<<"$lspci_lines"
  scan_hardware_lines false <<<"$usb_lines"

  if [[ ${#FIRMWARE_PACKAGES[@]} -eq 0 ]]; then
    FIRMWARE_PACKAGES+=(linux-firmware)
  fi
  if [[ ${#FIRMWARE_PACKAGES[@]} -gt 0 ]]; then
    BASE_PACKAGES+=("${FIRMWARE_PACKAGES[@]}")
  fi
  APP_PACKAGES+=("${GPU_PACKAGES[@]}")
  if [[ "$GAMING" == true ]]; then
    read_yaml_packages_with_desc "$gaming" ".pacman.packages" GAMING_PACMAN descriptions
    for package in "${GAMING_PACMAN[@]}"; do
      [[ "$package" == lact && "$HAVE_AMD_GPU" != true ]] && continue
      archiso_add_unique APP_PACKAGES "$package"
    done
    read_yaml_packages_with_desc "$gaming" ".aur.packages" GAMING_AUR descriptions
    read_yaml_packages_with_desc "$gaming" ".flatpak.packages" GAMING_FLATPAK descriptions
    for package in "${GAMING_AUR[@]}"; do archiso_add_unique AUR_PACKAGES "$package"; done
    for package in "${GAMING_FLATPAK[@]}"; do archiso_add_unique FLATPAK_PACKAGES "$package"; done
  fi

  local -a combined=()
  for package in "${BASE_PACKAGES[@]}" "${APP_PACKAGES[@]}"; do
    [[ -n "$package" ]] && archiso_add_unique combined "$package"
  done
  FINAL_PACKAGES=("${combined[@]}")
}

install_selected_aur() {
  local -a packages=("${DESKTOP_AUR_PACKAGES[@]}")
  local package aur_build_dir="/home/$INSTALL_USER/.cache/archinstaller-yay"
  if [[ "$AUR_INSTALL" == true ]]; then
    for package in "${AUR_PACKAGES[@]}"; do archiso_add_unique packages "$package"; done
  fi
  ((${#packages[@]})) || return 0
  arch-chroot "$TARGET_ROOT" runuser -u "$INSTALL_USER" -- \
    mkdir -p "/home/$INSTALL_USER/.cache"
  TEMP_SUDOERS="$TARGET_ROOT/etc/sudoers.d/99-archinstaller-temporary"
  printf '%s ALL=(ALL:ALL) NOPASSWD: /usr/bin/pacman\n' "$INSTALL_USER" >"$TEMP_SUDOERS"
  chmod 0440 "$TEMP_SUDOERS"
  if ! arch-chroot "$TARGET_ROOT" visudo -cf /etc/sudoers.d/99-archinstaller-temporary; then
    rm -f -- "$TEMP_SUDOERS"
    TEMP_SUDOERS=""
    AUR_INSTALL_FAILED=true
    if ((${#DESKTOP_AUR_PACKAGES[@]})); then THEME_INSTALL_FAILED=true; fi
    info "WARNING: Could not validate temporary AUR build permissions; required desktop themes and selected AUR applications were skipped."
    return 0
  fi
  if ! arch-chroot "$TARGET_ROOT" runuser -u "$INSTALL_USER" -- git clone --depth 1 \
    https://aur.archlinux.org/yay.git "$aur_build_dir" ||
    ! arch-chroot "$TARGET_ROOT" runuser -u "$INSTALL_USER" -- \
      bash -c 'cd "$1" && makepkg -si --noconfirm' _ "$aur_build_dir"; then
    info "WARNING: Failed to build yay; required desktop themes and selected AUR applications were not installed. See $LOG_FILE."
    AUR_INSTALL_FAILED=true
    if ((${#DESKTOP_AUR_PACKAGES[@]})); then THEME_INSTALL_FAILED=true; fi
    rm -f -- "$TEMP_SUDOERS"
    TEMP_SUDOERS=""
    arch-chroot "$TARGET_ROOT" rm -rf "$aur_build_dir" || true
    return 0
  fi
  if ((${#DESKTOP_AUR_PACKAGES[@]})) &&
    ! arch-chroot "$TARGET_ROOT" runuser -u "$INSTALL_USER" -- \
      yay -S --needed --noconfirm "${DESKTOP_AUR_PACKAGES[@]}"; then
    AUR_INSTALL_FAILED=true
    THEME_INSTALL_FAILED=true
    info "WARNING: Required Darkly/Kora packages failed. Retry after boot with: yay -S ${DESKTOP_AUR_PACKAGES[*]}"
  fi
  if [[ "$AUR_INSTALL" == true && ${#AUR_PACKAGES[@]} -gt 0 ]] &&
    ! arch-chroot "$TARGET_ROOT" runuser -u "$INSTALL_USER" -- \
      yay -S --needed --noconfirm "${AUR_PACKAGES[@]}"; then
    AUR_INSTALL_FAILED=true
    info "WARNING: Some optional AUR applications failed. Retry after boot with: yay -S ${AUR_PACKAGES[*]}"
  fi
  arch-chroot "$TARGET_ROOT" rm -rf "$aur_build_dir"
  rm -f -- "$TEMP_SUDOERS"
  TEMP_SUDOERS=""
}

ui_choose() {
  local prompt="$1"
  shift
  local selected
  if ! selected="$(gum choose --header "$prompt" "$@")"; then
    die "Setup cancelled. No target disk has been changed."
  fi
  printf '%s\n' "$selected"
}

ui_input() {
  local prompt="$1" placeholder="${2:-}" value
  local -a gum_args=(input --prompt "$prompt")
  if [[ -n "$placeholder" ]]; then
    gum_args+=(--placeholder "$placeholder")
  fi
  if ! value="$(gum "${gum_args[@]}")"; then
    die "Setup cancelled. No target disk has been changed."
  fi
  printf '%s\n' "$value"
}

select_install_options() {
  local selection
  if [[ "$DRY_RUN" == true ]]; then
    [[ -n "$GAMING" ]] || GAMING=false
    return
  fi
  [[ -t 0 && -r /dev/tty ]] || die "Interactive installation requires a terminal."

  gum style --border rounded --padding "1 2" \
    "$(printf '%s\n' \
      'ArchInstaller | Full Arch Linux installation' \
      'Use Up/Down and Enter to choose; Esc cancels. The first option is recommended.')"

  if [[ "$PROFILE_SPECIFIED" != true ]]; then
    selection="$(ui_choose "Choose your installation type" \
      "Standard - KDE Plasma desktop (recommended)" \
      "Minimal - lean KDE Plasma desktop with essential apps" \
      "Server - headless system with SSH and Docker")"
    PROFILE="$(archiso_profile_from_menu_choice "$selection")" ||
      die "Unknown installation profile selection: $selection"
  fi

  if [[ "$FILESYSTEM_SPECIFIED" != true ]]; then
    selection="$(ui_choose "Choose the root filesystem" \
      "Btrfs - snapshots and separate subvolumes (recommended)" \
      "ext4 - simple single-root filesystem")"
    FILESYSTEM="$(archiso_filesystem_from_menu_choice "$selection")" ||
      die "Unknown filesystem selection: $selection"
  fi

  if [[ -z "$GAMING" ]]; then
    if [[ "$PROFILE" == standard ]]; then
      selection="$(ui_choose "Add the optional Gaming Mode package set?" \
        "No gaming packages (recommended)" \
        "Yes - add Steam, Wine, and gaming tools")"
      [[ "$selection" == "Yes - add Steam, Wine, and gaming tools" ]] && GAMING=true || GAMING=false
    else
      GAMING=false
    fi
  fi
}

select_aur_option() {
  local selection
  if [[ "$DRY_RUN" == true || -n "$AUR_CHOICE" || "$AUR_INSTALL" == true ||
    ${#AUR_PACKAGES[@]} -eq 0 ]]; then
    return
  fi
  selection="$(ui_choose "Optional community-maintained AUR applications require building PKGBUILDs" \
    "Skip optional AUR applications (recommended)" \
    "Build the optional AUR applications")"
  [[ "$selection" == "Build the optional AUR applications" ]] && AUR_INSTALL=true
  AUR_CHOICE=specified
}

select_install_options
if [[ "$FILESYSTEM" == btrfs ]]; then
  command -v mkfs.btrfs >/dev/null 2>&1 || die "Required tool is missing: mkfs.btrfs"
  command -v btrfs >/dev/null 2>&1 || die "Required tool is missing: btrfs"
else
  command -v mkfs.ext4 >/dev/null 2>&1 || die "Required tool is missing: mkfs.ext4"
fi

if [[ "$GAMING" == true && ( "$PROFILE" == minimal || "$PROFILE" == server ) ]]; then
  die "Gaming Mode is available with the host/standard desktop profiles only."
fi
load_profile_packages
select_aur_option
for package in "${DESKTOP_AUR_PACKAGES[@]}"; do
  archiso_add_unique AUR_BUILD_PACKAGES "$package"
done
if [[ "$AUR_INSTALL" == true ]]; then
  for package in "${AUR_PACKAGES[@]}"; do
    archiso_add_unique AUR_BUILD_PACKAGES "$package"
  done
fi
for notice in "${GPU_NOTICES[@]}"; do
  info "WARNING: $notice"
done

if ((${#AUR_BUILD_PACKAGES[@]})); then
  archiso_add_unique BASE_PACKAGES base-devel
  archiso_add_unique FINAL_PACKAGES base-devel
fi

if [[ "$DRY_RUN" == true ]]; then
  printf 'Arch ISO detected; profile=%s filesystem=%s gaming=%s\n' "$PROFILE" "$FILESYSTEM" "$GAMING"
  printf 'Hardware-selected firmware: %s\n' "${FIRMWARE_PACKAGES[*]:-(fallback firmware package)}"
  printf 'Hardware-selected graphics: %s\n' "${GPU_PACKAGES[*]:-(no desktop GPU stack)}"
  printf 'Packages planned (%d):\n' "${#FINAL_PACKAGES[@]}"
  printf '  %s\n' "${FINAL_PACKAGES[@]}"
  printf 'Required desktop theme AUR packages: %s\n' "${DESKTOP_AUR_PACKAGES[*]:-(none)}"
  printf 'Optional AUR applications offered: %s\n' "${AUR_PACKAGES[*]:-(none)}"
  printf 'Optional AUR applications selected: %s\n' "$AUR_INSTALL"
  if [[ -n "$TARGET_DISK" ]]; then
    disk_is_safe "$TARGET_DISK" || die "Target is not a safe, unmounted whole disk or is the Arch ISO device: $TARGET_DISK"
    printf 'Target layout on %s: GPT, 1 GiB EFI, remaining %s root; no encryption.\n' "$TARGET_DISK" "$FILESYSTEM"
  else
    printf 'Candidate target disks (none will be selected automatically):\n'
    list_candidate_disks || info "No safe, unmounted disk candidates were found."
    printf 'Pass --disk /dev/DEVICE to preview the exact target layout.\n'
  fi
  printf 'DRY RUN: no mount, partition, format, package-install or user-account action was performed.\n'
  exit 0
fi

info "Checking required network access before asking to erase a disk."
for endpoint in https://archlinux.org/ https://github.com/; do
  curl -fsSL --connect-timeout 5 --max-time 15 "$endpoint" -o /dev/null ||
    die "Could not reach $endpoint. Connect to the internet before starting; no disk has been changed."
done
if ((${#AUR_BUILD_PACKAGES[@]})); then
  curl -fsSL --connect-timeout 5 --max-time 15 https://aur.archlinux.org/ -o /dev/null ||
    die "Could not reach aur.archlinux.org, which is required for the selected desktop theme packages. Connect before starting; no disk has been changed."
fi

if [[ -z "$TARGET_DISK" ]]; then
  declare -a disk_choices=()
  while IFS= read -r disk; do
    [[ -n "$disk" ]] || continue
    disk_is_safe "$disk" || continue
    details="$(lsblk -dnpo SIZE,MODEL "$disk" 2>/dev/null || true)"
    size="${details%% *}"
    model="${details#* }"
    [[ "$model" == "$details" ]] && model="Model not reported"
    disk_choices+=("$disk  |  $size  |  $model")
  done < <(lsblk -dpn -o NAME 2>/dev/null)
  ((${#disk_choices[@]})) || die "No safe, unmounted whole-disk targets are available."
  selected_disk="$(ui_choose "Select the disk to erase (mounted disks and the ISO are excluded)" \
    "${disk_choices[@]}")"
  TARGET_DISK="${selected_disk%% *}"
fi
disk_is_safe "$TARGET_DISK" || die "Target is not a safe, unmounted whole disk or is the Arch ISO device: $TARGET_DISK"
TARGET_DISK="$(readlink -f "$TARGET_DISK")"
mountpoint -q "$TARGET_ROOT" && die "$TARGET_ROOT is already mounted."
[[ -z "$(find "$TARGET_ROOT" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]] ||
  die "$TARGET_ROOT is not empty; unmount it or choose a clean Arch ISO session."

while true; do
  INSTALL_USER="$(ui_input "New login name: " "lowercase letters, numbers, _ or -")"
  [[ "$INSTALL_USER" =~ ^[a-z_][a-z0-9_-]*$ ]] && break
  gum style --foreground 196 "Invalid login name. Use lowercase letters, numbers, _ or -."
done
while true; do
  HOSTNAME="$(ui_input "New computer name: " "for example arch-desktop")"
  [[ "$HOSTNAME" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ ]] && break
  gum style --foreground 196 "Invalid computer name. Use letters, numbers, dots or hyphens."
done

case "$PROFILE" in
  standard) profile_label="Standard - KDE Plasma desktop" ;;
  minimal) profile_label="Minimal - lean KDE Plasma desktop" ;;
  server) profile_label="Server - headless SSH/Docker system" ;;
esac
if [[ "$FILESYSTEM" == btrfs ]]; then
  filesystem_label="Btrfs with @, @home, @log and @pkg subvolumes"
else
  filesystem_label="ext4 single-root filesystem"
fi
if [[ "$GAMING" == true ]]; then gaming_label="Included"; else gaming_label="Not included"; fi
if [[ "$AUR_INSTALL" == true ]]; then aur_label="Optional apps selected"; else aur_label="Optional apps skipped"; fi
microcode_label="Not selected (VM or CPU not identified)"
for package in "${BASE_PACKAGES[@]}"; do
  case "$package" in
    amd-ucode) microcode_label="AMD" ;;
    intel-ucode) microcode_label="Intel" ;;
  esac
done
firmware_label="${FIRMWARE_PACKAGES[*]:-(generic fallback)}"
graphics_label="${GPU_PACKAGES[*]:-(not selected)}"
review="$(printf '%s\n' \
  'Review your installation' \
  "Profile:       $profile_label" \
  "Filesystem:    $filesystem_label" \
  "Target disk:   $TARGET_DISK" \
  "Computer name: $HOSTNAME" \
  "Login name:    $INSTALL_USER" \
  "Packages:      ${#FINAL_PACKAGES[@]}" \
  "CPU microcode: $microcode_label" \
  "Firmware:      $firmware_label" \
  "Graphics:      $graphics_label" \
  "Gaming Mode:   $gaming_label" \
  "Desktop theme: Darkly + Kora (AUR)" \
  "AUR apps:      $aur_label" \
  "Auto-login:    enabled for the new account" \
  'Boot:          UEFI / systemd-boot' \
  'Encryption:    none')"
gum style --border rounded --padding "1 2" "$review"
selection="$(ui_choose "The selected disk and all its data will be erased" \
  "Cancel installation (recommended)" \
  "Erase $TARGET_DISK and install Arch Linux")"
[[ "$selection" == "Erase $TARGET_DISK and install Arch Linux" ]] ||
  die "Installation cancelled. The target disk was not changed."
while true; do
  confirmation="$(ui_input "Erase all data on $TARGET_DISK? Type yes and press Enter to confirm, or no to cancel: ")"
  confirmation="${confirmation#"${confirmation%%[![:space:]]*}"}"
  confirmation="${confirmation%"${confirmation##*[![:space:]]}"}"
  case "${confirmation,,}" in
    yes)
      break
      ;;
    ""|n|no)
      die "Installation cancelled. The target disk was not changed."
      ;;
    *)
      gum style --foreground 196 "Please type yes exactly to confirm erasing $TARGET_DISK, or no to cancel."
      ;;
  esac
done

if [[ "$(lsblk -dnro ROTA "$TARGET_DISK" 2>/dev/null || true)" == 0 ]]; then
  TARGET_IS_SSD=true
fi
discard_granularity="$(lsblk --bytes -dnro DISC-GRAN "$TARGET_DISK" 2>/dev/null | tr -d '[:space:]')"
if [[ "$discard_granularity" =~ ^[0-9]+$ ]] && (( discard_granularity > 0 )); then
  TARGET_HAS_DISCARD=true
fi

printf '\n'
info "Wiping and partitioning the explicitly confirmed target: $TARGET_DISK"
log_command wipefs --all --force "$TARGET_DISK"
printf 'label: gpt\n,1G,U\n,,L\n' | sfdisk --wipe always --wipe-partitions always "$TARGET_DISK" 2>&1 | tee -a "$LOG_FILE"
partprobe "$TARGET_DISK"
udevadm settle

mapfile -t PARTITIONS < <(lsblk -nrpo NAME,TYPE "$TARGET_DISK" | awk '$2 == "part" {print $1}')
[[ ${#PARTITIONS[@]} -eq 2 ]] || die "Expected exactly two new partitions on $TARGET_DISK; found ${#PARTITIONS[@]}."
EFI_PARTITION="${PARTITIONS[0]}"
ROOT_PARTITION="${PARTITIONS[1]}"

log_command mkfs.fat -F 32 -n ARCHEFI "$EFI_PARTITION"
if [[ "$FILESYSTEM" == btrfs ]]; then
  log_command mkfs.btrfs -f -L ARCHROOT "$ROOT_PARTITION"
  mkdir -p "$TARGET_ROOT"
  mount "$ROOT_PARTITION" "$TARGET_ROOT"
  for subvolume in @ @home @log @pkg; do
    btrfs subvolume create "$TARGET_ROOT/$subvolume"
  done
  umount "$TARGET_ROOT"
  mount -o "$(archiso_btrfs_mount_options @ "$TARGET_IS_SSD" "$TARGET_HAS_DISCARD")" "$ROOT_PARTITION" "$TARGET_ROOT"
  mkdir -p "$TARGET_ROOT/home" "$TARGET_ROOT/var/log" "$TARGET_ROOT/var/cache/pacman/pkg" "$TARGET_ROOT/boot"
  mount -o "$(archiso_btrfs_mount_options @home "$TARGET_IS_SSD" "$TARGET_HAS_DISCARD")" "$ROOT_PARTITION" "$TARGET_ROOT/home"
  mount -o "$(archiso_btrfs_mount_options @log "$TARGET_IS_SSD" "$TARGET_HAS_DISCARD")" "$ROOT_PARTITION" "$TARGET_ROOT/var/log"
  mount -o "$(archiso_btrfs_mount_options @pkg "$TARGET_IS_SSD" "$TARGET_HAS_DISCARD")" "$ROOT_PARTITION" "$TARGET_ROOT/var/cache/pacman/pkg"
else
  log_command mkfs.ext4 -F -L ARCHROOT "$ROOT_PARTITION"
  mkdir -p "$TARGET_ROOT"
  mount -o noatime "$ROOT_PARTITION" "$TARGET_ROOT"
  mkdir -p "$TARGET_ROOT/boot"
fi
mount -o fmask=0077,dmask=0077 "$EFI_PARTITION" "$TARGET_ROOT/boot"

PACMAN_CONFIG="$(mktemp /run/archinstaller-pacman.XXXXXX.conf)"
cp /etc/pacman.conf "$PACMAN_CONFIG"
if [[ "$GAMING" == true ]]; then
  sed -i -E '/^[[:space:]]*#\[multilib\]/,/^[[:space:]]*#Include/s/^[[:space:]]*#//' "$PACMAN_CONFIG"
fi

info "Installing the selected Arch Linux base and package profile."
log_command pacstrap -C "$PACMAN_CONFIG" -K "$TARGET_ROOT" "${FINAL_PACKAGES[@]}"
rm -f -- "$PACMAN_CONFIG"

if [[ "$GAMING" == true ]]; then
  sed -i -E '/^[[:space:]]*#\[multilib\]/,/^[[:space:]]*#Include/s/^[[:space:]]*#//' "$TARGET_ROOT/etc/pacman.conf"
fi

sed -i 's/^#\(en_US.UTF-8 UTF-8\)/\1/; s/^#\(el_GR.UTF-8 UTF-8\)/\1/' "$TARGET_ROOT/etc/locale.gen"
grep -q '^en_US.UTF-8 UTF-8$' "$TARGET_ROOT/etc/locale.gen" || printf 'en_US.UTF-8 UTF-8\n' >>"$TARGET_ROOT/etc/locale.gen"
grep -q '^el_GR.UTF-8 UTF-8$' "$TARGET_ROOT/etc/locale.gen" || printf 'el_GR.UTF-8 UTF-8\n' >>"$TARGET_ROOT/etc/locale.gen"
printf 'LANG=en_US.UTF-8\n' >"$TARGET_ROOT/etc/locale.conf"
printf 'KEYMAP=us\n' >"$TARGET_ROOT/etc/vconsole.conf"
arch-chroot "$TARGET_ROOT" ln -sf /usr/share/zoneinfo/Europe/Athens /etc/localtime
arch-chroot "$TARGET_ROOT" locale-gen

printf '%s\n' "$HOSTNAME" >"$TARGET_ROOT/etc/hostname"
cat >"$TARGET_ROOT/etc/hosts" <<EOF
127.0.0.1 localhost
::1       localhost
127.0.1.1 $HOSTNAME.localdomain $HOSTNAME
EOF

if [[ "$PROFILE" == host || "$PROFILE" == standard ]]; then
  printf '%s\n' '[zram0]' 'compression-algorithm = zstd' >"$TARGET_ROOT/etc/systemd/zram-generator.conf"
fi

sudoers_file="$TARGET_ROOT/etc/sudoers.d/10-archinstaller-wheel"
printf '%s\n' 'Defaults env_reset,pwfeedback' '%wheel ALL=(ALL:ALL) ALL' >"$sudoers_file"
chmod 0440 "$sudoers_file"
arch-chroot "$TARGET_ROOT" visudo -cf /etc/sudoers

mapfile -t groups < <(printf '%s\n' wheel audio video storage optical power | while IFS= read -r group; do
  arch-chroot "$TARGET_ROOT" getent group "$group" >/dev/null 2>&1 && printf '%s\n' "$group"
done)
groups_csv="$(IFS=,; printf '%s' "${groups[*]}")"
arch-chroot "$TARGET_ROOT" useradd --create-home --groups "$groups_csv" --shell /usr/bin/zsh "$INSTALL_USER"
arch-chroot "$TARGET_ROOT" passwd "$INSTALL_USER"
arch-chroot "$TARGET_ROOT" passwd --lock root

mkdir -p "$TARGET_ROOT/home/$INSTALL_USER/.config/fastfetch"
cp "$PROJECT_DIR/configs/.zshrc" "$TARGET_ROOT/home/$INSTALL_USER/.zshrc"
cp "$PROJECT_DIR/configs/starship.toml" "$TARGET_ROOT/home/$INSTALL_USER/.config/starship.toml"
cp "$PROJECT_DIR/configs/config.jsonc" "$TARGET_ROOT/home/$INSTALL_USER/.config/fastfetch/config.jsonc"
if [[ "$PROFILE" == host || "$PROFILE" == standard || "$PROFILE" == minimal ]]; then
  cp "$PROJECT_DIR/configs/plasma/kdeglobals" "$TARGET_ROOT/home/$INSTALL_USER/.config/kdeglobals"
  cp "$PROJECT_DIR/configs/plasma/plasmarc" "$TARGET_ROOT/home/$INSTALL_USER/.config/plasmarc"
  cp "$PROJECT_DIR/configs/plasma/kwinrc" "$TARGET_ROOT/home/$INSTALL_USER/.config/kwinrc"
  cp "$PROJECT_DIR/configs/plasma/kglobalshortcutsrc" \
    "$TARGET_ROOT/home/$INSTALL_USER/.config/kglobalshortcutsrc"
  cp "$PROJECT_DIR/configs/plasma/plasma-org.kde.plasma.desktop-appletsrc" \
    "$TARGET_ROOT/home/$INSTALL_USER/.config/plasma-org.kde.plasma.desktop-appletsrc"
  panel_launchers="$(archiso_panel_launchers "$PROFILE" "$GAMING")" ||
    die "Could not select panel launchers for profile '$PROFILE'."
  sed -i "s|^launchers=.*$|launchers=$panel_launchers|" \
    "$TARGET_ROOT/home/$INSTALL_USER/.config/plasma-org.kde.plasma.desktop-appletsrc"
  mkdir -p "$TARGET_ROOT/home/$INSTALL_USER/.local/share/plasma/plasmoids"
  cp -a "$PROJECT_DIR/configs/plasma/org.kde.olib.thermalmonitor" \
    "$TARGET_ROOT/home/$INSTALL_USER/.local/share/plasma/plasmoids/"
  archiso_configure_plasmalogin_autologin \
    "$TARGET_ROOT/etc/plasmalogin.conf" "$INSTALL_USER" ||
    die "Could not configure Plasma Login Manager auto-login for the new account."
fi
if [[ "$GAMING" == true ]]; then
  mkdir -p "$TARGET_ROOT/home/$INSTALL_USER/.config/MangoHud"
  cp "$PROJECT_DIR/configs/MangoHud.conf" "$TARGET_ROOT/home/$INSTALL_USER/.config/MangoHud/MangoHud.conf"
fi
arch-chroot "$TARGET_ROOT" chown -R "$INSTALL_USER:$INSTALL_USER" "/home/$INSTALL_USER"
arch-chroot "$TARGET_ROOT" git clone --depth 1 https://github.com/ohmyzsh/ohmyzsh.git "/home/$INSTALL_USER/.oh-my-zsh"
arch-chroot "$TARGET_ROOT" chown -R "$INSTALL_USER:$INSTALL_USER" "/home/$INSTALL_USER/.oh-my-zsh"
install_selected_aur

if [[ "$FILESYSTEM" == btrfs ]]; then
  arch-chroot "$TARGET_ROOT" snapper --no-dbus -c root create-config /
  systemctl --root="$TARGET_ROOT" enable snapper-timeline.timer snapper-cleanup.timer
fi
systemctl --root="$TARGET_ROOT" enable NetworkManager.service
if [[ "$PROFILE" == host || "$PROFILE" == standard || "$PROFILE" == minimal ]]; then
  systemctl --root="$TARGET_ROOT" enable bluetooth.service
  systemctl --root="$TARGET_ROOT" enable power-profiles-daemon.service
  systemctl --root="$TARGET_ROOT" enable cups.socket
fi
if [[ "$PROFILE" == host || "$PROFILE" == standard ]]; then
  systemctl --root="$TARGET_ROOT" enable paccache.timer
fi
if [[ "$TARGET_IS_SSD" == true &&
  ( "$FILESYSTEM" == ext4 || "$TARGET_HAS_DISCARD" != true ) ]]; then
  systemctl --root="$TARGET_ROOT" enable fstrim.timer
fi
if [[ "$PROFILE" == host || "$PROFILE" == standard || "$PROFILE" == minimal ]]; then
  systemctl --root="$TARGET_ROOT" enable plasmalogin.service
fi
if [[ "$PROFILE" == server ]]; then
  systemctl --root="$TARGET_ROOT" enable sshd.service docker.service
elif [[ "$PROFILE" == host || "$PROFILE" == standard ]]; then
  systemctl --root="$TARGET_ROOT" enable sshd.service
fi
if [[ "$GAMING" == true ]]; then
  systemctl --root="$TARGET_ROOT" enable ananicy-cpp.service
fi

root_uuid="$(blkid -s UUID -o value "$ROOT_PARTITION")"
kernel_options="root=UUID=$root_uuid rw quiet loglevel=3 nowatchdog vt.global_cursor_default=0"
if [[ "$FILESYSTEM" == btrfs ]]; then
  kernel_options+=" rootflags=subvol=@"
fi
if grep -q "AuthenticAMD" /proc/cpuinfo && [[ -d /sys/devices/system/cpu/amd_pstate ]]; then
  kernel_options+=" amd_pstate=active"
fi
if [[ "$PROFILE" == host || "$PROFILE" == standard ]]; then
  kernel_options+=" splash"
  if ! grep -Eq '^[[:space:]]*HOOKS=.*(^|[[:space:]])plymouth([[:space:]]|\))' \
    "$TARGET_ROOT/etc/mkinitcpio.conf"; then
    grep -Eq '^[[:space:]]*HOOKS=.*[[:space:]](udev|systemd)([[:space:]]|\))' \
      "$TARGET_ROOT/etc/mkinitcpio.conf" ||
      die "Could not find the udev/systemd hook to configure Plymouth in mkinitcpio."
    sed -i -E '/^[[:space:]]*HOOKS=/s/(HOOKS=\([^)]*[[:space:]](udev|systemd))([^)]*\))/\1 plymouth\3/' \
      "$TARGET_ROOT/etc/mkinitcpio.conf"
  fi
fi
mkdir -p "$TARGET_ROOT/boot/loader/entries"
cat >"$TARGET_ROOT/boot/loader/loader.conf" <<'EOF'
default arch.conf
timeout 3
console-mode max
editor no
EOF
{
  package_selected() {
    local selected package
    selected="$1"
    for package in "${FINAL_PACKAGES[@]}"; do
      [[ "$package" == "$selected" ]] && return 0
    done
    return 1
  }
  printf 'title   Arch Linux\n'
  printf 'linux   /vmlinuz-linux\n'
  if package_selected amd-ucode; then
    printf 'initrd  /amd-ucode.img\n'
  elif package_selected intel-ucode; then
    printf 'initrd  /intel-ucode.img\n'
  fi
  printf 'initrd  /initramfs-linux.img\n'
  printf 'options %s\n' "$kernel_options"
} >"$TARGET_ROOT/boot/loader/entries/arch.conf"
arch-chroot "$TARGET_ROOT" mkinitcpio -P
arch-chroot "$TARGET_ROOT" bootctl install

if [[ "$PROFILE" == host || "$PROFILE" == standard || "$PROFILE" == server ]]; then
  mkdir -p "$TARGET_ROOT/etc/fail2ban"
  cat >"$TARGET_ROOT/etc/fail2ban/jail.local" <<'EOF'
[DEFAULT]
backend = systemd
bantime = 1h
findtime = 10m
maxretry = 3

[sshd]
enabled = true
port = ssh
filter = sshd
action = ufw

[recidive]
enabled = true
bantime = 1w
findtime = 1d
maxretry = 5
action = ufw
EOF
fi
mkdir -p "$TARGET_ROOT/usr/local/sbin"
FIRSTBOOT="$TARGET_ROOT/usr/local/sbin/archinstaller-firstboot"
archiso_firstboot_script "$PROFILE" "${FLATPAK_PACKAGES[@]}" >"$FIRSTBOOT"
chmod 0755 "$FIRSTBOOT"
cat >"$TARGET_ROOT/etc/systemd/system/archinstaller-firstboot.service" <<'EOF'
[Unit]
Description=Finish ArchInstaller network-dependent setup
Wants=network-online.target
After=network-online.target
StartLimitIntervalSec=0

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/archinstaller-firstboot
Restart=on-failure
RestartSec=5min

[Install]
WantedBy=multi-user.target
EOF
systemctl --root="$TARGET_ROOT" enable NetworkManager-wait-online.service
systemctl --root="$TARGET_ROOT" enable archinstaller-firstboot.service

mkdir -p "$TARGET_ROOT/opt/archinstaller"
cp -a "$PROJECT_DIR/." "$TARGET_ROOT/opt/archinstaller/"
cat >"$TARGET_ROOT/etc/archinstaller-install-summary.txt" <<EOF
Profile: $PROFILE
Filesystem: $FILESYSTEM
Boot: UEFI systemd-boot
Timezone: Europe/Athens
Locale: en_US.UTF-8 (el_GR.UTF-8 generated)
Network: NetworkManager
Root encryption: none
EOF

genfstab -U "$TARGET_ROOT" >>"$TARGET_ROOT/etc/fstab"
sync
info "Installation completed. Boot entries, filesystems, user account and selected profile are configured."
info "Network-dependent Flatpak/firewall setup is queued for the first boot and retries if the network is unavailable."
if [[ "$AUR_INSTALL_FAILED" == true ]]; then
  info "WARNING: AUR setup was incomplete (${AUR_BUILD_PACKAGES[*]}). Review the earlier warning and install missing packages after boot."
fi
if [[ "$THEME_INSTALL_FAILED" == true ]]; then
  info "WARNING: Darkly/Kora were not installed; Plasma will use available fallback appearance settings until they are installed."
fi
info "Installer sources are preserved at /opt/archinstaller on the new system."
printf '\nReview %s/etc/fstab and the installer log before rebooting.\n' "$TARGET_ROOT"
printf 'Unmount the installed system now? [Y/n] ' >/dev/tty
IFS= read -r unmount_answer </dev/tty || unmount_answer=""
case "${unmount_answer,,}" in
  n|no) info "Leaving target mounted at $TARGET_ROOT for inspection." ;;
  *)
    umount -R "$TARGET_ROOT"
    sync
    printf '\nInstallation is ready. Remove the Arch ISO/USB, or choose the installed disk in your firmware boot menu (in a VM, detach the ISO or boot from the installed disk). Otherwise the live installer will start again.\n' >/dev/tty
    while true; do
      printf 'Reboot into the installed system now? [Y/n] ' >/dev/tty
      if ! IFS= read -r reboot_answer </dev/tty; then
        info "No reboot confirmation received; staying in the live environment."
        break
      fi
      case "${reboot_answer,,}" in
        ""|y|yes)
          info "Rebooting into the installed system."
          if ! systemctl reboot; then
            printf 'Automatic reboot failed. Run "reboot" after removing the Arch boot media.\n' >&2
          fi
          break
          ;;
        n|no)
          info "Not rebooting. Run 'reboot' after removing the Arch boot media when ready."
          break
          ;;
        *)
          printf 'Please answer Y or n.\n' >/dev/tty
          ;;
      esac
    done
    ;;
esac
