#!/usr/bin/env bash
# Integration test harness for archinstaller.
#
# Phase 1 (default, safe everywhere): syntax smoke test, unit tests, and
# ShellCheck is gated on errors only (warnings are pre-existing tech debt).
#
# Phase 2 (--run-vm, needs QEMU/OVMF and an Arch ISO): boots the official
# Arch ISO with this project shared into the guest. The user can manually
# exercise the full installer against the disposable QEMU virtual disk.
# The harness never runs the destructive installer automatically.
#
# Phase 2 never runs unless explicitly requested, and skips (exit 0) with
# a clear reason when prerequisites are missing, so CI stays green.
#
# Usage:
#   bash tests/integration.sh            # phase 1 only
#   bash tests/integration.sh --run-vm   # phase 1 + VM boot (needs ARCH_ISO)
#
# Env for phase 2:
#   ARCH_ISO     path to an official Arch Linux ISO (required)
#   ITEST_MEM    guest RAM in MB (default 4096)
#   ITEST_DISK   guest disk size in GB (default 20)

set -uo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN_VM=false
[[ "${1:-}" == "--run-vm" ]] && RUN_VM=true

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL: $1"; }
skip() { echo "SKIP: $1"; }

phase() { echo ""; echo "=== $1 ==="; }

# ---------- Phase 1: static checks ----------
phase "Phase 1 — static checks"

if bash "$ROOT_DIR/tests/syntax.sh"; then
  pass "syntax smoke test"
else
  fail "syntax smoke test"
fi

if bash "$ROOT_DIR/tests/unit.sh"; then
  pass "bootloader cmdline unit tests"
else
  fail "bootloader cmdline unit tests"
fi

if bash "$ROOT_DIR/tests/unit_libs.sh"; then
  pass "lib contract unit tests"
else
  fail "lib contract unit tests"
fi

if bash "$ROOT_DIR/tests/unit_ssh.sh"; then
  pass "ssh hardening unit tests"
else
  fail "ssh hardening unit tests"
fi

if bash "$ROOT_DIR/tests/unit_perf.sh"; then
  pass "perf helper unit tests"
else
  fail "perf helper unit tests"
fi

if bash "$ROOT_DIR/tests/unit_archiso.sh"; then
  pass "Arch ISO installer helper unit tests"
else
  fail "Arch ISO installer helper unit tests"
fi

if command -v shellcheck &>/dev/null; then
  # Error severity only: warning-level findings predate this harness.
  if shellcheck --severity=error -x "$ROOT_DIR/install.sh" "$ROOT_DIR/archiso-install.sh" \
    "$ROOT_DIR"/scripts/common.sh \
    "$ROOT_DIR"/scripts/verify.sh "$ROOT_DIR"/scripts/lib/*.sh "$ROOT_DIR"/scripts/lib/*/*.sh \
    "$ROOT_DIR"/scripts/modules/*.sh "$ROOT_DIR"/tests/*.sh; then
    pass "shellcheck (error severity)"
  else
    fail "shellcheck (error severity)"
  fi
else
  skip "shellcheck not installed — error-severity gate not run"
fi

# ---------- Phase 2: VM boot (opt-in only) ----------
if [[ "$RUN_VM" != true ]]; then
  skip "phase 2 VM boot (pass --run-vm on a KVM host with ARCH_ISO set)"
  echo ""
  echo "integration: $PASS passed, $FAIL failed"
  exit "$([ "$FAIL" -eq 0 ] && echo 0 || echo 1)"
fi

phase "Phase 2 — VM boot"

need() {
  if ! command -v "$1" &>/dev/null; then
    skip "phase 2: missing prerequisite '$1'"
    return 1
  fi
  return 0
}

need qemu-system-x86_64 || { echo "integration: $PASS passed, $FAIL failed"; exit 0; }
need qemu-img || { echo "integration: $PASS passed, $FAIL failed"; exit 0; }
[[ -n "${ARCH_ISO:-}" && -f "${ARCH_ISO:-}" ]] || {
  skip "phase 2: set ARCH_ISO to an official Arch Linux ISO path"
  echo "integration: $PASS passed, $FAIL failed"
  exit 0
}

MEM="${ITEST_MEM:-4096}"
DISKGB="${ITEST_DISK:-20}"
WORKDIR="/tmp/archinstaller-itest"
mkdir -p "$WORKDIR" || { fail "phase 2: cannot create $WORKDIR"; echo "integration: $PASS passed, $FAIL failed"; exit 1; }

DISK="$WORKDIR/disk.qcow2"
if [[ ! -f "$DISK" ]]; then
  if qemu-img create -f qcow2 "$DISK" "${DISKGB}G"; then
    pass "phase 2: created ${DISKGB}G test disk"
  else
    fail "phase 2: disk creation failed"
    echo "integration: $PASS passed, $FAIL failed"
    exit 1
  fi
else
  echo "Reusing existing test disk: $DISK (delete it for a from-scratch run)"
fi

# OVMF firmware varies by distro — use a matching code and variable store.
OVMF_CODE=""
OVMF_VARS=""
for candidate in /usr/share/edk2-ovmf/x64/OVMF_CODE.fd \
  /usr/share/edk2-ovmf/x64/OVMF_CODE.4m.fd \
  /usr/share/edk2/x64/OVMF_CODE.4m.fd \
  /usr/share/edk2/ovmf/OVMF_CODE.fd \
  /usr/share/OVMF/OVMF_CODE.fd; do
  vars_candidate="${candidate/OVMF_CODE/OVMF_VARS}"
  if [[ -f "$candidate" && -f "$vars_candidate" ]]; then
    OVMF_CODE="$candidate"
    OVMF_VARS="$vars_candidate"
    break
  fi
done

QEMU_FW_ARGS=()
if [[ -n "$OVMF_CODE" ]]; then
  if ! cp -f "$OVMF_CODE" "$WORKDIR/OVMF_CODE.fd" ||
    ! cp -f "$OVMF_VARS" "$WORKDIR/OVMF_VARS.fd"; then
    fail "phase 2: could not stage OVMF firmware files"
    echo "integration: $PASS passed, $FAIL failed"
    exit 1
  fi
  QEMU_FW_ARGS=(-drive "if=pflash,format=raw,readonly=on,file=$WORKDIR/OVMF_CODE.fd"
    -drive "if=pflash,format=raw,file=$WORKDIR/OVMF_VARS.fd")
  echo "UEFI boot via $OVMF_CODE with writable vars from $OVMF_VARS"
else
  skip "phase 2: matching OVMF code/vars pair not found — the full installer requires UEFI"
  echo "integration: $PASS passed, $FAIL failed"
  exit 0
fi

KVM_ARGS=()
[[ -c /dev/kvm ]] && KVM_ARGS=(-enable-kvm) || echo "No /dev/kvm — emulation will be slow (TCG)"

cat <<EOF

Starting VM: ${MEM}MB RAM, ${DISKGB}G disk, ISO: ${ARCH_ISO}
This project is shared into the guest at /mnt/archinstaller (9p, read-only).

In-guest steps:
  1. Boot the ISO in UEFI mode (OVMF is required by archiso-install.sh).
  2. Mount the shared folder and inspect the full installer:
       mount -t 9p -o version=9p2000.L,ro hostshare /mnt/archinstaller
       cd /mnt/archinstaller
       bash ./archiso-install.sh --dry-run
  3. To exercise the destructive flow, target only the VM's disposable disk:
       bash ./archiso-install.sh --disk /dev/vda
     Confirm the prompted exact path. Never substitute a host disk.
  4. After the VM installation, the existing post-install configurator can
     be inspected separately with 'bash ./install.sh --dry-run'.

Press Ctrl+A then X to quit QEMU when done. The harness waits here —
close QEMU to finish phase 2.
EOF

if qemu-system-x86_64 "${KVM_ARGS[@]}" -m "$MEM" -smp 2 \
  "${QEMU_FW_ARGS[@]}" \
  -drive "file=$DISK,format=qcow2,if=virtio" \
  -cdrom "$ARCH_ISO" -boot order=d \
  -nic "user,hostfwd=tcp::2222-:22" \
  -fsdev "local,id=hostshare,path=$ROOT_DIR,security_model=none,readonly=on" \
  -device virtio-9p-pci,fsdev=hostshare,mount_tag=hostshare \
  -nographic; then
  pass "phase 2: VM session completed (review in-guest results above)"
else
  fail "phase 2: QEMU exited abnormally"
fi

echo ""
echo "integration: $PASS passed, $FAIL failed"
exit "$([ "$FAIL" -eq 0 ] && echo 0 || echo 1)"
