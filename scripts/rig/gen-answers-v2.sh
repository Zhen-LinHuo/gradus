#!/bin/sh
# Emit a schema version 2 answer file for the install matrix on stdout.
#
#   gen-answers-v2.sh FS FW     (FS: ext4 — FW: bios)
#
# The v1 generator isolates one variable (the file system) at a time.  This
# one isolates nothing: it exercises every key schema 2 added, so that the
# acceptance evidence for T11-T14 comes out of one install instead of four.
# Nothing here is a credential worth keeping.
set -eu
FS=${1:-ext4}
FW=${2:-bios}

case $FS in ext4|btrfs|xfs) ;; *) echo "unknown FS: $FS" >&2; exit 2 ;; esac
case $FW in
  bios) BL=grub-bios ;;
  uefi) BL=grub-efi ;;
  *) echo "unknown FW: $FW" >&2; exit 2 ;;
esac

HASH='$6$gradus$E.OUWKQUGOUbSw62UztnrDUN6cT1f.bpKcGxEbsc0S5GpSVvJQjCQ3TddUtPSXwjHVXODHhe42/v.39bflx47.'

cat <<EOF
((schema-version . 2)
 (profile . "headless")
 (host-name . "gradus-$FS-v2")
 (timezone . "UTC")
 (locale . "en_US.utf8")
 (storage (mode . simple) (disk . "/dev/vda")
          (table-type . gpt)
          (filesystem . "$FS")
          (options . "noatime")
          (esp-size . 1024) (swap-size . 0) (root-size . 0)
          (mounts ((device . "/dev/vdb") (erase . #t)
                   (partitions ((mount-point . "/gnu") (size . 0)
                                (filesystem . "btrfs")
                                (options . "compress=zstd,noatime"))))))
 (source (substitute-services
                       ((url . "https://mirror.sjtu.edu.cn/guix") (kind . mirror))
                       ((url . "https://ci.guix.gnu.org") (kind . official)))
         (tls-certificates . ("/repo/ca.pem")))
 (boot (bootloader . $BL) (timeout . 5)
       (terminal-outputs console serial)
       (serial-unit . 0)
       (serial-speed . 115200)
       (extra-kernel-arguments "console=ttyS0,115200"))
 (network (management . static) (interface . "enp1s0")
          (address . "192.168.1.50/24") (gateway . "192.168.1.1")
          (name-servers . ("192.168.1.1")))
 (ntp (policy . daemon) (servers . ("192.168.1.1")))
 (users ((name . "tester") (group . "users") (password . "$HASH")))
 (root-password . "$HASH")
 (root-ssh . key-only)
 (root-ssh-keys . ("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRQ5qo7QqONl9NTwcIQD6Pm0xZMTtmgdPdtWVVarZBT tester@gradus-vm"))
 (files ((source . "/repo/marker.txt")
         (destination . "/etc/gradus-marker.txt")
         (owner . "root:root") (mode . "0644")))
 (scripts (pre-install . "/repo/pre.sh")
          (post-install . "/repo/post.sh")))
EOF
