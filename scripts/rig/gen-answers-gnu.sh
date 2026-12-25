#!/bin/sh
# Emit an answer file whose only unusual decision is a separate /gnu
# partition on a second disk (docs/contract.md, storage.mounts).
#
#   gen-answers-gnu.sh FS FW
#
# One variable, one cell: the root disk is the ordinary simple/ext4 target and
# the second disk carries nothing but /gnu, so a failure names the layout
# rather than a tangle of other settings.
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
 (host-name . "gradus-$FS-gnu")
 (timezone . "UTC")
 (locale . "en_US.utf8")
 (keyboard . "us")
 (root-password . "$HASH")
 ;; Substitutes: the guest's daemon fetches the target closure itself, and the
 ;; official endpoints alone stall mid-download — ci.guix.gnu.org answers 502
 ;; on some requests while bordeaux 404s the narinfo for the same store path.
 ;; The matrix's own generator already names this mirror first (see
 ;; gen-answers.sh), and it answers a narinfo in 77 ms against ci's 264 ms; the
 ;; official pair stay behind it for whatever the mirror lacks.  The selection
 ;; replaces the daemon's defaults rather than appending, so all three are
 ;; named explicitly.
 (source
  (substitute-services
   ((name . "sjtu")  (url . "https://mirror.sjtu.edu.cn/guix")          (kind . mirror))
   ((name . "ci")    (url . "https://ci.guix.gnu.org")                  (kind . official))
   ((name . "bordeaux") (url . "https://bordeaux.guix.gnu.org")         (kind . official))))
 (storage (mode . simple) (disk . "/dev/vda")
          (table-type . gpt)
          (filesystem . "$FS")
          (options . "noatime")
          (esp-size . 1024) (swap-size . 0) (root-size . 0)
          ;; The decision under test: /gnu on its own partition of a second
          ;; disk.  btrfs with a compression option, because the mount
          ;; options have to survive the round trip as well.
          (mounts ((device . "/dev/vdb") (erase . #t) (table-type . gpt)
                   (partitions ((mount-point . "/gnu") (size . 0)
                                (filesystem . "btrfs")
                                (options . "compress=zstd:3,noatime"))))))
 (boot (bootloader . $BL) (timeout . 5)
       (terminal-outputs console serial)
       (serial-unit . 0)
       (serial-speed . 115200)
       ;; Without this the kernel's own output goes to VGA and the serial
       ;; transcript stops at the GRUB menu, which reads exactly like a
       ;; machine that will not boot.  The other answer generators carry it.
       (extra-kernel-arguments "console=ttyS0,115200"))
 (users ((name . "alice") (group . "users") (groups . ("wheel")))
        ))
EOF
