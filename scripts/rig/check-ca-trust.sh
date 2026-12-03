#!/bin/sh
# Is the certificate the answers supplied actually trusted by the installed
# system, after the install and without the operator exporting anything?
#
#   check-ca-trust.sh DISK.qcow2 CA.pem [ROOT-OFFSET-MiB]
#
# Three things have to hold, and each is readable straight off the image:
# the bundle carries the operator's certificate, the declaration points the
# daemon's environment at that bundle, and the file is inside the target.  No
# mount is needed, which is what makes this runnable on a build host without
# root: ext4 is read through debugfs.
set -eu
DISK=${1:?usage: check-ca-trust.sh DISK CA.pem [OFFSET-MiB]}
CA=${2:?usage: check-ca-trust.sh DISK CA.pem [OFFSET-MiB]}
OFFSET=${3:-2}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

qemu-img convert -O raw "$DISK" "$WORK/disk.raw"
dd if="$WORK/disk.raw" of="$WORK/root.img" bs=1M skip="$OFFSET" conv=sparse status=none

GU="guix shell -q e2fsprogs --"

# The bundle is the system's certificates with the operator's appended: the
# question is whether the operator's is one of them, so the two are compared
# as certificates, not as text.
$GU debugfs -R "dump /etc/gradus/ca-certificates.crt $WORK/bundle.crt" \
    "$WORK/root.img" >/dev/null 2>&1
[ -s "$WORK/bundle.crt" ] || { echo "FAIL: no bundle in the target"; exit 1; }

want=$(openssl x509 -in "$CA" -noout -fingerprint -sha256 | cut -d= -f2)
found=no
# The bundle holds many certificates; each is split out and compared.
csplit -s -z -f "$WORK/cert-" -b "%03d.pem" "$WORK/bundle.crt" \
    '/-----BEGIN CERTIFICATE-----/' '{*}' 2>/dev/null || true
for cert in "$WORK"/cert-*.pem; do
  [ -s "$cert" ] || continue
  have=$(openssl x509 -in "$cert" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2 || true)
  [ "$have" = "$want" ] && found=yes
done
[ "$found" = yes ] || { echo "FAIL: the operator's certificate is not in the bundle"; exit 1; }
echo "PASS: the operator's certificate is in the target's bundle"

$GU debugfs -R "dump /etc/config.scm $WORK/config.scm" "$WORK/root.img" >/dev/null 2>&1
for needle in SSL_CERT_FILE GIT_SSL_CAINFO CURL_CA_BUNDLE; do
  grep -q "$needle=/etc/gradus/ca-certificates.crt" "$WORK/config.scm" \
    || { echo "FAIL: $needle is not pointed at the bundle"; exit 1; }
done
echo "PASS: the declaration points the daemon at that bundle"
