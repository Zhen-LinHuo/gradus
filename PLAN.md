# Plan — Secure Boot

Status: **paused, waiting on upstream.** Nothing here is scheduled; this file
records where the analysis stopped so it does not have to be re-derived.

## The question

A machine with Secure Boot enabled will not load an unsigned bootloader. Today
Guix has no signing support, so two things fail on such a machine: this
medium does not boot, and a system installed from it does not boot. The
installer's own answer today is "turn Secure Boot off", which is not support.

## Where the work actually sits

Three layers, with different convergence. Only the third is blocking.

### 1. Tools — *not* in upstream master, and copyable

`pesign`, `ukify`, `systemd-stub` do not exist in Guix master
(`gnu/packages/efi.scm` carries none of them). They exist only in the patch
stream (bug#68524), which adds them as plain packages. Packaging is
self-contained and carries no interface risk, so a channel can carry it and
drop it when upstream merges. `sbsigntools` (0.9.5), `efibootmgr` and `efivar`
*are* already packaged.

### 2. The approach — converged across the ecosystem

Sign one EFI binary per generation and let the firmware verify it: UKI (kernel
+ initrd + command line + systemd-stub) signed with a machine-owner key. This
is what systemd ships, what NixOS's lanzaboote does, and where every Guix patch
stream lands. Adopting the *approach* is safe; it is not what is contested.

### 3. The wiring — contested, and in Guix core

How a generation's boot artefacts are described and executed. Three
incompatible proposals are open: bug#68524 (UKI bootloader), bug#72457
(bootloader subsystem rewrite, changes the schema), and the 2025 systemd-boot
RFC. The reviewer's word on the current schema: unified kernel images "cannot
be well described" by it.

Two things make this layer ours-to-wait rather than ours-to-build:

- The patches touch `gnu/system.scm`, which is Guix core. A channel can add
  modules; it cannot overwrite core. Carrying this layer means forking Guix —
  and the ISO build trusts the official substitute servers, so a fork is not a
  practical branch.
- **Reconfigure is upstream's, not ours.** The installer signs once;
  `guix system reconfigure` rebuilds the system and must re-sign and re-register
  boot entries. Signing therefore has to live in Guix's bootloader installer,
  and it has to survive `guix system rollback`, which does not run the
  installer at all — the 2025 RFC exists precisely to fix that.

## Failure modes on today's release

| Firmware state | What happens | Installer sees it? |
|:--|:--|:--|
| Secure Boot on, keys enforced (an OEM default) | the medium does not boot; nothing is installed | no |
| Secure Boot on, no keys enrolled (setup mode; OVMF behaves this way) | the medium boots and the install completes | yes — and refusing here would be wrong |
| installed with Secure Boot off, re-enabled later (Windows dual boot) | the system stops booting; turning it off again recovers | no |

No firmware is touched, so nothing is bricked; the worst case is an unbootable
system, recoverable from the medium. But the first row means the operator meets
a firmware error with no explanation from us, and the installer cannot supply
one — it never runs. The only place that failure can be explained is the
download page and this document.

## What can be done without upstream (a future v0.7)

1. Package `pesign`, `ukify`, `systemd-stub` in the channel.
2. Design the key story: keys generated at install, stored outside the store
   (the store is world-readable), the way the TLS-certificate bundle already
   goes to `/etc/gradus`.
3. A proof-of-concept in the install rig: OVMF with test keys, the kernel
   signed with `sbsigntools`, registered with `efibootmgr`, booted with Secure
   Boot enforced. The kernel already carries the EFI stub (verified: "32-bit
   and 64-bit EFI handoff entry point" in the bzImage), so this needs no
   upstream code and answers whether the minimal route works at all.
4. This file and the download page say plainly that Secure Boot must be
   disabled, and why.

What waits on upstream: the contract key, the renderer, and the signing flow —
none of which should be written against an interface three proposals are
contesting.

## A physical constraint the POC settles

Booting via the kernel's EFI stub puts the kernel and the initrd on the ESP —
the firmware can only read what it can mount. The contract's `esp-size` offers
512/1024/2048 MiB; a kernel plus an initrd is of the order of a hundred
megabytes per generation, so "how many generations stay" becomes a contract
decision the POC can size, not guess.

## Sources

- FSF, *Secure Boot vs Restricted Boot*: <https://www.fsf.org/campaigns/campaigns/secure-boot-vs-restricted-boot/about>
- FSF, recommendations for distributions considering Secure Boot (2012):
  <https://www.fsf.org/campaigns/secure-boot-vs-restricted-boot/whitepaper-web>
- guix-devel, *Re: secure boot* (2022): <https://lists.libreplanet.org/archive/html/guix-devel/2022-08/msg00160.html>
- guix-devel, *RFC systemd-boot bootloader* (2025): <https://lists.libreplanet.org/archive/html/guix-devel/2025-08/msg00024.html>
- guix-patches, bug#68524, root encryption and secure boot: <https://lists.libreplanet.org/archive/html/guix-patches/2024-09/msg01672.html>
- FSF, GNU Boot: <https://www.fsf.org/news/2026-gnu-boot-joins-fsf-fiscal-sponsorship-program>
