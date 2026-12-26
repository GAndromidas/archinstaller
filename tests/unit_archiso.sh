#!/usr/bin/env bash
set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/scripts/lib/archiso.sh"
source "$ROOT_DIR/scripts/lib/config.sh"

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf 'PASS: %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1"; }
assert_eq() {
  local name="$1" actual="$2" expected="$3"
  if [[ "$actual" == "$expected" ]]; then pass "$name"; else fail "$name: got '$actual', expected '$expected'"; fi
}
assert_true() {
  local name="$1"
  shift
  if "$@"; then pass "$name"; else fail "$name"; fi
}
assert_false() {
  local name="$1"
  shift
  if "$@"; then fail "$name"; else pass "$name"; fi
}
assert_contains() {
  local name="$1" item="$2"
  shift 2
  local value
  for value in "$@"; do
    if [[ "$value" == "$item" ]]; then pass "$name"; return; fi
  done
  fail "$name: '$item' was not present"
}
contains_package() {
  local target="$1" item
  shift
  for item in "$@"; do
    [[ "$item" == "$target" ]] && return 0
  done
  return 1
}

assert_eq "AMD microcode only" "$(archiso_cpu_microcode_package AMD)" "amd-ucode"
assert_eq "Intel microcode only" "$(archiso_cpu_microcode_package GenuineIntel)" "intel-ucode"
assert_eq "unknown CPU gets no guessed microcode" "$(archiso_cpu_microcode_package unknown 2>/dev/null || true)" ""
assert_eq "curl ISO bootstrap package" "$(archiso_iso_package_for_tool curl)" "curl"
assert_eq "git ISO bootstrap package" "$(archiso_iso_package_for_tool git)" "git"
assert_eq "gum ISO bootstrap package" "$(archiso_iso_package_for_tool gum)" "gum"
assert_eq "lspci ISO bootstrap package" "$(archiso_iso_package_for_tool lspci)" "pciutils"
assert_false "unknown ISO tool has no guessed package" archiso_iso_package_for_tool unknown
assert_eq "Standard menu selects KDE desktop profile" \
  "$(archiso_profile_from_menu_choice 'Standard - KDE Plasma desktop (recommended)')" "standard"
assert_eq "Minimal menu selects lean KDE profile" \
  "$(archiso_profile_from_menu_choice 'Minimal - lean KDE Plasma desktop with essential apps')" "minimal"
assert_eq "Server menu selects headless profile" \
  "$(archiso_profile_from_menu_choice 'Server - headless system with SSH and Docker')" "server"
assert_eq "Btrfs menu selects Btrfs" \
  "$(archiso_filesystem_from_menu_choice 'Btrfs - snapshots and separate subvolumes (recommended)')" "btrfs"
assert_eq "ext4 menu selects ext4" \
  "$(archiso_filesystem_from_menu_choice 'ext4 - simple single-root filesystem')" "ext4"
helper_source_line="$(grep -nF 'source "$PROJECT_DIR/scripts/lib/archiso.sh"' \
  "$ROOT_DIR/archiso-install.sh" | head -n 1 | cut -d: -f1)"
bootstrap_use_line="$(grep -nF 'archiso_iso_package_for_tool "$tool"' \
  "$ROOT_DIR/archiso-install.sh" | head -n 1 | cut -d: -f1)"
assert_true "ISO helpers load before bootstrap uses them" \
  test "$helper_source_line" -lt "$bootstrap_use_line"

assert_eq "Radeon GPU detected" "$(archiso_gpu_vendor_from_line 'Advanced Micro Devices, Inc. [AMD/ATI] Navi 22')" "amd"
assert_eq "NVIDIA GPU detected" "$(archiso_gpu_vendor_from_line 'NVIDIA Corporation GA104')" "nvidia"
assert_eq "Intel GPU detected" "$(archiso_gpu_vendor_from_line 'Intel Corporation Arc A770')" "intel"
assert_eq "virtual GPU detected" "$(archiso_gpu_vendor_from_line 'Red Hat, Inc. Virtio GPU')" "virtual"
assert_eq "unknown GPU not guessed" "$(archiso_gpu_vendor_from_line 'Unknown Display Adapter')" "unknown"

assert_eq "AMD driver stack excludes other vendors" "$(archiso_gpu_packages amd false | paste -sd ' ')" "mesa vulkan-radeon"
assert_eq "AMD multilib stack is conditional" "$(archiso_gpu_packages amd true | paste -sd ' ')" "mesa vulkan-radeon lib32-mesa lib32-vulkan-radeon"
assert_eq "Intel stack excludes AMD packages" "$(archiso_gpu_packages intel false | paste -sd ' ')" "mesa vulkan-intel"
assert_eq "NVIDIA Turing-and-newer stack is selected" "$(archiso_gpu_packages nvidia false 'NVIDIA Corporation GA104 [GeForce RTX 3070]' | paste -sd ' ')" "nvidia-open nvidia-utils"
assert_eq "legacy NVIDIA gets a safe fallback" "$(archiso_gpu_packages nvidia false 'NVIDIA Corporation GP104 [GeForce GTX 1070]' | paste -sd ' ')" "mesa"
assert_eq "unknown GPU uses generic Mesa only" "$(archiso_gpu_packages unknown false | paste -sd ' ')" "mesa"

assert_eq "AMD GPU firmware is selected" "$(archiso_firmware_packages_for_line 'VGA compatible controller: Advanced Micro Devices, Inc. [AMD/ATI]')" "linux-firmware-amdgpu"
assert_eq "Realtek firmware is selected" "$(archiso_firmware_packages_for_line 'Network controller: Realtek Semiconductor Co., Ltd.')" "linux-firmware-realtek"
assert_eq "unknown network firmware has safe fallback" "$(archiso_firmware_packages_for_line 'Network controller: Unlisted Vendor')" "linux-firmware-other"

assert_true "whole unmounted disk is eligible" archiso_disk_candidate_from_fields disk false false
assert_false "partition is never a whole-disk target" archiso_disk_candidate_from_fields part false false
assert_false "mounted disk is rejected" archiso_disk_candidate_from_fields disk true false
assert_false "Arch ISO boot disk is rejected" archiso_disk_candidate_from_fields disk false true
assert_false "read-only disk is rejected" archiso_disk_candidate_from_fields disk false false true 1024
assert_false "zero-size disk is rejected" archiso_disk_candidate_from_fields disk false false false 0
assert_false "active-swap disk is rejected" archiso_disk_candidate_from_fields disk false false false 1024 true
assert_eq "Btrfs mount options match host profile" "$(archiso_btrfs_mount_options @home)" "relatime,compress=zstd:3,ssd,discard=async,space_cache=v2,subvol=@home"
assert_eq "Btrfs HDD options avoid SSD-only flags" "$(archiso_btrfs_mount_options @ false false)" "relatime,compress=zstd:3,space_cache=v2,subvol=@"

packages=(base linux)
archiso_add_unique packages linux
archiso_add_unique packages amd-ucode
assert_eq "package array deduplicates" "$(printf '%s\n' "${packages[@]}" | paste -sd ' ')" "base linux amd-ucode"

program_packages=()
program_descriptions=()
read_yaml_packages_with_desc "$ROOT_DIR/configs/programs.yaml" \
  ".pacman.packages" program_packages program_descriptions
assert_contains "object-based app catalog extracts package names" android-tools "${program_packages[@]}"

kde_packages=()
read_yaml_packages "$ROOT_DIR/configs/programs.yaml" \
  ".desktop_environments.kde.install" kde_packages
assert_contains "KDE desktop has a terminal" konsole "${kde_packages[@]}"
if (
  set -e
  strict_kde_packages=()
  read_yaml_packages "$ROOT_DIR/configs/programs.yaml" \
    ".desktop_environments.kde.install" strict_kde_packages
  ((${#strict_kde_packages[@]} > 0))
); then
  pass "YAML fallback succeeds with errexit enabled"
else
  fail "YAML fallback succeeds with errexit enabled"
fi
if (
  set -e
  yq() { return 1; }
  failed_yq_packages=()
  failed_yq_descriptions=()
  read_yaml_packages_with_desc "$ROOT_DIR/configs/programs.yaml" \
    ".essential.minimal" failed_yq_packages failed_yq_descriptions
  ((${#failed_yq_packages[@]} > 0)) &&
    ((${#failed_yq_packages[@]} == ${#failed_yq_descriptions[@]}))
); then
  pass "YAML parsing falls back and succeeds when yq errors under errexit"
else
  fail "YAML parsing falls back and succeeds when yq errors under errexit"
fi
assert_true "YAML existence checks use strict yq exit semantics" \
  grep -Fq 'yq eval -e "$yaml_path" "$yaml_file"' "$ROOT_DIR/scripts/lib/config.sh"
assert_contains "KDE desktop has PipeWire audio" pipewire-audio "${kde_packages[@]}"
assert_contains "KDE desktop has ALSA compatibility" pipewire-alsa "${kde_packages[@]}"
assert_contains "KDE desktop has PulseAudio compatibility" pipewire-pulse "${kde_packages[@]}"
assert_contains "KDE desktop has PipeWire session manager" wireplumber "${kde_packages[@]}"

desktop_aur_packages=()
read_yaml_packages_with_desc "$ROOT_DIR/configs/programs.yaml" \
  ".aur.desktop" desktop_aur_packages program_descriptions
assert_contains "Darkly is installed for desktop profiles" darkly-bin "${desktop_aur_packages[@]}"
assert_contains "Kora icons are installed for desktop profiles" kora-icon-theme "${desktop_aur_packages[@]}"

minimal_packages=()
read_yaml_packages_with_desc "$ROOT_DIR/configs/programs.yaml" \
  ".essential.minimal" minimal_packages program_descriptions
assert_contains "Minimal includes a desktop browser" firefox "${minimal_packages[@]}"

gaming_packages=()
read_yaml_packages_with_desc "$ROOT_DIR/configs/gaming_mode.yaml" \
  ".pacman.packages" gaming_packages program_descriptions
assert_contains "Steam remains in Gaming Mode" steam "${gaming_packages[@]}"
assert_false "Steam is not in the default application set" \
  contains_package steam "${program_packages[@]}"
assert_contains "Wine remains in Gaming Mode" wine "${gaming_packages[@]}"
assert_false "Wine is not in the default application set" \
  contains_package wine "${program_packages[@]}"
assert_eq "Minimal panel launchers match installed apps" \
  "$(archiso_panel_launchers minimal false)" \
  "preferred://filemanager,applications:org.kde.konsole.desktop,applications:firefox.desktop"
assert_eq "Standard panel launchers match installed apps" \
  "$(archiso_panel_launchers standard false)" \
  "preferred://filemanager,applications:org.kde.konsole.desktop,applications:firefox.desktop,applications:org.qbittorrent.qBittorrent.desktop"
assert_eq "Game launchers are limited to Gaming Mode" \
  "$(archiso_panel_launchers standard true)" \
  "preferred://filemanager,applications:org.kde.konsole.desktop,applications:firefox.desktop,applications:org.qbittorrent.qBittorrent.desktop,applications:steam.desktop,applications:discord.desktop,file:///var/lib/flatpak/exports/share/applications/io.github.Faugus.faugus-launcher.desktop,file:///var/lib/flatpak/exports/share/applications/com.heroicgameslauncher.hgl.desktop"
assert_false "headless Server gets no Plasma launcher layout" \
  archiso_panel_launchers server false
assert_false "base Plasma panel has no gaming launchers" \
  grep -Eiq 'steam\.desktop|discord\.desktop|heroicgameslauncher|Faugus' \
    "$ROOT_DIR/configs/plasma/plasma-org.kde.plasma.desktop-appletsrc"
assert_eq "both desktop profiles load required theme AUR packages" \
  "$(grep -Fc 'read_yaml_packages_with_desc "$programs" ".aur.desktop" DESKTOP_AUR_PACKAGES descriptions' \
    "$ROOT_DIR/archiso-install.sh")" "2"
assert_true "full desktop selects Plasma" \
  grep -Fq 'APP_PACKAGES+=(plasma-meta' "$ROOT_DIR/archiso-install.sh"
assert_true "minimal profile still installs the Plasma desktop" \
  grep -Fq 'BASE_PACKAGES+=(plasma-desktop plasma-login-manager' "$ROOT_DIR/archiso-install.sh"
assert_true "installer defaults to the Standard KDE profile" \
  grep -Fq 'PROFILE="standard"' "$ROOT_DIR/archiso-install.sh"
assert_true "interactive installer renders arrow-key choices with Gum" \
  grep -Fq 'gum choose --header' "$ROOT_DIR/archiso-install.sh"
assert_true "disk selection is presented in the Gum menu" \
  grep -Fq 'Select the disk to erase (mounted disks and the ISO are excluded)' \
    "$ROOT_DIR/archiso-install.sh"
assert_true "disk confirmation shows the exact required path in the prompt" \
  grep -Fq 'Type $TARGET_DISK exactly to confirm erasing it: ' \
    "$ROOT_DIR/archiso-install.sh"
assert_false "disk confirmation does not show the target path as a prefilled placeholder" \
  grep -Fq 'For safety, type the selected disk path: " "$TARGET_DISK"' \
    "$ROOT_DIR/archiso-install.sh"
assert_true "disk confirmation re-prompts until the exact path matches" \
  grep -Fq 'Disk confirmation did not match. Type $TARGET_DISK exactly, or press Esc/Ctrl+C to cancel.' \
    "$ROOT_DIR/archiso-install.sh"
assert_true "installer offers a final reboot prompt after unmounting" \
  grep -Fq 'Reboot into the installed system now? [Y/n] ' "$ROOT_DIR/archiso-install.sh"
assert_true "reboot prompt runs systemctl reboot only after confirmation" \
  grep -Fq 'if ! systemctl reboot; then' "$ROOT_DIR/archiso-install.sh"
assert_true "reboot guidance explains removing or detaching the live boot media" \
  grep -Fq 'Remove the Arch ISO/USB, or choose the installed disk in your firmware boot menu' \
    "$ROOT_DIR/archiso-install.sh"
assert_true "full desktop enables Plasma Login Manager" \
  grep -Fq 'enable plasmalogin.service' "$ROOT_DIR/archiso-install.sh"
assert_true "desktop profiles enable Plasma Login Manager auto-login" \
  grep -Fq 'archiso_configure_plasmalogin_autologin' "$ROOT_DIR/archiso-install.sh"
assert_true "AUR helper checkout uses persistent user cache storage" \
  grep -Fq 'local package aur_build_dir="/home/$INSTALL_USER/.cache/archinstaller-yay"' \
    "$ROOT_DIR/archiso-install.sh"
assert_false "AUR helper checkout avoids chroot-private temporary storage" \
  grep -Fq '/tmp/archinstaller-yay' "$ROOT_DIR/archiso-install.sh"
assert_true "Minimal includes the configured shell tools and panel applets" \
  grep -Fq 'bat btop eza fzf zoxide ttf-hack-nerd kdeplasma-addons' \
    "$ROOT_DIR/archiso-install.sh"
assert_true "Minimal loads its Flatpak application list" \
  grep -Fq 'read_yaml_packages_with_desc "$programs" ".flatpak.kde.minimal" FLATPAK_PACKAGES descriptions' \
    "$ROOT_DIR/archiso-install.sh"
assert_true "Minimal installs Flatpak for first-boot app setup" \
  grep -Fq 'powerdevil print-manager flatpak)' "$ROOT_DIR/archiso-install.sh"
assert_true "first-boot script is rendered for every profile" \
  grep -Fq 'archiso_firstboot_script "$PROFILE" "${FLATPAK_PACKAGES[@]}" >"$FIRSTBOOT"' \
    "$ROOT_DIR/archiso-install.sh"
assert_true "Darkly Plasma defaults are deployed" \
  grep -Fq 'widgetStyle=Darkly' "$ROOT_DIR/configs/plasma/kdeglobals"
assert_true "Kora is the default icon theme" \
  grep -Fq 'Theme=kora' "$ROOT_DIR/configs/plasma/kdeglobals"
assert_true "thermal monitor applet is part of the default panels" \
  grep -Fq 'plugin=org.kde.olib.thermalmonitor' \
    "$ROOT_DIR/configs/plasma/plasma-org.kde.plasma.desktop-appletsrc"
assert_false "personal wallpaper, weather, and sensor values are not bundled" \
  grep -Eq '/home/|Image=|placeDisplayName=|placeInfo=|sensors=' \
    "$ROOT_DIR/configs/plasma/plasma-org.kde.plasma.desktop-appletsrc"
assert_true "thermal monitor MIT license is bundled" \
  test -f "$ROOT_DIR/configs/plasma/org.kde.olib.thermalmonitor/LICENSE"
assert_true "home ownership is resolved inside the target system" \
  grep -Fq 'arch-chroot "$TARGET_ROOT" chown -R "$INSTALL_USER:$INSTALL_USER" "/home/$INSTALL_USER"' \
    "$ROOT_DIR/archiso-install.sh"
assert_true "cloned shell ownership is resolved inside the target system" \
  grep -Fq 'arch-chroot "$TARGET_ROOT" chown -R "$INSTALL_USER:$INSTALL_USER" "/home/$INSTALL_USER/.oh-my-zsh"' \
    "$ROOT_DIR/archiso-install.sh"
assert_true "Snapper configuration avoids the live ISO D-Bus" \
  grep -Fq 'arch-chroot "$TARGET_ROOT" snapper --no-dbus -c root create-config /' \
    "$ROOT_DIR/archiso-install.sh"
assert_false "live ISO does not resolve target users for chown" \
  grep -Eq '^chown -R "\$INSTALL_USER:' "$ROOT_DIR/archiso-install.sh"
assert_false "full installer never selects SDDM" \
  grep -Eiq 'sddm' "$ROOT_DIR/archiso-install.sh"

fixture_dir="$(mktemp -d "${TMPDIR:-/tmp}/archiso-unit.XXXXXX")"
trap 'rm -rf -- "$fixture_dir"' EXIT
login_config="$fixture_dir/plasmalogin.conf"
cat >"$login_config" <<'EOF'
[Autologin]
User=olduser
Session=old.desktop
Relogin=false

[Greeter]
PreselectedSession=plasma.desktop
EOF
assert_true "Plasma Login Manager auto-login configures the new account" \
  archiso_configure_plasmalogin_autologin "$login_config" installer
assert_eq "auto-login replaces the previous username exactly once" \
  "$(grep -c '^User=installer$' "$login_config")" "1"
assert_eq "auto-login selects the Plasma session exactly once" \
  "$(grep -c '^Session=plasma.desktop$' "$login_config")" "1"
assert_true "auto-login preserves unrelated manager settings" \
  grep -Fq 'Relogin=false' "$login_config"
assert_true "auto-login preserves greeter settings" \
  grep -Fq 'PreselectedSession=plasma.desktop' "$login_config"
archiso_configure_plasmalogin_autologin "$login_config" installer
assert_eq "auto-login configuration is idempotent" \
  "$(grep -c '^User=installer$' "$login_config")" "1"
assert_false "auto-login rejects unsafe account names" \
  archiso_configure_plasmalogin_autologin "$login_config" "not a username"
empty_login_config="$fixture_dir/plasmalogin-default.conf"
printf '[Greeter]\nPreselectedSession=plasma.desktop\n' >"$empty_login_config"
assert_true "auto-login adds the section when the manager has no active section" \
  archiso_configure_plasmalogin_autologin "$empty_login_config" installer
assert_true "auto-login preserves existing config when adding its section" \
  grep -Fq 'PreselectedSession=plasma.desktop' "$empty_login_config"
assert_eq "auto-login adds one section" \
  "$(grep -c '^\[Autologin\]$' "$empty_login_config")" "1"

standard_firstboot="$(archiso_firstboot_script standard it.mijorus.gearlever)"
minimal_firstboot="$(archiso_firstboot_script minimal)"
server_firstboot="$(archiso_firstboot_script server)"
host_firstboot="$(archiso_firstboot_script host)"
assert_true "first-boot script is valid Bash" \
  bash -n <(printf '%s\n' "$standard_firstboot")
assert_true "Standard first-boot script allows SSH" \
  grep -Fq '  ufw allow 22/tcp' <(printf '%s\n' "$standard_firstboot")
assert_true "Standard first-boot script enables ufw.service so the firewall persists across reboots" \
  grep -Fq '  systemctl enable --now ufw.service' <(printf '%s\n' "$standard_firstboot")
assert_true "Server first-boot script allows SSH" \
  grep -Fq '  ufw allow 22/tcp' <(printf '%s\n' "$server_firstboot")
assert_true "host alias first-boot script allows SSH" \
  grep -Fq '  ufw allow 22/tcp' <(printf '%s\n' "$host_firstboot")
assert_false "Minimal first-boot script has no SSH firewall rule" \
  grep -Fq 'ufw allow 22/tcp' <(printf '%s\n' "$minimal_firstboot")
assert_false "empty Flatpak list adds no empty app entry" \
  grep -Fq "  ''" <(printf '%s\n' "$minimal_firstboot")
assert_false "unknown first-boot profile is rejected" \
  archiso_firstboot_script bogus
standard_allow_line=$(grep -nF '  ufw allow 22/tcp' \
  <(printf '%s\n' "$standard_firstboot") | cut -d: -f1)
standard_enable_line=$(grep -nF '  ufw --force enable' \
  <(printf '%s\n' "$standard_firstboot") | cut -d: -f1)
standard_ufw_service_line=$(grep -nF '  systemctl enable --now ufw.service' \
  <(printf '%s\n' "$standard_firstboot") | cut -d: -f1)
assert_true "Standard first-boot script allows SSH before enabling UFW" \
  test "${standard_allow_line:-0}" -lt "${standard_enable_line:-0}"
assert_true "Standard first-boot script enables and starts ufw.service after enabling UFW" \
  test "${standard_enable_line:-0}" -lt "${standard_ufw_service_line:-0}"

assert_true "Standard desktop enables sshd for SSH and fail2ban protection" \
  bash -c 'grep -A1 -F "elif [[ \"\$PROFILE\" == host || \"\$PROFILE\" == standard ]]; then" "$1" | grep -Fq "enable sshd.service"' \
  _ "$ROOT_DIR/archiso-install.sh"

firstboot_bin="$fixture_dir/bin"
mkdir -p "$firstboot_bin"
cat >"$firstboot_bin/ufw" <<'STUB'
#!/usr/bin/env bash
printf 'ufw %s\n' "$*" >>"$STUB_LOG"
STUB
cat >"$firstboot_bin/systemctl" <<'STUB'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >>"$STUB_LOG"
STUB
cat >"$firstboot_bin/fail2ban-client" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
cat >"$firstboot_bin/flatpak" <<'STUB'
#!/usr/bin/env bash
printf 'flatpak %s\n' "$*" >>"$STUB_LOG"
if [[ " $* " == *" install "* && "$*" == *"bad.app"* ]]; then
  exit 1
fi
STUB
chmod +x "$firstboot_bin"/*

archiso_firstboot_script minimal good.app bad.app >"$fixture_dir/firstboot-fail.sh"
fail_log="$fixture_dir/firstboot-fail.log"
: >"$fail_log"
fail_rc=0
STUB_LOG="$fail_log" PATH="$firstboot_bin:$PATH" \
  bash "$fixture_dir/firstboot-fail.sh" >"$fixture_dir/firstboot-fail.out" 2>&1 || fail_rc=$?
assert_eq "first-boot failure exits non-zero" "$fail_rc" "1"
assert_true "failed Flatpak install still attempts later apps" \
  grep -Fq 'flatpak install --system --assumeyes flathub good.app' "$fail_log"
assert_true "failed Flatpak app is reported" \
  grep -Fq 'bad.app' "$fixture_dir/firstboot-fail.out"
assert_false "failed first-boot script stays enabled for retry" \
  grep -Fq 'systemctl disable archinstaller-firstboot.service' "$fail_log"

archiso_firstboot_script standard it.mijorus.gearlever >"$fixture_dir/firstboot-ok.sh"
ok_log="$fixture_dir/firstboot-ok.log"
: >"$ok_log"
ok_rc=0
STUB_LOG="$ok_log" PATH="$firstboot_bin:$PATH" \
  bash "$fixture_dir/firstboot-ok.sh" >/dev/null 2>&1 || ok_rc=$?
assert_eq "first-boot success exits zero" "$ok_rc" "0"
assert_true "successful first-boot script disables its service" \
  grep -Fq 'systemctl disable archinstaller-firstboot.service' "$ok_log"
assert_true "Standard first-boot script allows live UFW SSH" \
  grep -Fq 'ufw allow 22/tcp' "$ok_log"
assert_true "Standard first-boot script enables and starts ufw.service" \
  grep -Fq 'systemctl enable --now ufw.service' "$ok_log"
assert_true "Standard first-boot script enables fail2ban" \
  grep -Fq 'systemctl enable --now fail2ban.service' "$ok_log"
assert_true "Standard first-boot script installs Flatpak via Flathub" \
  grep -Fq 'flatpak install --system --assumeyes flathub it.mijorus.gearlever' "$ok_log"

archiso_firstboot_script minimal >"$fixture_dir/firstboot-empty.sh"
empty_log="$fixture_dir/firstboot-empty.log"
: >"$empty_log"
empty_rc=0
STUB_LOG="$empty_log" PATH="$firstboot_bin:$PATH" \
  bash "$fixture_dir/firstboot-empty.sh" >/dev/null 2>&1 || empty_rc=$?
assert_eq "first-boot works with an empty Flatpak list" "$empty_rc" "0"
assert_false "first-boot skips Flatpak when no apps are selected" \
  grep -Fq 'flatpak ' "$empty_log"

printf '\nunit-archiso: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
