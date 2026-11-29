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
# noatime is a mount flag now, so it appears as `no-atime' rather than as a
# file system option; everything else is searched as written.
for needle in static-networking name-servers ntp-service-type prohibit-password \
              authorized-keys compress=zstd no-atime SSL_CERT_FILE; do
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
BUNDLE="$MNT/etc/gradus/ca-certificates.crt"
if [ -f "$BUNDLE" ]; then
  # The bundle is the system's certificates with the operator's appended, so
  # more than one block is what distinguishes it from an untouched system
  # bundle, and the subject line names the certificate that was added.
  # A PEM is base64 of DER, so the subject is not searchable as text, and
  # `x509' reads only the first certificate.  The whole bundle has to be
  # decoded before the question can be answered.
  BLOCKS=$(grep -c -- "-----BEGIN CERTIFICATE-----" "$BUNDLE" 2>/dev/null || echo 0)
  SUBJECTS=$(openssl crl2pkcs7 -nocrl -certfile "$BUNDLE" 2>/dev/null \
             | openssl pkcs7 -print_certs -noout 2>/dev/null)
  case "$SUBJECTS" in
    *gradus-test-ca*) echo "  yes  the operator's certificate is in the target's trust ($BLOCKS blocks)" ;;
    *) echo "  NO   bundle has $BLOCKS blocks and no operator certificate" ;;
  esac
else
  echo "  NO   $BUNDLE does not exist"
fi

echo "== provenance =="
ls "$MNT/etc/gradus/" 2>/dev/null | sed 's/^/  /'
