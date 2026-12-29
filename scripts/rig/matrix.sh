#!/bin/sh
# Run the release coverage matrix, one cell at a time.
#
#   scripts/rig/matrix.sh [CELL...]
#
# Each cell is one install plus one boot, asserted from the serial transcript
# the rig keeps beside its VM artifacts.  Cells run one at a time because the
# rig owns the host's qemu and the port forward; a summary is appended to
# .build/matrix/summary.txt, and a cell that already has a PASS there is
# skipped, so an interrupted run resumes where it stopped (FORCE=1 reruns).
#
# Firmware and storage are the axes that break installers (docs/testing.md,
# "Coverage matrix"); they are the cells listed here.
#
# Run this with the HOST's guix on PATH: `guix shell -q make python qemu
# util-linux openssl -- sh scripts/rig/matrix.sh ...`, with `guix` left out of
# the outer shell.  `make iso` builds the medium with whatever `guix` it finds,
# and a guix package from an outer shell resolves the live system's own guix
# to an older revision whose cryptsetup-static will not link -- a failure that
# shows up only in luks-bios, in the install phase, as a builder error.
# `openssl` is for gen-v2-fixture.sh, which makes a real certificate for the
# schema-2 cell; without it that cell exits 127 before it writes anything.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
OUT="$ROOT/.build/matrix"
SUMMARY="$OUT/summary.txt"
mkdir -p "$OUT"
FORCE=${FORCE:-0}

# The UEFI cells need the firmware images; the package's file names differ from
# what vm-install.sh assumes, so both are passed explicitly.
ovmf() {
  p=$(guix build ovmf-x86-64 2>/dev/null | tail -1)
  [ -n "$p" ] || { echo "no ovmf-x86-64" >&2; exit 1; }
  printf '%s %s' "$p/share/firmware/ovmf_code_x64.bin" \
                 "$p/share/firmware/ovmf_vars_x64.bin"
}

# `@ROOT@' is replaced with $ROOT after the list is read: the list is a
# single-quoted here-document, so a "$ROOT" written inside it stays literal and
# reaches `env' as a path under / — the v2 cell then failed with exit 127 (no
# such file) before it started.
CELLS='
ext4-bios|SMP=8|ext4|bios
ext4-uefi|SMP=8|ext4|uefi
btrfs-bios|SMP=8|btrfs|bios
btrfs-uefi|SMP=8|btrfs|uefi
xfs-bios|SMP=8|xfs|bios
xfs-uefi|SMP=8|xfs|uefi
lvm-bios|SMP=8 MODE=lvm|ext4|bios
luks-bios|SMP=8 MODE=luks PASSPHRASE=graduspass|ext4|bios
none-bios|SMP=8 MODE=none|ext4|bios
ext4-bios-msdos|SMP=8 TABLE=msdos|ext4|bios
adopt-bios|SMP=8 MODE=adopt ADOPT=1|ext4|bios
proxy-bios|SMP=8 PROXY=1|ext4|bios
cache-bios|SMP=8 CACHE=1|ext4|bios
# UEFI with an msdos table is deliberately unsupported: the firmware finds its
# loader through a GPT entry, so answers.scm refuses the combination and the
# unit test covers it.  BIOS is the side that may use either table.
v2-bios|SMP=8 GEN=@ROOT@/scripts/rig/gen-answers-v2.sh FIXTURE=@ROOT@/scripts/rig/gen-v2-fixture.sh DISK2=6G|ext4|bios
# The layouts the store can sit on (docs/testing.md, Coverage matrix).  Every
# plain cell above is the first: /gnu is part of root and nothing is declared.
# These three are the others, one variable each -- where /gnu comes from, with
# the root disk left ordinary: its own partition, an adopted volume, and the
# gnu/ directory of a partition that also holds other data.
gnu-bios|SMP=8 GEN=@ROOT@/scripts/rig/gen-answers-gnu.sh DISK2=6G|ext4|bios
gnuvol-bios|SMP=8 GEN=@ROOT@/scripts/rig/gen-answers-gnu.sh GNUBACKING=volume ADOPT=1|ext4|bios
gnudir-bios|SMP=8 GEN=@ROOT@/scripts/rig/gen-answers-gnu.sh GNUBACKING=directory DISK2=6G|ext4|bios
'
CELLS=$(printf '%s\n' "$CELLS" | sed "s|@ROOT@|$ROOT|g")

passed() {
  [ -f "$SUMMARY" ] && grep -q "^$1 PASS" "$SUMMARY"
}

printf '%s\n' "$CELLS" | while IFS='|' read -r name envv fs fw; do
  [ -z "$name" ] && continue
  if [ "$FORCE" != 1 ] && passed "$name"; then
    echo "$name already PASS; skipping (FORCE=1 to rerun)"
    continue
  fi
  if [ $# -gt 0 ]; then
    case " $* " in *" $name "*) : ;; *) continue ;; esac
  fi

  log="$OUT/$name.log"
  echo "=== $name  $(date -Is) ==="
  started=$(date +%s)
  set +e
  if [ "$fw" = uefi ]; then
    images=$(ovmf)
    OVMF=${images% *} OVMF_VARS=${images#* } \
      env CELL="$name" $envv sh "$ROOT/scripts/rig/vm-install.sh" "$fs" "$fw" > "$log" 2>&1
  else
    env CELL="$name" $envv sh "$ROOT/scripts/rig/vm-install.sh" "$fs" "$fw" > "$log" 2>&1
  fi
  status=$?
  set -e
  took=$(( $(date +%s) - started ))
  if [ $status -eq 0 ]; then
    printf '%-12s PASS  %4dm%02ds  %s\n' "$name" $((took/60)) $((took%60)) "$(date -Is)" >> "$SUMMARY"
    echo "$name PASS (${took}s)"
  elif [ $status -eq 75 ]; then
    # 75 = the rig found the matrix lock held and skipped the cell.  Not a
    # pass (it never ran) and not a failure (nothing was wrong with it); the
    # summary must say so or a skipped cell reads as a green one.
    printf '%-12s SKIP  %4dm%02ds  %s  (matrix lock held)\n' "$name" $((took/60)) $((took%60)) "$(date -Is)" >> "$SUMMARY"
    echo "$name SKIP (${took}s)"
  else
    printf '%-12s FAIL  %4dm%02ds  %s  see %s.log\n' "$name" $((took/60)) $((took%60)) "$(date -Is)" "$name" >> "$SUMMARY"
    echo "$name FAIL (${took}s)"
  fi
done
