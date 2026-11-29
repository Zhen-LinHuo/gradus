#!/bin/sh
# Read the evidence for T11-T14 back off an installed disk image.
#
#   inspect-disk.sh <disk.qcow2> <mount-point>
#
# The rig's assertions come from the serial transcript; this reads what the
# installation actually left behind.  A qcow2 cannot be attached to a loop
# device directly (the loop exposes the file's own bytes, not the guest's), so
# the image is converted to a sparse raw file first.
set -eu
IMG=${1:?usage: inspect-disk.sh disk.qcow2 mount-point}
MNT=${2:?usage: inspect-disk.sh disk.qcow2 mount-point}

RAW="${IMG%.qcow2}.raw"
qemu-img convert -O raw "$IMG" "$RAW"
mkdir -p "$MNT"
losetup -fP --show "$RAW" >/tmp/inspect-loop
LOOP=$(cat /tmp/inspect-loop)
cleanup() { umount -R "$MNT" 2>/dev/null || true; losetup -d "$LOOP" 2>/dev/null || true; }
trap cleanup EXIT

# The root partition is the last one; the first is the ESP.
ROOTPART=$(ls "${LOOP}"p* | tail -1)
mount "$ROOTPART" "$MNT"

echo "== declaration =="
for needle in static-networking name-servers ntp-service-type prohibit-password \
              authorized-keys compress=zstd noatime SSL_CERT_FILE; do
  if grep -q "$needle" "$MNT/etc/config.scm" 2>/dev/null; then
    echo "  yes  $needle"
  else
    echo "  NO   $needle"
  fi
done

echo "== files and scripts =="
[ -f "$MNT/etc/gradus-marker.txt" ] \
  && echo "  yes  /etc/gradus-marker.txt ($(cat "$MNT/etc/gradus-marker.txt" 2>/dev/null | tr -d '\n'))" \
  || echo "  NO   /etc/gradus-marker.txt"
[ -f "$MNT/etc/gradus-post-marker" ] \
  && echo "  yes  /etc/gradus-post-marker (post-install ran)" \
  || echo "  NO   /etc/gradus-post-marker"

echo "== trust =="
if grep -q "gradus-test-ca" "$MNT/etc/ssl/certs/ca-certificates.crt" 2>/dev/null \
   || grep -rq "gradus-test-ca" "$MNT/etc/gradus/" 2>/dev/null; then
  echo "  yes  the operator's certificate is in the target's trust"
else
  echo "  NO   the operator's certificate is missing from the target"
fi

echo "== provenance =="
ls "$MNT/etc/gradus/" 2>/dev/null | sed 's/^/  /'
