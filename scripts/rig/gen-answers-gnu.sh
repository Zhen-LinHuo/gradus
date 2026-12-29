#!/bin/sh
# Emit an answer file whose only unusual decision is where /gnu comes from.
#
#   gen-answers-gnu.sh FS FW
#
# GNUBACKING picks which of the three layouts this cell proves
# (docs/testing.md, the coverage matrix):
#
#   partition  (default) a second disk is partitioned and formatted, and its
#                       partition is mounted at /gnu
#   volume            an existing file system is adopted at /gnu -- written
#                       before the install, mounted, never prepared.  The cell
#                       must run with ADOPT=1 so vm-install.sh creates that
#                       file system with the DATA label the answers name.
#   directory         the store sits in the gnu/ subdirectory of a partition
#                       that also holds other data.  The partition is mounted
#                       at /data and carries the gnu-directory mark; the two
#                       file systems that bind it over /gnu are derived, not
#                       written here.
#
# The third layout -- /gnu on the system disk -- is every plain cell: there is
# nothing to declare, and the store is simply part of root.
#
# One variable, one cell: the root disk is the ordinary simple/ext4 target and
# the second disk carries nothing but /gnu, so a failure names the layout
# rather than a tangle of other settings.
set -eu
FS=${1:-ext4}
FW=${2:-bios}
GNUBACKING=${GNUBACKING:-partition}

case $FS in ext4|btrfs|xfs) ;; *) echo "unknown FS: $FS" >&2; exit 2 ;; esac
case $FW in
  bios) BL=grub-bios ;;
  uefi) BL=grub-efi ;;
  *) echo "unknown FW: $FW" >&2; exit 2 ;;
esac
case $GNUBACKING in
  partition) SECOND=';; The decision under test: /gnu on its own partition of a
          ;; second disk.  btrfs with a compression option, because the mount
          ;; options have to survive the round trip as well.
          (mounts ((device . "/dev/vdb") (erase . #t) (table-type . gpt)
                   (partitions ((mount-point . "/gnu") (size . 0)
                                (filesystem . "btrfs")
                                (options . "compress=zstd:3,noatime")))))' ;;
  volume)    SECOND=';; The decision under test: the store sits on a data
          ;; volume that existed before this install.  It is adopted by
          ;; label and mounted at /gnu; nothing here formats it, which is
          ;; what the cell checks afterwards.
          (data-volumes ((device . "label:DATA") (mount-point . "/gnu")
                         (type . "ext4")))' ;;
  directory) SECOND=';; The decision under test: a second disk holds data at
          ;; /data and its gnu/ directory is the system store.  The mark is
          ;; the whole of what the operator writes; the volume mounted at
          ;; /data, the same device mounted at /gnu and the bind of gnu/ over
          ;; /gnu are derived in that order.
          (mounts ((device . "/dev/vdb") (erase . #t) (table-type . gpt)
                   (partitions ((mount-point . "/data") (size . 0)
                                (filesystem . "btrfs")
                                (gnu-directory . #t)))))' ;;
  *) echo "unknown GNUBACKING: $GNUBACKING" >&2; exit 2 ;;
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
          $SECOND)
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
