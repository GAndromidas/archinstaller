#!/bin/bash
# Post-reboot verification for archinstaller.
#
# Run this AFTER rebooting into the freshly installed system — it checks
# live, booted state (kernel params, loaded drivers, active services) that
# the install log genuinely cannot: the log only shows what happened during
# install, under installer-specific conditions (high load, no real boot
# cycle yet). This is what actually confirms the install worked, not just
# that commands were issued.
#
# Entirely read-only: no writes, no sudo actions beyond reading files that
# require it (e.g. ufw/fail2ban status). Safe to run any time, repeatedly.
#
# Usage: bash verify.sh [--verbose]

set -uo pipefail

VERBOSE=false
[[ "${1:-}" == "--verbose" || "${1:-}" == "-v" ]] && VERBOSE=true

# Prompt once for sudo when interactive, then use noninteractive sudo -n for
# all privileged read-only probes below (no hidden prompts mid-check).
if [[ "$EUID" -ne 0 ]] && command -v sudo >/dev/null 2>&1; then
  if ! sudo -n true 2>/dev/null && [[ -t 0 ]]; then
    sudo -v || true
  fi
fi

if [ -t 1 ]; then
  RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
  BLUE='\033[38;2;62;147;175m'; MUTED='\033[38;2;108;112;134m'; BOLD='\033[1m'; RESET='\033[0m'
else
  RED=''; GREEN=''; YELLOW=''; BLUE=''; MUTED=''; BOLD=''; RESET=''
fi

PASS=0
WARN=0
FAIL=0

ok()   { printf "  ${GREEN}✓${RESET} %s\n" "$1"; PASS=$((PASS+1)); }
warn() { printf "  ${YELLOW}⚠${RESET} %s\n" "$1"; WARN=$((WARN+1)); }
bad()  { printf "  ${RED}✗${RESET} %s\n" "$1"; FAIL=$((FAIL+1)); }
info() { [[ "$VERBOSE" == true ]] && printf "  ${MUTED}·${RESET} %s\n" "$1"; }
# Neutral, always-visible note (no bench counting): for expected no-op
# sections so they don't render as an empty header in the report.
note() { printf "  ${MUTED}·${RESET} %s\n" "$1"; }
section() { printf "\n${BOLD}${BLUE}── %s ──${RESET}\n" "$1"; }

section "Boot"

if [ -d /sys/firmware/efi ]; then
  ok "Booted via UEFI"
else
  warn "Booted via BIOS/legacy — expected on some systems, just noting it"
fi

cmdline=$(cat /proc/cmdline 2>/dev/null || echo "")
if [[ -n "$cmdline" ]]; then
  ok "Kernel command line is populated"
  info "cmdline: $cmdline"
  if [[ "$cmdline" != *"root="* ]]; then
    warn "No root= in /proc/cmdline — unusual, worth a second look if boot felt slow/odd"
  fi
  # Managed keys (quiet, splash, rootflags, loglevel) must appear exactly
  # once — GRUB concatenates CMDLINE_LINUX + CMDLINE_LINUX_DEFAULT, so a key
  # in both lands here twice. (Multi-value keys like rd.luks.uuid are
  # legitimately repeated and deliberately not checked.)
  for _dup_key in quiet splash rootflags loglevel; do
    if [[ $(echo "$cmdline" | tr ' ' '\n' | grep -cE "^${_dup_key}(=|$)") -gt 1 ]]; then
      warn "Duplicate '${_dup_key}' on kernel cmdline — check GRUB_CMDLINE_LINUX vs GRUB_CMDLINE_LINUX_DEFAULT"
    fi
  done
  unset _dup_key
else
  bad "Could not read /proc/cmdline"
fi

# Two-binary trap: limine-mkinitcpio-hook registers ${ESP}/EFI/limine/
# limine_x64.efi in NVRAM, but that directory ships no limine.conf — booting
# it shows "[config file not found]" with an empty menu. Every NVRAM Limine
# entry must resolve to a config (same-dir, or the /boot/limine.conf
# fallback) or the next reboot can land on a dead menu.
if command -v efibootmgr &>/dev/null; then
  while IFS= read -r line; do
    [[ "$line" =~ ^Boot([0-9A-Fa-f]{4}) ]] || continue
    num="${BASH_REMATCH[1]}"
    echo "$line" | grep -qi limine || continue
    loader=$(echo "$line" | grep -oiE '\\[^ ]*\.efi' | head -1 || true)
    [[ -n "$loader" ]] || continue
    found=false
    resolved=""
    for esp in /boot /efi /boot/efi; do
      [[ -d "$esp" ]] || continue
      loader_unix=$(echo "$loader" | tr '\\' '/')
      dir=$(dirname "$loader_unix")
      if sudo -n test -f "$esp$dir/limine.conf" 2>/dev/null || [[ -f "$esp$dir/limine.conf" ]]; then
        found=true; resolved="$esp$dir/limine.conf"; break
      fi
    done
    if [[ "$found" == false ]]; then
      if sudo -n test -f /boot/limine.conf 2>/dev/null || [[ -f /boot/limine.conf ]]; then
        found=true; resolved="/boot/limine.conf"
      fi
    fi
    if [[ "$found" == true ]]; then
      ok "Boot$num ($loader) resolves to a limine.conf"
      if sudo -n grep -qE '^[[:space:]]*protocol:' "$resolved" 2>/dev/null || grep -qE '^[[:space:]]*protocol:' "$resolved" 2>/dev/null; then
        ok "Boot$num menu ($resolved) has bootable entries"
      else
        bad "Boot$num menu ($resolved) has no protocol: entries — activating anything in it panics"
      fi
    else
      bad "Boot$num ($loader) has no limine.conf (same-dir or /boot/limine.conf) — booting it shows '[config file not found]'"
    fi
  done < <(sudo -n efibootmgr -v 2>/dev/null || efibootmgr -v 2>/dev/null || true)
else
  info "efibootmgr not available, skipping NVRAM entry check"
fi

section "CPU & GPU drivers"

cpu_vendor="unknown"
grep -qi "GenuineIntel" /proc/cpuinfo 2>/dev/null && cpu_vendor="intel"
grep -qi "AuthenticAMD" /proc/cpuinfo 2>/dev/null && cpu_vendor="amd"
ok "CPU vendor: ${cpu_vendor}"

if [[ "$cpu_vendor" == "amd" ]] && [ -d /sys/devices/system/cpu/amd_pstate ]; then
  ok "amd_pstate driver active"
  scaling_driver=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver 2>/dev/null || echo "unknown")
  info "scaling_driver: $scaling_driver"
fi

# amd_pstate=active is a kernel cmdline param (step 6). If the driver is
# active in sysfs but the cmdline lacks it, a future bootloader rewrite
# could silently drop it — flag the mismatch now.
if [[ "$cpu_vendor" == "amd" ]]; then
  if [[ "$cmdline" == *"amd_pstate=active"* ]]; then
    ok "amd_pstate=active present on kernel cmdline"
  elif [ -d /sys/devices/system/cpu/amd_pstate ]; then
    warn "amd_pstate driver active but amd_pstate=active missing from /proc/cmdline — check bootloader merge"
  else
    info "amd_pstate not active (older Ryzen or ACPI CPUfreq in use — expected pre-Zen 3)"
  fi
fi

if command -v lspci &>/dev/null; then
  gpu_lines=$(lspci -k 2>/dev/null | grep -A3 -iE 'vga|3d controller|display controller')
  if echo "$gpu_lines" | grep -qi "kernel driver in use"; then
    while IFS= read -r drv; do
      ok "GPU kernel driver in use: $drv"
    done < <(echo "$gpu_lines" | grep -i "kernel driver in use" | sed 's/.*: //' | sort -u)
  else
    warn "No GPU kernel driver reported by lspci -k — may still be fine (e.g. modesetting needs no listed driver on some setups)"
  fi
else
  info "lspci not available, skipping GPU driver check"
fi

section "Storage"

if command -v lsblk &>/dev/null; then
  while IFS= read -r dev; do
    [[ -z "$dev" ]] && continue
    sched_file="/sys/block/$dev/queue/scheduler"
    if [[ -r "$sched_file" ]]; then
      active=$(grep -oE '\[[a-z-]+\]' "$sched_file" 2>/dev/null | tr -d '[]')
      ok "/dev/$dev I/O scheduler: ${active:-unknown}"
    fi
  done < <(lsblk -dn -o NAME 2>/dev/null | grep -vE '^(loop|sr|zram)')
fi

if grep -qE '^\S+\s+/\s+btrfs' /proc/mounts 2>/dev/null; then
  ok "Root filesystem: btrfs"
  if command -v snapper &>/dev/null; then
    snap_count=$(sudo -n snapper -c root list 2>/dev/null | awk 'NR>2 && $1 ~ /^[0-9]+$/ {count++} END {print count+0}')
    if sudo -n snapper -c root list &>/dev/null; then
      # Not requiring a separate /.snapshots mountpoint deliberately: for
      # the common single-subvolume layout it's just a nested subvolume
      # inside the already-mounted root filesystem, with no separate mount
      # at all — confirmed via a real install where `mountpoint -q` failed
      # this check yet snapper had successfully created 19 snapshots in
      # the same run. What actually matters is whether snapper works.
      ok "Snapper is working (${snap_count:-0} existing snapshots)"
      if pacman -Q snap-pac &>/dev/null; then
        ok "snap-pac hook present (pacman snapshots)"
      else
        warn "snap-pac not installed — no auto-snapshot on pacman transactions"
      fi
    else
      bad "'sudo snapper -c root list' failed — snapshots are not working. Check 'sudo btrfs subvolume list /' and /etc/fstab."
    fi
  fi
  if pacman -Q timeshift &>/dev/null; then
    ok "Timeshift installed"
    if pacman -Q timeshift-autosnap &>/dev/null; then
      ok "timeshift-autosnap hook present"
    else
      warn "timeshift-autosnap not installed — no auto-snapshot on pacman transactions"
    fi
  fi
  if ! command -v snapper &>/dev/null && ! pacman -Q timeshift &>/dev/null; then
    info "Neither snapper nor timeshift installed — snapshot checks skipped (expected)"
  fi
elif grep -qE '^\S+\s+/\s+ext4' /proc/mounts 2>/dev/null; then
  ok "Root filesystem: ext4"
  if command -v tune2fs &>/dev/null; then
    root_dev=$(findmnt -n -o SOURCE / 2>/dev/null)
    reserved=$(sudo -n tune2fs -l "$root_dev" 2>/dev/null | awk -F': ' '/Reserved block count/{print $2}')
    info "Reserved blocks: ${reserved:-unknown}"
  fi
fi

section "Security"

ufw_installed=false
firewalld_installed=false
command -v ufw &>/dev/null && ufw_installed=true
command -v firewall-cmd &>/dev/null && firewalld_installed=true
if [[ "$ufw_installed" == true ]] && sudo -n ufw status 2>/dev/null | grep -q "^Status: active"; then
  ok "UFW is active"
elif [[ "$firewalld_installed" == true ]] && sudo -n firewall-cmd --state 2>/dev/null | grep -q "running"; then
  ok "Firewalld is active"
elif [[ "$ufw_installed" == true && "$firewalld_installed" == true ]]; then
  bad "UFW and Firewalld are installed but neither is active"
elif [[ "$ufw_installed" == true ]]; then
  bad "UFW is installed but not active"
elif [[ "$firewalld_installed" == true ]]; then
  bad "Firewalld is installed but not running"
else
  warn "No firewall found (ufw/firewalld)"
fi

if systemctl is-active --quiet fail2ban 2>/dev/null; then
  jails=$(sudo -n fail2ban-client status 2>/dev/null | grep "Jail list" | sed 's/.*://;s/,/ /g; s/^[[:space:]]*//')
  if [[ -n "$jails" ]]; then
    ok "fail2ban active, jails: $jails"
    if echo "$jails" | grep -qw sshd; then
      ok "sshd jail is active"
    else
      bad "sshd jail is NOT in the active jail list — SSH is not protected"
    fi
  else
    bad "fail2ban is running but reports zero active jails — check 'sudo fail2ban-client status' and /etc/fail2ban/jail.local"
  fi
elif systemctl list-unit-files fail2ban.service &>/dev/null; then
  bad "fail2ban is installed but not running"
else
  info "fail2ban not installed — skipping"
fi

if command -v sshd &>/dev/null; then
  ssh_t=$(sudo -n sshd -T 2>&1); ssh_rc=$?
  prl=$(awk 'tolower($1)=="permitrootlogin" {print $2; exit}' <<< "$ssh_t")
  case "${prl,,}" in
    prohibit-password|no)
      ok "sshd PermitRootLogin is hardened ($prl)"
      ;;
    "")
      if [[ "$ssh_rc" -ne 0 ]]; then
        bad "sshd -T failed (rc=$ssh_rc): ${ssh_t:0:160}"
      else
        # Observed in the field: sshd -T exits 0 but its dump contains no
        # permitrootlogin line at all. Fall back to file-level checks.
        _dropin="/etc/ssh/sshd_config.d/00-archinstaller-hardening.conf"
        _xg=/etc/ssh/sshd_config
        _fileok=false
        if [[ -f "$_dropin" ]] && sudo -n grep -qi '^[[:space:]]*PermitRootLogin[[:space:]]\+prohibit-password' "$_dropin" 2>/dev/null; then
          _incl=$(sudo -n grep -nE '^[[:space:]]*Include[[:space:]].*sshd_config\.d' "$_xg" 2>/dev/null | head -1 | cut -d: -f1)
          if [[ -n "$_incl" ]] && sudo -n awk -v n="$_incl" '
              NR >= n { exit 0 }
              /^[[:space:]]*#/ { next }
              /^[[:space:]]*$/ { next }
              { k = tolower($1); if (k ~ /^(permitrootlogin|maxauthtries|logingracetime|maxstartups|clientaliveinterval|clientalivecountmax)$/) exit 1 }
            ' "$_xg" 2>/dev/null; then
            _fileok=true
          fi
        fi
        if [[ "$_fileok" == true ]]; then
          ok "sshd hardening verified at file level (sshd -T dump lacks PermitRootLogin; drop-in + Include position OK)"
        else
          warn "sshd -T dump lacks PermitRootLogin and file-level check is not conclusive — inspect $_dropin and Include position in $_xg"
        fi
      fi
      ;;
    *)
      bad "sshd PermitRootLogin is '$prl' (want prohibit-password or stricter) — check sshd_config.d drop-in sort order and Include position"
      ;;
  esac
else
  info "openssh not installed — skipping sshd hardening check"
fi

section "Networking"

if command -v ethtool &>/dev/null; then
  wol_checked=false
  for iface in /sys/class/net/*; do
    ifname=$(basename "$iface")
    [[ "$ifname" == "lo" ]] && continue
    [[ -d "$iface/wireless" ]] && continue
    if ethtool "$ifname" 2>/dev/null | grep -q "Supports Wake-on"; then
      wol_checked=true
      wol_now=$(ethtool "$ifname" 2>/dev/null | awk -F': ' '/Wake-on/{print $2; exit}')
      if [[ "$wol_now" == "g" ]]; then
        ok "Wake-on-LAN enabled on $ifname (Wake-on: g)"
      else
        warn "$ifname supports Wake-on-LAN but it's currently '$wol_now', not 'g' — check the wol-$ifname.service / udev rule"
      fi
    fi
  done
  [[ "$wol_checked" == false ]] && note "No Wake-on-LAN-capable wired interface found (expected on VMs / Wi-Fi-only systems) — nothing to verify"
else
  note "ethtool not available — skipping Wake-on-LAN check"
fi

section "Maintenance timers"

if systemctl is-enabled --quiet paccache.timer 2>/dev/null; then
  ok "paccache.timer enabled (pacman cache pruning)"
else
  warn "paccache.timer not enabled — pacman cache will grow unbounded"
fi
if systemctl is-enabled --quiet fstrim.timer 2>/dev/null; then
  ok "fstrim.timer enabled (periodic SSD TRIM)"
else
  info "fstrim.timer not enabled (expected on HDD-only systems)"
fi

section "Shell & tools"

current_shell=$(getent passwd "${USER:-$(whoami)}" 2>/dev/null | cut -d: -f7)
if [[ "$current_shell" == *zsh* ]]; then
  ok "Default shell is zsh"
else
  warn "Default shell is '$current_shell', not zsh — log out and back in if you just installed, or check 'chsh -l'"
fi
if command -v starship &>/dev/null; then ok "Starship prompt installed"; else warn "Starship not found"; fi

if command -v yay &>/dev/null; then
  ok "yay (AUR helper) installed"
else
  warn "yay not found"
fi

if pacman -Q steam &>/dev/null || pacman -Q ananicy-cpp &>/dev/null; then
  section "Gaming"
  if pacman -Q ananicy-cpp &>/dev/null; then
    if systemctl is-enabled --quiet ananicy-cpp.service 2>/dev/null; then ok "Ananicy-Cpp enabled (ananicy-cpp.service)"; else warn "ananicy-cpp installed but ananicy-cpp.service is not enabled"; fi
    systemctl is-active --quiet ananicy-cpp.service 2>/dev/null && ok "Ananicy-Cpp is running" || warn "ananicy-cpp.service is not running (may require reboot or 'sudo systemctl start ananicy-cpp.service')"
    # CachyOS layout is /etc/ananicy.d/{ananicy.conf,*.types,*.cgroups,00-default/**/*.rules} —
    # so accept any of those, not just top-level *.rules. Fall back to the
    # pacman database (package installed but dir not yet populated).
    _rules_count=$(find /etc/ananicy.d -type f \( -name '*.rules' -o -name '*.types' -o -name '*.cgroups' -o -name 'ananicy.conf' \) 2>/dev/null | wc -l)
    if [[ "${_rules_count:-0}" -gt 0 ]]; then
      ok "Ananicy rules present in /etc/ananicy.d (${_rules_count} files)"
      info "rules files: $(find /etc/ananicy.d -type f \( -name '*.rules' -o -name '*.types' -o -name '*.cgroups' -o -name 'ananicy.conf' \) 2>/dev/null | head -5 | tr '\n' ' ')"
    elif pacman -Q cachyos-ananicy-rules-git &>/dev/null || pacman -Q cachyos-ananicy-rules &>/dev/null || pacman -Q ananicy-rules-git &>/dev/null; then
      ok "Ananicy rules package installed ($(pacman -Q cachyos-ananicy-rules-git cachyos-ananicy-rules ananicy-rules-git 2>/dev/null | tr '\n' ' '))"
      info "/etc/ananicy.d holds no rule files yet — check 'pacman -Ql <pkg>' and 'ls -R /etc/ananicy.d'"
    else warn "no Ananicy rules found in /etc/ananicy.d — install cachyos-ananicy-rules-git"; fi
  fi
  pacman -Q steam &>/dev/null && ok "Steam installed"
  pacman -Q lib32-vulkan-icd-loader &>/dev/null && ok "32-bit Vulkan loader present (multilib working)"
fi

echo ""
printf "${BOLD}── Summary: ${GREEN}%d passed${RESET}${BOLD}, ${YELLOW}%d warnings${RESET}${BOLD}, ${RED}%d failed${RESET}${BOLD} ──${RESET}\n" "$PASS" "$WARN" "$FAIL"
echo ""
if [[ "$FAIL" -gt 0 ]]; then
  echo "Some checks failed — worth investigating before considering this a clean install."
  exit 1
elif [[ "$WARN" -gt 0 ]]; then
  echo "No failures, but a few things worth a look above."
  exit 0
else
  echo "Everything checked out."
  exit 0
fi
