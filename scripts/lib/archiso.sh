#!/usr/bin/env bash

archiso_cpu_microcode_package() {
  case "${1,,}" in
    amd|authenticamd) printf '%s\n' amd-ucode ;;
    intel|genuineintel) printf '%s\n' intel-ucode ;;
    *) return 1 ;;
  esac
}

archiso_iso_package_for_tool() {
  case "$1" in
    curl) printf '%s\n' curl ;;
    git) printf '%s\n' git ;;
    gum) printf '%s\n' gum ;;
    lspci) printf '%s\n' pciutils ;;
    *) return 1 ;;
  esac
}

archiso_profile_from_menu_choice() {
  case "$1" in
    "Standard - KDE Plasma desktop (recommended)") printf '%s\n' standard ;;
    "Minimal - lean KDE Plasma desktop with essential apps") printf '%s\n' minimal ;;
    "Server - headless system with SSH and Docker") printf '%s\n' server ;;
    *) return 1 ;;
  esac
}

archiso_filesystem_from_menu_choice() {
  case "$1" in
    "Btrfs - snapshots and separate subvolumes (recommended)") printf '%s\n' btrfs ;;
    "ext4 - simple single-root filesystem") printf '%s\n' ext4 ;;
    *) return 1 ;;
  esac
}

archiso_configure_plasmalogin_autologin() {
  local config_file="${1:-}" username="${2:-}" temp_file
  [[ -n "$config_file" && "$username" =~ ^[a-z_][a-z0-9_-]*$ ]] || return 1
  mkdir -p -- "$(dirname -- "$config_file")" || return 1
  temp_file="$(mktemp "${config_file}.XXXXXX")" || return 1

  if [[ -f "$config_file" ]]; then
    awk -v user="$username" '
      /^\[[^]]+\][[:space:]]*$/ {
        in_autologin = ($0 == "[Autologin]")
        if (in_autologin && !found) {
          print
          print "User=" user
          print "Session=plasma.desktop"
          found = 1
          next
        }
        print
        next
      }
      in_autologin && /^[[:space:]]*(User|Session)[[:space:]]*=/ { next }
      { print }
      END {
        if (!found) {
          printf "\n[Autologin]\nUser=%s\nSession=plasma.desktop\n", user
        }
      }
    ' "$config_file" >"$temp_file" || {
      rm -f -- "$temp_file"
      return 1
    }
  else
    printf '[Autologin]\nUser=%s\nSession=plasma.desktop\n' "$username" >"$temp_file" ||
      { rm -f -- "$temp_file"; return 1; }
  fi

  if ! chmod 0644 "$temp_file" || ! mv -f -- "$temp_file" "$config_file"; then
    rm -f -- "$temp_file"
    return 1
  fi
}

archiso_panel_launchers() {
  local profile="${1:-}" gaming="${2:-false}" launchers
  case "$profile" in
    minimal)
      launchers="preferred://filemanager,applications:org.kde.konsole.desktop"
      ;;
    host|standard)
      launchers="preferred://filemanager,applications:org.kde.konsole.desktop"
      ;;
    *)
      return 1
      ;;
  esac
  launchers+=",applications:firefox.desktop"
  if [[ "$profile" == host || "$profile" == standard ]]; then
    launchers+=",applications:org.qbittorrent.qBittorrent.desktop"
  fi
  if [[ "$gaming" == true ]]; then
    launchers+=",applications:steam.desktop,applications:discord.desktop"
    launchers+=",file:///var/lib/flatpak/exports/share/applications/io.github.Faugus.faugus-launcher.desktop"
    launchers+=",file:///var/lib/flatpak/exports/share/applications/com.heroicgameslauncher.hgl.desktop"
  fi
  printf '%s\n' "$launchers"
}

# Render the target system's first-boot script. Usage:
#   archiso_firstboot_script <profile> [flatpak-app-id ...]
archiso_firstboot_script() {
  local profile="${1:-}"
  shift || true
  case "$profile" in
    standard|minimal|server|host) ;;
    *) return 1 ;;
  esac

  cat <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
failures=()
if command -v ufw >/dev/null 2>&1; then
  ufw default deny incoming
  ufw default allow outgoing
EOF
  if [[ "$profile" == host || "$profile" == standard || "$profile" == server ]]; then
    printf '  ufw allow 22/tcp\n'
  fi
  cat <<'EOF'
  ufw --force enable
  systemctl enable --now ufw.service
fi
if command -v fail2ban-client >/dev/null 2>&1; then
  systemctl enable --now fail2ban.service
fi
flatpak_apps=(
EOF
  local app
  for app in "$@"; do
    [[ -n "$app" ]] && printf '  %q\n' "$app"
  done
  cat <<'EOF'
)
if ((${#flatpak_apps[@]})); then
  flatpak remote-add --system --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
  for app in "${flatpak_apps[@]}"; do
    flatpak install --system --assumeyes flathub "$app" || failures+=("$app")
  done
fi
if ((${#failures[@]})); then
  printf 'ArchInstaller first-boot task failed for: %s\n' "${failures[*]}" >&2
  exit 1
fi
systemctl disable archinstaller-firstboot.service
EOF
}

archiso_gpu_vendor_from_line() {
  local line="${1,,}"
  case "$line" in
    *"nvidia"*) printf '%s\n' nvidia ;;
    *"amd/ati"*|*"advanced micro devices"*) printf '%s\n' amd ;;
    *"intel"*) printf '%s\n' intel ;;
    *"virtio"*|*"virtualbox"*|*"vmware"*|*"qxl"*|*"bochs"*|*"cirrus"*)
      printf '%s\n' virtual ;;
    *) printf '%s\n' unknown ;;
  esac
}

archiso_nvidia_open_supported() {
  local line="${1,,}"
  [[ "$line" =~ (tu[0-9]|ga[0-9]|ad[0-9]|gb[0-9]|geforce.gtx.16|geforce.rtx|quadro.rtx|tesla.t4|rtx.a[0-9]|[[:space:]][ahl][0-9]{2,}) ]]
}

archiso_gpu_packages() {
  local vendor="${1,,}" multilib="${2:-false}" hardware_line="${3:-}"
  case "$vendor" in
    amd)
      printf '%s\n' mesa vulkan-radeon
      [[ "$multilib" == true ]] && printf '%s\n' lib32-mesa lib32-vulkan-radeon
      ;;
    intel)
      printf '%s\n' mesa vulkan-intel
      [[ "$multilib" == true ]] && printf '%s\n' lib32-mesa lib32-vulkan-intel
      ;;
    nvidia)
      if ! archiso_nvidia_open_supported "$hardware_line"; then
        printf '%s\n' mesa
        return 0
      fi
      printf '%s\n' nvidia-open nvidia-utils
      [[ "$multilib" == true ]] && printf '%s\n' lib32-nvidia-utils
      ;;
    virtual)
      printf '%s\n' mesa
      ;;
    unknown)
      printf '%s\n' mesa
      ;;
    *)
      return 1
      ;;
  esac
}

archiso_firmware_packages_for_line() {
  local line="${1,,}"
  case "$line" in
    *"amd/ati"*)
      printf '%s\n' linux-firmware-amdgpu
      ;;
    *"nvidia"*)
      printf '%s\n' linux-firmware-nvidia
      ;;
    *"realtek"*)
      printf '%s\n' linux-firmware-realtek
      ;;
    *"broadcom"*)
      printf '%s\n' linux-firmware-broadcom
      ;;
    *"atheros"*|*"qualcomm"*)
      printf '%s\n' linux-firmware-atheros
      ;;
    *"mediatek"*)
      printf '%s\n' linux-firmware-mediatek
      ;;
    *"intel"*)
      printf '%s\n' linux-firmware-intel
      ;;
    *"amd"*)
      printf '%s\n' linux-firmware-amd
      ;;
    *"cirrus"*)
      printf '%s\n' linux-firmware-cirrus
      ;;
    *"texas instruments"*)
      printf '%s\n' linux-firmware-ti
      ;;
    *"network controller"*|*"wireless"*|*"ethernet controller"*)
      printf '%s\n' linux-firmware-other
      ;;
  esac
}

archiso_disk_candidate_from_fields() {
  local device_type="${1:-}" mounted="${2:-false}" iso_source="${3:-false}"
  local is_readonly="${4:-false}" size_bytes="${5:-1}" has_active_swap="${6:-false}"
  [[ "$device_type" == disk && "$mounted" != true && "$iso_source" != true &&
    "$is_readonly" != true && "$has_active_swap" != true &&
    "$size_bytes" =~ ^[0-9]+$ ]] &&
    (( size_bytes > 0 ))
}

archiso_btrfs_mount_options() {
  local subvolume="${1:-@}" is_ssd="${2:-true}" supports_discard="${3:-true}"
  local options="relatime,compress=zstd:3"
  [[ "$is_ssd" == true ]] && options+=",ssd"
  [[ "$supports_discard" == true ]] && options+=",discard=async"
  printf '%s,space_cache=v2,subvol=%s\n' "$options" "$subvolume"
}

archiso_add_unique() {
  local array_name="$1" item="$2" existing
  local -n target_array="$array_name"
  for existing in "${target_array[@]}"; do
    [[ "$existing" == "$item" ]] && return 0
  done
  target_array+=("$item")
}
