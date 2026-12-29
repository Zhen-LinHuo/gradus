# Acceptance tests

A release is not a release until every test below passes on the release
candidate. Tests are listed in the order they should be run: the cheap ones
catch the embarrassing failures.

## T1 — Stranger test

**Question:** can someone who has never heard of this project install a normal
desktop system with it?

T1 is performed against a **release medium**, not against a development image:
a stranger installing from an ISO built for the release is the question this
test asks, and a medium that assumes the operator's network, presets or notes
would answer a different one.

The shape of that medium is a release decision still open — a DVD that installs
without a network, a smaller medium that installs online, or two media — and
this procedure is written against whichever one the release ships. Until that
decision is taken, T1-i is not scheduled; T1-u stands as the gate it always
was.

T1 depends on the interactive pages and cannot be fully performed until the
milestone that ships them. It is therefore staged:

- **T1-u (from v0.1):** an operator who has read only this repository's README
  and `docs/contract.md` installs a system unattended from a configuration they
  wrote themselves, using `--config`, and finds the installed declaration where
  the contract says it is. No private identifiers anywhere in the output.
- **T1-i (from the pages milestone):** the full stranger walk-through of the
  interactive installer, as described below.

Procedure (T1-i): a person who has not read the source boots the image,
installs a desktop configuration with a wired network and one user, and logs
in.

Pass criteria:

- the installation completes without a shell;
- the login session starts and the network works;
- no page, message or artefact mentions a site, a fleet, a vendor or a proper
  noun outside standard system vocabulary.

This test is also a grep: the installer's user-facing strings and documentation
must contain no private identifiers.

## T2 — Unattended test

**Question:** does an answer file produce exactly the system it declares?

Procedure: `gradus --answers answers.scm --target DEV --erase`,
with no terminal attached.

Pass criteria:

- exit status 0, no prompt, no hang;
- `--dry-run` prints the plan it would carry out, and two runs with the same
  answers print the same plan; `/etc/config.scm` is the declaration the run
  reported rendering, and the declaration is not regenerated afterwards;
- `/etc/gradus/provenance.scm` records installer version, contract
  version and Guix revision;
- a second run with the same inputs produces the same declaration.

## T3 — Weaning test

**Question:** is the installer generic, or does it secretly depend on a
particular configuration repository?

Procedure: install from a configuration written by hand for the test, with the
preset directory removed from the image.

Pass criteria: installation succeeds. If it does not, the installer has grown a
dependency on a preset and the dependency is the bug.

## T4 — Preservation test

**Question:** can a machine be reinstalled without destroying its data?

Procedure: install with a second disk carrying an existing file system declared
as a data volume with `erase? = #f`; reinstall the system disk.

Pass criteria:

- the data volume's contents are unchanged (compare checksums before and after);
- the installer never writes to it;
- a device carrying a file system is refused as a system disk unless `--erase`
  is given.

## T5 — Refusal test

**Question:** does it stop instead of guessing?

Cases that must fail with the documented exit status and a readable message:

| Case | Expected |
|:--|:--|
| `--target` points at a mounted device | 3 |
| `--target` is the live medium | 3 |
| configuration references a label absent from the target | 2 |
| unknown key in the answer file | 2 |
| `--erase` without `--target` | 1 |
| UEFI bootloader declared, no ESP among the file systems | 2 |
| mount point that is not an absolute path | 2 |
| mount point that shadows a parent of another declared mount point | 2 |
| unknown file system name in `root-filesystem` or a mount point | 2 |
| `encryption` with `mode . lvm` | 2 |
| `encryption` with a non-zero `swap-size` | 2 |
| `storage.mounts` entry with no `erase` for a disk that carries a file system | 3 |

## T6 — Proxy test

**Question:** can an installation complete on a network with no direct egress,
and does the installed system keep using the proxy?

**Where it must run.** In the Guix System live environment, not on a foreign
distribution.  Applying the proxy to substitutes means restarting the Guix
daemon, and the installer does that through Shepherd (`herd`), which only exists
on Guix System.  A host running Guix on top of another distribution cannot
exercise this path; the VM runbook in `tests/vm/` is the place for it.

**Status:** not yet run end to end.  The proxy environment itself reaches the
Guix daemon in a live system; completing the installation inside the test VM is
blocked by the rig, not by the installer.

**Rig notes.** Three things cost time and should be settled before a run:

- A serial console backed by a file gives the guest's login shell EOF, so the
  shell exits and typed input lands on the login prompt.  Use a pty and keep it
  open for the life of the VM.
- The VM must hold a DHCP lease before `hostfwd` to port 22 can work; a refused
  connection usually means no address, not a missing sshd.
- Before booting an image that is supposed to act on its own, confirm the
  service or special file is present in the *built system* — a declaration that
  builds is not proof that the activation ran.

Procedure: install with `http_proxy`/`https_proxy` set to a proxy that is the
only route out, and with a `no_proxy` entry covering the local substitute cache.
A logging CONNECT proxy is enough to prove the route: the installation must
appear in its log.

Pass criteria:

- channels and substitutes are fetched through the proxy;
- the local cache is contacted **directly** (its access log shows the
  installation, the proxy's log does not);
- after the first boot, `guix build` on the installed system still reaches the
  network without the operator exporting variables by hand;
- proxy credentials do not appear in the transcript or in
  `/etc/gradus/provenance.scm`.

## T7 — Self-hosted cache test

**Question:** does a substitute service on the local network work during the
installation and afterwards?

**Procedure (automated).** A `guix publish` is started with a certificate from
a CA of the test's own making and a builder key of its own; the answers name it
first as a `builder` with that key and that CA, and keep the public mirrors
behind it.  The target asks for `hello`, a package a test cache certainly
holds: substitutes are fetched for paths a system actually needs, so a cache
with nothing the target wants proves nothing.

**Pass criteria.**

- the installation takes a **nar** from the cache.  A narinfo request proves the
  cache was asked; only an accepted signature is followed by a nar download, so
  the nar count is the honest evidence, and it comes from the cache's own
  transcript rather than from the installer's claim;
- the private CA is trusted during the installation (no handshake failure) and
  is present in the installed system's bundle, with the declaration pointing the
  daemon at that bundle;
- the machine boots.

**Two things the rig learned the hard way.**  A cache whose closure does not
match the target's builds everything from source and looks like a slow install,
not a broken one — hence `hello`.  And a key authorised *after* the daemon is
restarted is a key the daemon never reads: authorisation precedes the restart.
Disabling external substitutes entirely is impractical for a whole system whose
closure a test cache does not hold; the mirror behind the cache is what keeps
the cell focused, and the nar count is what keeps it honest.

## T8 — No bootloader test

**Question:** is "do not install a bootloader" a real option rather than a
refusal?

Procedure: install onto a disk that already carries a bootloader, with
`bootloader = none`.

Pass criteria:

- the installation completes;
- the existing bootloader is byte-identical afterwards (compare the relevant
  partition or checksum);
- the review stage warned that the machine will not boot unaided;
- the resulting `/etc/config.scm` contains no `bootloader` field.

## T9 — Encrypted root boots

**Question:** after an encrypted install, does the machine actually come up?

An encrypted root has two failure modes that no unit test can see: GRUB only
learns the passphrase when the mapped device's source is a LUKS **UUID** (a
device path is dropped with a warning), and the bootloader only speaks on the
serial line when the terminals are configured. Either mistake produces a
machine that installs perfectly and then does not start.

Procedure: install unattended with `(encryption (mode . luks))` and
`swap-size 0` (a separate swap partition would sit in plaintext outside the
container), then boot the disk with no installation medium attached.

Pass criteria:

- GRUB asks for the passphrase on the machine's console.  It runs before the
  kernel exists, so the serial line cannot carry that prompt: GRUB draws it on
  the primary console, and the serial transcript begins when the kernel starts;
- the kernel starts and the root is mounted from `/dev/mapper/<name>`;
- the account created in the answers can log in;
- `/etc/gradus/provenance.scm` names `mode answers` and the Guix that built it.

Two consequences worth stating, because they are the whole difficulty of this
test: a machine with no local console cannot take the passphrase this way — give
it an unencrypted `/boot`, or accept that it will not boot unattended — and the
rig has to type into the console through the monitor, not into the serial line.

Expected output of the same run on BIOS with LUKS1 (the first line on the
console; from the kernel on, on the serial line):

```
Enter passphrase for hd0,gpt2 (a0a35a9e-…):
NAME          FSTYPE      LABEL TYPE
└─vda2        crypto_LUKS       part
  └─cryptroot                   crypt
findmnt -no SOURCE /   →  /dev/mapper/cryptroot
```

Two rig notes, learned the hard way: a passphrase written to the console in one
go is swallowed (type it a character at a time), and `cryptsetup
open --test-passphrase` against the disk is the quickest way to separate "wrong
passphrase" from "input not reaching GRUB".

## T10 — The console front-end installs, end to end

**Claim:** an operator who never opens a shell can install the system from the
console front-end, and the installed system boots and accepts its login.

The claim is a composition, and it is tested as one: the console front end owns
the pages and the answers they collect, and the install engine — the same
engine every other test exercises — owns everything after the plan.

**What the console half owes.**  Every page renders, accepts the operator's
keys, and the run ends by printing the plan it would carry out.  `make
walkthrough` asserts exactly that: it drives the real console wizard under a
pty, walks the pages in order, and fails if the plan is not printed.  It walks
three connections, because a page reached only under DHCP has not been walked
under anything else: the wired default, `--wireless` (WPA-PSK), and `--eap`
(the 802.1X form the wireless page opens under `wpa-eap`, whose identity,
anonymous identity and masked password it asserts on).  Where the host has no
wireless interface the two wireless walks say so and pass — that host cannot
test those pages, and a page that cannot be reached here is not a page this
machine can claim.  The last line captures the review page's pane in tmux and
asserts on it: the pty transcript is a byte stream, and two strings adjacent
in it are not adjacent on screen, so the summary-against-menu overlap is only
provable by looking at the screen.  Where there is no tmux it says so and
passes, on the same terms as the wireless walks.  The console's pages are
separate code from the web front end's, so this half is not implied by any
web test.

**What the engine half owes.**  A plan, once given, is carried out and the
machine starts: that is the whole coverage matrix (T2, T8, T9, T11–T14 and the
firmware/storage cells).

**When the full procedure is performed.**  A release repeats the complete
console install below when either half changes materially — a page's answers, or
the engine's handling of a plan it has been handed.  For a release that changes
neither, the two verified halves are the evidence, and the procedure below is
the manual reproduction kept for a machine that misbehaves.

**Full procedure, for when it is performed.**  The live medium is booted in a VM
with the wizard on the virtual console; the walkthrough below was driven with
`virsh send-key` (one keycode per call -- consecutive identical keys in a single
call are coalesced by the guest, which silently corrupted names). Defaults were
accepted everywhere except the account.

1. Language page: Enter.
2. Localisation, storage, software, boot, network: `c` accepts each form.
3. Storage: the plan screen is accepted; the filesystem was ext4 (btrfs was
   verified separately).
4. Users: name and passwords typed on the forms.
5. Review: Enter on install; the log shows the four stages and ends with
   `[4/4] installed; declaration kept at /mnt/target/etc/config.scm`.

**Evidence.** After ejecting the medium the VM boots from disk to
`gradus login:` (the host name comes from the answers), and `root` with the
password entered in step 4 reaches `root@gradus ~#`.

## T11 — Mount points and mount options land in the declaration

**Claim:** a second disk mounted at a preset, with mount options, produces the
file system the operator described — mounted, with those options, by UUID.

Procedure: install with a second disk carrying
`storage.mounts` → `(/gnu`, `btrfs`, `options "compress=zstd:3,noatime")`, plus
a third disk adopted at `/data` with `erase . #f`.

Pass criteria:

- `/etc/config.scm` declares `/gnu` with the options string exactly as given,
  addressed by UUID, and `/data` addressed by the adopted volume's UUID;
- `findmnt -no OPTIONS /gnu` on the installed system shows `compress=zstd:3`
  and `noatime`;
- the adopted disk's contents are unchanged (checksums before and after);
- the erased disk's previous file system is gone; the adopted one is not.

## T12 — Network, time and access settings reach the system

**Claim:** static addressing, DNS, the NTP policy and the root SSH policy are
settings of the installed system, not of the installation session.

Procedure: install with `management . static`, an address, a gateway, two name
servers, `ntp.policy . once`, and `root-ssh . key-only` with an authorised key.

Pass criteria:

- the installed system has the address, gateway and name servers given —
  `ip addr` and `resolv.conf` agree with the answers;
- no NTP service runs after the first boot (`herd status ntpd` reports it
  stopped or absent) because the policy was `once`;
- root cannot log in with a password over SSH; the authorised key can;
- `permit-root-login` in the installed declaration is `prohibit-password`.

## T13 — A private certificate authority is trusted twice

**Claim:** a certificate given on the source page is trusted while installing
and still trusted after the first boot.

Procedure: serve substitutes over HTTPS with a private CA; give the CA on the
source page; install with external substitutes disabled.

Pass criteria:

- the installation fetches through that CA (the cache's access log, not the
  installer's claim);
- after the first boot, `guix build` on the installed system succeeds without
  the operator exporting `SSL_CERT_FILE` by hand.

## T14 — Files and scripts run where they are said to run

**Claim:** `files` land at their destination with their mode, `pre-install`
runs before the target is written, `post-install` runs inside the target
afterwards, and `--dry-run` runs neither.

Procedure: install with one file (a certificate), a `pre-install` script that
writes a marker into the transcript, and a `post-install` script that writes a
marker into the target.

Pass criteria:

- the file exists at its destination with the declared owner and mode;
- the pre-install marker appears in the transcript **before** the first
  partitioning line;
- the post-install marker exists inside the target and disappears from the
  view when the target is unmounted;
- `--dry-run` produces neither marker and writes nothing;
- a `post-install` script that exits non-zero stops the installation with
  exit 4 and names the script.

## Coverage matrix

Every release candidate is installed at least once per row.

| Axis | Values |
|:--|:--|
| Firmware | BIOS, UEFI |
| Partition table | GPT (both firmwares), msdos (BIOS only — UEFI is refused) |
| Bootloader | installed, `none` |
| Storage | single disk, LVM, LUKS, separate `/home`, an adopted data volume mounted at `/data` |
| Where the store sits | on the system disk — every plain cell, `/gnu` is part of root and nothing is declared; on a second disk's partition mounted at `/gnu` with options; on an adopted data volume mounted at `/gnu`; in the `gnu/` directory of a partition that also holds `/data`, under the gnu-directory mark |
| Console | graphical, serial (`console=ttyS0`) |
| Network | DHCP wired, static wired, wireless |
| Egress | direct, HTTP proxy (a logging proxy asserts the traffic), proxy with a `no_proxy` exception, a self-hosted substitute server behind a private CA |
| Substitutes | official only, LAN mirror, LAN builder (`guix publish`) |
| Memory | 2 GiB (floor), 8 GiB |
| Architecture | x86_64 (v0.1+), aarch64, RISC-V (later) |

Firmware and storage are the axes that break installers; they are never skipped
for a release, even a documentation-only one.

## Evidence

An installation counts as tested only when all of the following are attached to
the release notes:

- the installer transcript (the path the run reports: `/var/log/gradus-install.log`, or its `/tmp` fallback);
- the installed `/etc/config.scm`;
- `guix system describe` output from the installed system;
- for T4, checksums of the preserved volume before and after.

Screenshots are welcome but are not evidence: they cannot be diffed.

## Environment

The runbook for the virtual-machine procedure is
[`tests/vm/README.md`](https://github.com/Zhen-LinHuo/gradus/blob/master/tests/vm/README.md).

Virtual machines use QEMU with OVMF for UEFI and SeaBIOS for legacy boot, KVM
enabled. At least one installation per release is performed on physical
hardware, because firmware quirks and device enumeration are exactly what a VM
does not reproduce.

Builds and VM runs are CPU- and I/O-heavy. They belong on a dedicated build host
with KVM enabled, at least eight virtual CPUs and enough memory to hold two
Guix System builds and a VM at once (16 GiB is a practical floor). Which host
that is, in any given setup, is a matter for the operator's local notes; this
tree does not name private machines.
