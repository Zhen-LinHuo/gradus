#!/bin/sh
# Emit an answer file for one cell of the install matrix on stdout.
#
#   gen-answers.sh FS FW   (FS: ext4|btrfs|xfs — FW: bios|uefi)
#
# MODE selects the storage shape, so one generator covers the matrix instead of
# one script per row:
#
#   simple  (default)  the root file system is the whole remaining disk
#   lvm                one volume group, root in a logical volume
#   luks               LUKS1 root, no swap (a plaintext swap partition would
#                      sit outside the container), passphrase in the answers
#   none               no bootloader installed; the disk is still partitioned
#
# The user and root share the test password; nothing here is a credential
# worth keeping.
set -eu
FS=${1:?usage: gen-answers.sh FS FW}
FW=${2:?usage: gen-answers.sh FS FW}
MODE=${MODE:-simple}
# The partition table is an axis of its own: BIOS reads both, and a UEFI
# firmware is only obliged to read GPT (some read MBR too, which is why the rig
# measures it rather than assuming).
TABLE=${TABLE:-gpt}

case $FS in ext4|btrfs|xfs) ;; *) echo "unknown FS: $FS" >&2; exit 2 ;; esac
case $MODE in simple|lvm|luks|none|adopt) ;; *) echo "unknown MODE: $MODE" >&2; exit 2 ;; esac
case $TABLE in gpt|msdos) ;; *) echo "unknown TABLE: $TABLE" >&2; exit 2 ;; esac
case $FW in
  bios) BL=grub-bios ;;
  uefi) BL=grub-efi ;;
  *) echo "unknown FW: $FW" >&2; exit 2 ;;
esac
# MODE=none is about the bootloader, not the firmware: the disk is prepared
# and the system is written, and the cell asserts that nothing claims to boot
# it.
[ "$MODE" = none ] && BL=none

case $MODE in
  simple) LAYOUT='simple' ;;
  lvm)    LAYOUT='lvm' ;;
  luks)   LAYOUT='simple' ;;
  none)   LAYOUT='simple' ;;
  adopt)  LAYOUT='simple' ;;
esac

HASH='$6$gradus$E.OUWKQUGOUbSw62UztnrDUN6cT1f.bpKcGxEbsc0S5GpSVvJQjCQ3TddUtPSXwjHVXODHhe42/v.39bflx47.'
# Letters only: the rig types it through the monitor as keycodes.
PASSPHRASE=${PASSPHRASE:-graduspass}

case $MODE in
  luks) ENC="(encryption (mode . luks) (name . \"cryptroot\") (passphrase . \"$PASSPHRASE\"))" ;;
  *)    ENC="" ;;
esac

# `table-type' arrived with schema 2, so a cell that names one declares it.
if [ "$TABLE" = gpt ] && [ -z "${CACHE:-}" ]; then SCHEMA=1; else SCHEMA=2; fi

# One source or another: a cell that tests the cache fetches from it alone, so
# a success cannot have come from somewhere else.
if [ "${CACHE:-}" = fleet ]; then
  # A cache the fleet already runs, first in the list: the public mirrors stay
  # behind it so the rest of the system still installs, and whether the private
  # cache served anything is read from the client's own transcript.
  SOURCE='(substitute-services
                       ((url . "https://cache01.wrt.astra-lab.org:10443/guix") (kind . builder) (key . "/repo/cache.pub"))
                       ((url . "https://mirror.sjtu.edu.cn/guix") (kind . mirror))
                       ((url . "https://ci.guix.gnu.org") (kind . official))))'
elif [ -n "${CACHE:-}" ]; then
  SOURCE='(substitute-services
                       ((url . "https://10.0.2.2:8443") (kind . builder) (key . "/repo/cache.pub"))
                       ((url . "https://mirror.sjtu.edu.cn/guix") (kind . mirror))
                       ((url . "https://ci.guix.gnu.org") (kind . official)))
         (tls-certificates . ("/repo/ca.pem")))'
else
  SOURCE='(substitute-services
                       ((url . "https://mirror.sjtu.edu.cn/guix") (kind . mirror))
                       ((url . "https://ci.guix.gnu.org") (kind . official))))'
fi

cat <<EOF
((schema-version . $SCHEMA)
 (profile . "headless")
 (host-name . "gradus-$FS")
 (timezone . "UTC")
 (locale . "en_US.utf8")
 (storage (mode . $LAYOUT) (disk . "/dev/vda")$(if [ "$TABLE" = gpt ]; then printf ''; else printf ' (table-type . %s)' "$TABLE"; fi)
          (esp-size . 1024) (swap-size . 0) (root-size . 0)
          (filesystem . "$FS")
          $ENC
          $(case $MODE in
              lvm) printf '(volume-group . "vg0") (volumes ((name . "root") (type . "%s")))' "$FS" ;;
              *)   printf '' ;;
            esac)$(if [ "$MODE" = adopt ]; then
                     printf '\n          (data-volumes ((device . "label:DATA") (mount-point . "/data") (type . "ext4")))'
                   fi))
$(if [ -n "${PROXY:-}" ]; then
    printf ' (proxy (http . "http://10.0.2.2:3128") (https . "http://10.0.2.2:3128"))\n'
  fi)
 (source $SOURCE
 (boot (bootloader . $BL) (timeout . 5)
       ;; The matrix asserts the login prompt on the serial console, so the
       ;; installed system has to be told to print there: GRUB's menu, the
       ;; kernel, and the getty all follow from these three fields.
       (terminal-outputs console serial)
       (serial-unit . 0)
       (serial-speed . 115200)
       (extra-kernel-arguments "console=ttyS0,115200"))
 (network (management . dhcp))
$(if [ -n "${CACHE:-}" ]; then
    printf ' (software (extra-packages . ("hello")))\n'
  fi)
 (users ((name . "tester") (group . "users") (password . "$HASH")))
 (root-password . "$HASH"))
EOF
