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

MODE=${MODE:-simple}
TABLE=${TABLE:-gpt}
SMP=${SMP:-8}

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)

# GEN / FIXTURE / DISK2 let one cell carry a different answer set: the v2
# fixture answers point at files in the share, and its answers name a second
# disk, so the rig has to provide both.  The defaults are the v1 cell.  These
# are read before the cell directory is named, because the answer set is part
# of what makes a cell distinct.
GEN=${GEN:-$ROOT/scripts/rig/gen-answers.sh}
FIXTURE=${FIXTURE:-}
DISK2=${DISK2:-}

# The cell's directory carries what makes it a different cell: the storage
# shape, the partition table, and the answer set.  Two cells that differ in
# any of those must not overwrite each other's transcript and disk.
# The matrix knows this cell's name, and the directory must be the cell's
# own: two cells that differ only in their answers would otherwise share one
# and destroy each other's transcript after the first reported PASS.  An
# explicit CELL wins; the derivation below is for a hand-run cell with no
# matrix behind it.
if [ -z "${CELL:-}" ]; then
  if [ "$MODE" = simple ]; then CELL="$FS-$FW"; else CELL="$FS-$FW-$MODE"; fi
  [ "$TABLE" = gpt ] || CELL="$CELL-$TABLE"
  # The proxy and the adopted disk change what the cell proves, and a cell that
  # shares a directory with another overwrites its transcript.
  [ -n "${PROXY:-}" ] && CELL="$CELL-proxy"
  [ -n "${CACHE:-}" ] && CELL="$CELL-cache"
  case "$GEN" in
    */gen-answers.sh) : ;;
    *) CELL="$CELL-$(basename "$GEN" .sh)" ;;
  esac
fi
B="$ROOT/.build/vm-$CELL"
mkdir -p "$B"
RUNLOG="$B/run.log"

# The rig owns the host's qemu: a stale VM holding the disk image would
# deadlock this cell, and two overlapping runs would stomp on the same
# transcript.  flock makes an overlap a clean skip; a stale VM is cleared.
# The skip must NOT exit 0: the matrix reads exit 0 as a PASS, and a cell
# that never ran would be recorded as one -- which is how v2-bios passed in
# two seconds while cache-bios still held the lock.
pkill -f qemu-system-x86_64 2>/dev/null || true
sleep 2
exec 9>"$ROOT/.build/mx.lock"
flock -n 9 || { echo "another matrix run is active; skipping" >&2; exit 75; }

# 1. the medium (make iso embeds the source tarball and prints the store path)
sh "$GEN" "$FS" "$FW" > "$B/answers.scm"
mkdir -p "$B/share"
# ${WEB:-}: the answers path leaves it unset, and `set -u` would end the
# cell before it started -- which it did, until a cell ran without WEB=1.
if [ -n "${WEB:-}" ]; then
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

# A cell that tests the cache runs one: a private CA, a builder key of its own,
# TLS in front of `guix publish`.  The two files the answers name are copied
# into the share the guest sees as /repo.
if [ -n "${CACHE:-}" ]; then
  sh "$ROOT/scripts/rig/publish-up.sh" start "$B"
  cp "$B/ca.pem" "$B/share/ca.pem"
  cp "$B/cache.pub" "$B/share/cache.pub"
fi

# The proxy, when the cell asks for one, is started before the guest and its
# log is the evidence that the installation went through it.
if [ -n "${PROXY:-}" ]; then
  sh "$ROOT/scripts/rig/proxy-up.sh" start "$B"
fi

# 2. install phase: CD first, blank disk, share with the answer file.
# The pid and monitor files are removed with the transcript: a stale one makes
# qemu refuse to start ("cannot lock pid file") and the cell then waits out its
# whole deadline for a transcript nobody is writing.
rm -f "$B/disk.qcow2" "$B/serial-install.log" "$B/qemu.pid" "$B/mon-install.sock"
qemu-img create -f qcow2 "$B/disk.qcow2" 20G >/dev/null
DRIVE2=""
# An adopted volume is the opposite of a blank disk: it is written before the
# install and must come out unchanged.  mke2fs -d builds the file system and
# its contents without a mount, which is what lets this run unprivileged.
if [ -n "${ADOPT:-}" ]; then
  rm -f "$B/disk2.raw" "$B/disk2.qcow2" "$B/marker.out"
  mkdir -p "$B/adopt-data"
  printf 'preserved by the operator\n' > "$B/adopt-data/marker.txt"
  sha256sum "$B/adopt-data/marker.txt" | cut -d' ' -f1 > "$B/marker.sha"
  truncate -s 2G "$B/disk2.raw"
  guix shell -q e2fsprogs -- \
    mke2fs -q -t ext4 -L DATA -d "$B/adopt-data" "$B/disk2.raw"
  qemu-img convert -O qcow2 "$B/disk2.raw" "$B/disk2.qcow2"
  rm -f "$B/disk2.raw"
  DRIVE2="-drive file=$B/disk2.qcow2,if=virtio,format=qcow2"
elif [ -n "$DISK2" ]; then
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
  # The template lives in the store, where files are read-only; a copy keeps
  # that mode, and qemu then cannot open it for writing.  A leftover copy from
  # an earlier attempt is read-only too, so it is removed first: `cp` onto it
  # fails with the same "Permission denied" and looks like the same bug.
  rm -f "$B/ovmf-vars.bin"
  # A previous run leaves the vars file read-only (see below), so it has to go
  # before the copy rather than after it.
  rm -f "$B/ovmf-vars.bin"
  cp "$OVMF_VARS_TEMPLATE" "$B/ovmf-vars.bin"
  chmod u+w "$B/ovmf-vars.bin"
  OVMF_ARGS="-drive if=pflash,format=raw,readonly=on,file=$OVMF_CODE -drive if=pflash,format=raw,file=$B/ovmf-vars.bin"
fi
qemu-system-x86_64 -enable-kvm -m 16384 -smp "$SMP" -display none -daemonize \
  -serial "file:$B/serial-install.log" \
  -monitor "unix:$B/mon-install.sock,server,nowait" \
  -netdev "user,id=n0,hostfwd=tcp::18443-10.0.2.15:8080" \
  -device "virtio-net-pci,netdev=n0" \
  -boot order=d \
  -cdrom "$ISO" \
  -drive "file=$B/disk.qcow2,if=virtio,format=qcow2" $DRIVE2 \
  -virtfs "local,id=repo,path=$B/share,mount_tag=repo,security_model=none" \
  -pidfile "$B/qemu.pid" $OVMF_ARGS
trap 'kill "$(cat "$B/qemu.pid" 2>/dev/null)" 2>/dev/null || true
  # The cache and proxy daemons outlive the cell unless they are stopped here;
  # a leftover one also keeps the matrix lock (fd 9) held if it inherited it.
  [ -n "${CACHE:-}" ] && sh "$ROOT/scripts/rig/publish-up.sh" stop "$B" 2>/dev/null || true
  [ -n "${PROXY:-}" ] && sh "$ROOT/scripts/rig/proxy-up.sh" stop "$B" 2>/dev/null || true' EXIT

deadline=$(( $(date +%s) + 7200 ))
until grep -qE "installed;|install failed|installation failed|the installer exited|gradus-installer-exit-" "$B/serial-install.log" 2>/dev/null; do
  [ "$(date +%s)" -gt "$deadline" ] && { echo "TIMEOUT waiting for the install"; exit 1; }
  sleep 15
done
install_pid=$(cat "$B/qemu.pid" 2>/dev/null || true)
kill "$install_pid" 2>/dev/null || true
# The image is locked while the installer still runs: a boot attempt started
# too early fails with "Failed to get write lock" and then reads an empty
# transcript, which looks exactly like a machine that will not boot.
i=0
while [ -n "$install_pid" ] && kill -0 "$install_pid" 2>/dev/null && [ $i -lt 30 ]; do
  i=$((i+1)); sleep 1
done
grep -q "installed;" "$B/serial-install.log" || {
  echo "INSTALL FAILED ($FS/$FW):"; tail -8 "$B/serial-install.log"; exit 1; }
if [ -n "${CACHE:-}" ]; then
  sh "$ROOT/scripts/rig/publish-up.sh" stop "$B"
  # A nar is downloaded only after its narinfo was accepted, so nar requests are
  # what proves the cache served the installation — narinfo requests only prove
  # it was asked.
  nars=$(grep -ac "/nar/" "$B/socat.log" 2>/dev/null || true)
  if [ "${nars:-0}" -gt 0 ]; then
    echo "fetched through the cache: $nars nar requests"
  else
    echo "CACHE FAILED ($FS/$FW): no nar was taken from the cache"
    exit 1
  fi
  sh "$ROOT/scripts/rig/check-ca-trust.sh" "$B/disk.qcow2" "$B/ca.pem" 2
fi
if [ -n "${PROXY:-}" ]; then
  sh "$ROOT/scripts/rig/proxy-up.sh" stop "$B"
  if grep -qE "Connect|CONNECT|GET |POST " "$B/proxy.log" 2>/dev/null; then
    echo "fetched through the proxy: $(grep -cE 'Connect|GET |CONNECT' "$B/proxy.log") requests logged"
  else
    echo "PROXY FAILED ($FS/$FW): the installation logged no request through the proxy"
    exit 1
  fi
fi
if [ -n "${ADOPT:-}" ]; then
  qemu-img convert -O raw "$B/disk2.qcow2" "$B/disk2-check.raw"
  guix shell -q e2fsprogs -- \
    debugfs -R "dump /marker.txt $B/marker.out" "$B/disk2-check.raw" >/dev/null 2>&1 || true
  rm -f "$B/disk2-check.raw"
  got=$(sha256sum "$B/marker.out" 2>/dev/null | cut -d' ' -f1 || true)
  want=$(cat "$B/marker.sha")
  if [ "$got" = "$want" ]; then
    echo "preserved: the adopted volume still holds the operator's file"
  else
    echo "PRESERVATION FAILED ($FS/$FW): the adopted volume changed"
    exit 1
  fi
fi
echo "install OK ($FS/$FW)"

# 3. boot phase: disk only, no CD, no share
rm -f "$B/serial-boot.log" "$B/qemu.pid" "$B/mon-boot.sock"
rm -f "$B/mon-boot.sock"
qemu-system-x86_64 -enable-kvm -m 2048 -smp 2 -display none -daemonize \
  -serial "file:$B/serial-boot.log" \
  -monitor "unix:$B/mon-boot.sock,server,nowait" \
  -drive "file=$B/disk.qcow2,if=virtio,format=qcow2" $DRIVE2 \
  -pidfile "$B/qemu.pid" $OVMF_ARGS

# A qemu that refused to start writes nothing: say so here rather than let the
# wait below run out and blame the guest.
sleep 1
boot_pid=$(cat "$B/qemu.pid" 2>/dev/null || true)
if [ -z "$boot_pid" ] || ! kill -0 "$boot_pid" 2>/dev/null; then
  echo "BOOT FAILED ($FS/$FW): qemu did not start"
  exit 1
fi

# An encrypted root stops at GRUB, which is the right behaviour and not a
# failure: the passphrase is typed the way the console expects it, one key at a
# time, and the login prompt is asserted after the unlock.
if [ "$MODE" = luks ]; then
  # GRUB asks for the passphrase on the machine's console, before the kernel
  # exists: the serial line carries nothing until the root is unlocked, so
  # waiting for the prompt there waits forever.  The keyboard, however, is the
  # monitor's, whatever the guest is drawing on.
  sleep 20
  echo "typing the passphrase into the console ($FS/$FW-LUKS)"
  python3 "$ROOT/scripts/rig/send-keys.py" "$B/mon-boot.sock" "${PASSPHRASE:-graduspass}"
fi

deadline=$(( $(date +%s) + 300 ))
until grep -q "login:" "$B/serial-boot.log" 2>/dev/null; do
  [ "$(date +%s)" -gt "$deadline" ] && {
    kill "$(cat "$B/qemu.pid")" 2>/dev/null || true
    # A cell with no bootloader is supposed to stop here: the disk is written
    # and nothing claims to boot it.  That is the assertion, not a timeout.
    if [ "$MODE" = none ]; then
      echo "boot OK ($FS/$FW-none): no bootloader, and the disk does not start"
      exit 0
    fi
    echo "TIMEOUT waiting for the login prompt"; exit 1; }
  sleep 10
done
kill "$(cat "$B/qemu.pid")" 2>/dev/null || true
if [ "$MODE" = none ]; then
  echo "boot FAILED ($FS/$FW-none): a system with no bootloader booted anyway"
  exit 1
fi
echo "boot OK ($FS/$FW): the installed system reached its login prompt"
# Stop the daemons the cell started and release the matrix lock.  The trap is
# cleared first so the same cleanup does not run twice.
[ -n "${CACHE:-}" ] && sh "$ROOT/scripts/rig/publish-up.sh" stop "$B" 2>/dev/null || true
[ -n "${PROXY:-}" ] && sh "$ROOT/scripts/rig/proxy-up.sh" stop "$B" 2>/dev/null || true
trap - EXIT
