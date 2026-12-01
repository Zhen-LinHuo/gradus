#!/bin/sh
# One cell of the install matrix: install into a fresh qcow2 from the live
# medium in unattended (answer-file) mode, then boot the result from disk.
#
#   vm-install.sh FS FW        (FS: ext4|btrfs|xfs — FW: bios|uefi)
#
# Environment: run on a host with KVM and qemu-system-x86_64.  For FW=uefi set
# OVMF to the OVMF firmware image (the _CODE file).  Artifacts land in
# .build/vm-FS-FW/: the serial transcript of each phase is the evidence.
#
# Assertions, from the serial transcript only (no screenshots):
#   install phase: "installed; declaration kept" appears
#   boot phase:    the installed system reaches its login prompt
set -eu
FS=${1:?usage: vm-install.sh FS FW}
FW=${2:?usage: vm-install.sh FS FW}

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
B="$ROOT/.build/vm-$FS-$FW"
mkdir -p "$B"
RUNLOG="$B/run.log"

# The rig owns the host's qemu: a stale VM holding the disk image would
# deadlock this cell, and two overlapping runs would stomp on the same
# transcript.  flock makes an overlap a clean skip; a stale VM is cleared.
pkill -f qemu-system-x86_64 2>/dev/null || true
sleep 2
exec 9>"$ROOT/.build/mx.lock"
flock -n 9 || { echo "another matrix run is active; skipping"; exit 0; }

# GEN / FIXTURE / DISK2 let one cell carry a different answer set: the v2
# fixture answers point at files in the share, and its answers name a second
# disk, so the rig has to provide both.  The defaults are the v1 cell.
GEN=${GEN:-$ROOT/scripts/rig/gen-answers.sh}
FIXTURE=${FIXTURE:-}
DISK2=${DISK2:-}

# 1. the medium (make iso embeds the source tarball and prints the store path)
sh "$GEN" "$FS" "$FW" > "$B/answers.scm"
mkdir -p "$B/share"
if [ -n "$WEB" ]; then
  # WEB=1 runs the interactive path: no answers in the share and none baked
  # into the medium, so the medium starts the web front end and the install
  # is driven from a browser through the host forward.
  make -C "$ROOT" iso >/dev/null
else
  cp "$B/answers.scm" "$B/share/answers.scm"
  if [ -n "$FIXTURE" ]; then
    sh "$FIXTURE" "$B/share"
  fi
  # Bake the cell's answers into the medium: no 9p dependency at install time.
  GRADUS_ANSWERS="$B/answers.scm" make -C "$ROOT" iso >/dev/null
fi
ISO=$(cat "$ROOT/.build/iso-path")
test -f "$ISO"

# 2. install phase: CD first, blank disk, share with the answer file
rm -f "$B/disk.qcow2" "$B/serial-install.log"
qemu-img create -f qcow2 "$B/disk.qcow2" 20G >/dev/null
DRIVE2=""
if [ -n "$DISK2" ]; then
  rm -f "$B/disk2.qcow2"
  qemu-img create -f qcow2 "$B/disk2.qcow2" "$DISK2" >/dev/null
  DRIVE2="-drive file=$B/disk2.qcow2,if=virtio,format=qcow2"
fi
# UEFI firmware is loaded as pflash, not with -bios: this distribution's
# OVMF build does not initialise at all under -bios -- no serial output,
# no framebuffer, only QEMU's "Guest has not initialized the display" --
# while the same image under pflash loads the DVD and starts GRUB.  The
# vars image has to be writable per run, so it is copied beside the cell.
OVMF_ARGS=""
if [ "$FW" = uefi ]; then
  OVMF_CODE=${OVMF:?set OVMF to the OVMF code image}
  OVMF_VARS_TEMPLATE=${OVMF_VARS:-$(dirname "$OVMF_CODE")/ovmf-x86_64-vars.bin}
  [ -f "$OVMF_VARS_TEMPLATE" ] || { echo "no OVMF vars template: $OVMF_VARS_TEMPLATE" >&2; exit 1; }
  cp "$OVMF_VARS_TEMPLATE" "$B/ovmf-vars.bin"
  OVMF_ARGS="-drive if=pflash,format=raw,readonly=on,file=$OVMF_CODE -drive if=pflash,format=raw,file=$B/ovmf-vars.bin"
fi
qemu-system-x86_64 -enable-kvm -m 16384 -display none -daemonize \
  -serial "file:$B/serial-install.log" \
  -monitor "unix:$B/mon-install.sock,server,nowait" \
  -netdev "user,id=n0,hostfwd=tcp::18443-10.0.2.15:8080" \
  -device "virtio-net-pci,netdev=n0" \
  -boot order=d \
  -cdrom "$ISO" \
  -drive "file=$B/disk.qcow2,if=virtio,format=qcow2" $DRIVE2 \
  -virtfs "local,id=repo,path=$B/share,mount_tag=repo,security_model=none" \
  -pidfile "$B/qemu.pid" $OVMF_ARGS
trap 'kill "$(cat "$B/qemu.pid" 2>/dev/null)" 2>/dev/null || true' EXIT

deadline=$(( $(date +%s) + 2700 ))
until grep -qE "installed;|install failed|installation failed|the installer exited|gradus-installer-exit-" "$B/serial-install.log" 2>/dev/null; do
  [ "$(date +%s)" -gt "$deadline" ] && { echo "TIMEOUT waiting for the install"; exit 1; }
  sleep 15
done
kill "$(cat "$B/qemu.pid")" 2>/dev/null || true
sleep 2
grep -q "installed;" "$B/serial-install.log" || {
  echo "INSTALL FAILED ($FS/$FW):"; tail -8 "$B/serial-install.log"; exit 1; }
echo "install OK ($FS/$FW)"

# 3. boot phase: disk only, no CD, no share
rm -f "$B/serial-boot.log"
qemu-system-x86_64 -enable-kvm -m 2048 -display none -daemonize \
  -serial "file:$B/serial-boot.log" \
  -drive "file=$B/disk.qcow2,if=virtio,format=qcow2" $DRIVE2 \
  -pidfile "$B/qemu.pid" $OVMF_ARGS
deadline=$(( $(date +%s) + 300 ))
until grep -q "login:" "$B/serial-boot.log" 2>/dev/null; do
  [ "$(date +%s)" -gt "$deadline" ] && { echo "TIMEOUT waiting for the login prompt"; exit 1; }
  sleep 10
done
kill "$(cat "$B/qemu.pid")" 2>/dev/null || true
echo "boot OK ($FS/$FW): the installed system reached its login prompt"
trap - EXIT
