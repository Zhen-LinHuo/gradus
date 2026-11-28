# Page specification

The interactive installer is a sequence of pages over the generic configuration
surface of a Guix System. This document defines what each page collects, what it
defaults to, and which rule keeps it generic.

Rule 0: **no page may mention a fleet, a role, a vendor or a site.** Pages know
about disks, interfaces, packages and bootloaders. If a page would need a proper
noun that is not a standard system concept, it is a preset, not a page.

Rule 1: **every page is skippable.** If the value is supplied by `--config` or
by an answer file, the page is not shown. Interactive mode is the union of pages
whose values are still unknown.

Rule 2: **the last page is always the configuration.** There is no "apply" that
the operator cannot inspect first.

Rule 3: **a value the declaration cannot express is refused on the page that
would collect it**, with the reason stated there. The page never collects a
value it cannot honour.

## Page sequence

| # | Page | Collects | Defaults |
|:--|:--|:--|:--|
| 1 | Localisation | language, territory, keyboard layout and variant, timezone, NTP policy and servers | live environment's locale, NTP as daemon |
| 2 | Source | channels file, substitute services (name, URL, kind, key), proxy, TLS certificates to trust | official channels, official substitutes, no proxy, system certificates only |
| 3 | Desktop | desktop environments (multi-select) | none — headless |
| 4 | Storage | system disk, partition table type, scheme (simple/LVM), sizes, root file system and its mount options, encryption, swap, additional disks and their mounts, data volumes, erase consent per disk | no disk selected; erase off; GPT; `/` on ext4 |
| 5 | Boot | bootloader (including `none`), target, kernel, extra kernel arguments, menu policy, serial console, NVRAM policy, generations kept | GRUB EFI on the ESP, timeout 5, no serial console, NVRAM updated |
| 6 | Software | base profile, package groups, extra packages, manifest file | headless base |
| 7 | Network | host name, management interface, DHCP or static addressing with gateway and DNS, wireless credentials, proxy and `no_proxy` | DHCP on the first wired interface |
| 8 | Users | root policy including SSH login, user accounts, groups, SSH keys | one administrative user, root login disabled |
| 9 | Review | full `config.scm`, diff against the starting profile, additional files, pre- and post-install scripts, save to removable media | no files, no scripts |
| 10 | Install | confirmation, progress, transcript | — |

`--config` mode replaces pages 1–9 with a single validation step and goes
straight to page 10.

## Page details

### 1. Localisation

Locale, territory, keyboard layout, keyboard variant and timezone. These affect
the live environment *and* the target; they are written to the configuration,
not only to the live session. Nothing here is inferred from the network: a
wrong timezone is cheap to fix, but a silently guessed one is hard to notice.

Layout and variant are separate fields because a layout name alone does not
determine the key map — `us` and `us-intl` differ where it matters. The page
offers a **test field**: the operator types into it and sees the characters the
selected layout produces, so a wrong choice is caught before it is written to
the target.

The time page also collects the **NTP policy**, as one of three values:

| Policy | Live environment | Target |
|:--|:--|:--|
| `off` | clock set at installation time | no time service |
| `once` | one synchronisation now | no time service |
| `daemon` | one synchronisation now | `ntp-service-type` with the chosen servers |

`daemon` is the default because a machine that drifts is a machine whose
logs cannot be compared with anyone else's. The server list is editable and
defaults to the standard pool; an operator on an isolated network sets `off`
or names their own server rather than waiting for a timeout.

### 2. Source

The page the official installer lacks. It collects:

- a channels file (path or URL), defaulting to the distribution's own;
- an ordered list of **substitute services**, each with a name, a URL, a kind
  (`official`, `mirror` or `builder`) and, for a builder, a signing key;
- a proxy, with `http`, `https` and `no_proxy` values;
- **TLS certificates to trust**, as PEM files or paths.

The same values must reach two places, and the page must show both:

1. the **live** environment, so the installation itself can use substitutes;
2. the **target's** `guix-configuration`, so the installed system keeps using
   them. When `authorize-key?` is true — the default — the target's
   `/etc/guix/acl` cannot be edited after the fact; the key must be in the
   declaration from the start.

One input, two destinations, never two lists.

The list is edited in place: add, remove, reorder. Order is visible because
order is the policy — the fastest reachable source goes first. A "test this
source" action fetches one narinfo through the configured proxy, so that a
mistyped cache is discovered here and not twenty minutes into an installation.

The `kind` distinction is shown, not hidden: a mirror needs no key, a builder
does. Presenting both as "substitute server" would teach the operator to accept
key prompts without reading them.

**Certificates** are the same shape of problem: a substitute server or a
channel served over HTTPS with a private certificate authority fails at the
first fetch unless that authority is trusted, and it fails the same way on the
target after the installation. A certificate given here is trusted by the live
environment for the duration of the installation and is installed into the
target's certificate bundle, so the first `guix pull` on the new system
succeeds. Certificates are never fetched over the connection they are meant to
authenticate: they are read from a file, a URL, or the removable medium the
operator is installing from.

The channels file may pin each channel to a commit. The installer reads it,
records the resolved commit in the provenance artefact, and never rewrites it —
the pin is the operator's, and a silently advanced channel would make two
installations from one answer file differ.

### 3. Desktop

The environments, as the official Guix installer offers them: GNOME, Xfce,
MATE and KDE Plasma arrive as system services; Icewm, Openbox, awesome, i3,
ratpoison, Emacs EXWM and Sway as package sets. The selection is a
multi-select — several environments may coexist, and the login manager
offers the choice at sign-in. Choosing none keeps the headless profile, and
the profile follows the selection: anything chosen makes it `desktop`,
nothing keeps it `headless`. An answer file written by hand must keep the
two in agreement.

A desktop brings NetworkManager with `%desktop-services`, so the installer's
own DHCP and static networking services stay off the host, and the Xorg
keyboard comes from the localisation page. The desktop also adds the fonts
covering the world's scripts, as the official installer does.

### 4. Storage

Disk selection, partitioning, file systems, mount points, encryption, swap and
data volumes. This is the page with the most decisions and the one where a
mistake costs data, so it separates three things that are often conflated:
**which disks may be written**, **what is created on them**, and **what is
adopted untouched**.

#### Disks and consent

Every disk the installation writes to carries its own consent. The system disk
and each additional disk are named individually, and `erase` is per disk: a
disk that already carries a file system is shown as such and is refused
unless its own consent says otherwise. One consent never covers two disks.

A disk is written only after an explicit confirmation that names it. The
confirmation repeats the device name and its size, because `/dev/sdb` and
`/dev/sdc` are indistinguishable in a hurry.

#### The system disk

The system disk holds the boot partition, swap (if any) and `/`. It collects:

- **partition table type**: `gpt` (default) or `msdos`. GPT is the default
  because it survives a disk larger than 2 TiB and carries a backup header;
  `msdos` exists for firmware that cannot read GPT.
- **scheme**: `simple` or `lvm`.
- **sizes**: ESP (or BIOS boot partition), swap, root — each either an exact
  size in MiB or the remainder of the disk.
- **root file system** and its **mount options**. Mount options are a string
  passed to the file system, for example `noatime` or
  `compress=zstd:3,noatime`. They are shown as a list of the options in force,
  not as a free-text field the operator has to remember: the page offers the
  common options as toggles and shows the resulting string.
- **encryption**: LUKS, with a passphrase. Refused where the installer cannot
  honour it — see below.

#### Additional disks and mount points

A second disk is added by naming it, consenting to write it, and giving it a
mount point. The page offers four **presets** and accepts any other absolute
path:

| Preset | What it holds | Why it is offered |
|:--|:--|:--|
| `/` | the system | always present; selecting it moves the system to this disk |
| `/home` | user data | survives a reinstall of the system disk |
| `/data` | bulk data | keeps large or shared data off the system disk |
| `/gnu` | the Guix store | the store is written on every installation and upgrade |

`/gnu` deserves its explanation, because it is not a conventional mount point.
The Guix store — every package, every system generation, the kernel the
machine boots — lives under `/gnu/store`, and it grows with each installation
and upgrade. Mounting a separate disk at `/gnu` moves that churn off the
system disk, which keeps the system disk small and predictable. The page
states the consequence alongside the benefit: **if that disk is lost the
machine cannot be started again**, because the kernel and the boot entry live
in the store too. The declaration survives on the system disk; rebuilding the
store restores the machine.

Each mount point collects a **file system**, a **size** (exact, or the
remainder), and **mount options** in the same toggle form as the root file
system. The `/gnu` preset pre-fills `compress=zstd:3,noatime`, because a store
is written and read far more than it is updated in place, and compression
pays for itself there.

A mount point may also name an **existing file system** by label or UUID,
in which case it is adopted: mounted, never formatted. This is how a reinstall
preserves data, and it is the same rule the data volumes below follow.

#### Subvolumes

When the file system is btrfs, a mount point may declare **subvolumes**: a
list of names created under it, each with its own mount point. The installer
creates them at installation time and declares each one, so a snapshot policy
or a separate `/home` inside one btrfs volume needs no second partition. The
page offers the layout as a list and shows the resulting mount table.

#### Data volumes

A data volume with `erase? = #f` is mounted, never prepared. This is how a
reinstall preserves data. A data volume is addressed by label or UUID, not by
device name, because the declaration outlives the enumeration order.

#### Refusals

The page refuses, before anything is written, the combinations the installer
cannot honour:

- **Encryption with `lvm` storage**, and **encryption with a swap partition** —
  the swap would sit in plaintext outside the container. The operator drops
  the swap partition or installs unencrypted; the page says which.
- **A mount point that is not an absolute path**, or one that would shadow a
  parent of an existing mount point.
- **A file system the capability table does not know** — the table in
  `architecture.md` is the list, and an unknown name is an error, not a
  default.
- **A disk in `storage.mounts` that carries a file system without its own
  `erase`** — the consent names one disk, and a missing consent is a refusal
  rather than an assumption.

Everything the page produces is addressed by UUID, not by kernel device name,
because the declaration outlives the enumeration order.

### 5. Boot

Bootloader family, target and policy, the kernel package, extra kernel
arguments, menu behaviour, the serial console, and how many previous
generations to keep.

Non-negotiable behaviours:

- **`none` is a value.** Choosing it installs no bootloader and leaves the
  existing one untouched. The page states that the machine will not boot
  unaided; it does not refuse the choice.
- **Extra kernel arguments are listed, not concatenated silently.** A headless
  machine needs `console=ttyS0`; a workaround may need one more parameter. The
  full resulting line is shown on the review page.
- **Menu behaviour is explicit**: wait time, stop-at-menu (the equivalent of an
  indefinite wait), and default entry.
- **The kernel package is chosen here.** `linux-libre` is the default; another
  kernel from a selected channel changes the trust boundary, and the page says
  so rather than presenting it as a driver choice.

**Serial console** is collected here because it is a bootloader decision as
much as a kernel one: the console must be named for the bootloader's output
*and* for the kernel's, or the machine prints on a port nobody is listening to.
The page collects the unit and the speed, offers the common pair
(`ttyS0` at 115200) as the default, and shows the two resulting settings —
the bootloader terminals and the kernel argument — together.

**NVRAM policy** is a choice between two things Guix already expresses: the
standard EFI bootloader, which writes a boot entry into the firmware, and the
removable-media bootloader, which installs to the firmware's fallback path and
leaves the NVRAM untouched. The page offers both and states the consequence:
updating NVRAM can displace the entry the operator wanted; not updating it
means the machine boots only through the fallback path.

**GRUB password** is refused on this page. Guix's `bootloader-configuration`
has no field for it, so a password collected here could not be written to the
declaration, and a declaration that silently drops a security setting is worse
than one that never offered it. Setting a bootloader password is done after
installation, in the declaration, by hand.

The official installer asks none of this, which is why a headless machine
cannot be given a serial console at install time.

### 6. Software

A base profile plus package groups plus free-form package names plus an
optional manifest. It is deliberately **not** a catalogue browser: Guix has tens
of thousands of packages, and a picker that pretends to rank them is worse than
a text field with completion.

Selecting a base profile is choosing a starting configuration, not entering a
code path. The resulting `operating-system` is shown on the review page, and a
profile that cannot be expressed as a configuration is a bug in the profile.

### 7. Network

Host name, management interface, addressing, wireless credentials and proxy.

**Static addressing** collects the address in CIDR form, the gateway, and the
DNS servers, and shows the resulting interface configuration before it is
written. DHCP remains the default on the first wired interface; static is
offered because a machine whose address is known is a machine someone can
reach, and because DNS given here is DNS the installed system keeps.

**Wireless** collects the SSID and the credentials. The credentials are a
secret: they are written to the target configuration only if the operator asks
for them to be kept there, and otherwise they are used for the live session
and discarded.

Proxy settings are collected here because everything after this page may need
them: channels, substitutes, and a remote answer file. `http_proxy` and
`https_proxy` may differ. The `no_proxy` list is a first-class field, not an
advanced option — a local substitute cache normally must bypass the proxy that
provides external access, and sending it through the proxy turns a fast cache
into a timeout.

### 8. Users

One administrative account is created. Root login is disabled by default, and
the page offers the two other settings Guix expresses:

| Root setting | `permit-root-login` | Meaning |
|:--|:--|:--|
| disabled (default) | `#f` | no root login over SSH at all |
| key only | `'prohibit-password` | root may log in with an authorised key, never with a password |
| password | `#t` | root may log in with a password |

The page states what each means for a machine that will be reached over a
network, because "root over SSH" is either the intended access path or an
incident, and the difference is one setting.

Authorised SSH keys are collected as text, from a file, or from a URL, and the
page shows where each key will be installed — the administrative account or
root, according to the root setting above. An empty list is allowed and leaves
password authentication as the only route, which the page states plainly.

### 9. Review

The review page shows what will be installed: host name, target, layout,
mount table, bootloader, substitutes, packages, accounts and the system
identity. Before the target is prepared the summary comes from the answers,
and every "change …" entry jumps into the page that owns the value and returns
here.

Two groups of settings are edited here rather than on their own page, because
they are not decisions about the machine's shape but about what happens to it:

- **Additional files** — files to place in the target, each with its source
  (content or URL), destination, owner and mode. This is how a certificate, a
  sysctl drop-in or an SSH key for an existing account reaches the system
  without a page of its own.
- **Scripts** — a pre-install script, run in the live environment before the
  target is written, and a post-install script, run inside the target after
  the declaration is installed and before it is unmounted. Both are shown in
  full before they run, and neither is run by `--dry-run`.

Choosing install asks for the erase consent — the default answer is no — and
prepares the target. From that point the declaration file is the truth: the
summary is read back from `config.scm`, so a text edit is what the page
shows. "view declaration" scrolls the whole file; "edit declaration" hands
it to an editor on the console. Changing a setting afterwards re-renders the
file, which discards a hand edit — the page says so while one is present.
A file that no longer reads as a system declaration is reported on the page
and again at the install confirmation, and cannot be installed.

The complete declaration may also be saved to removable media, together with
the answers that produced it, and a diff against the profile it started from
shows what the answers changed — the artefacts listed in `contract.md` §5,
written to a medium the operator chooses.

### 10. Install

A second, explicit confirmation — the default answer is no — names the disk
one last time. From there the console belongs to the install log: the
declaration is built and installed, with progress and a transcript. Because
the build happens before the target is written, a declaration that does not
build stops the install before it reaches the system. On failure the report
is the state of the target as it actually is, not as it was intended to be.

## What is deliberately absent

- A package catalogue browser.
- Service configuration pages beyond enable/disable and the fields a service
  exposes as ordinary values. Services are configured in the declaration; a
  general-purpose form generator over arbitrary Scheme records is a different
  project and a worse one.
- A GRUB password field — Guix's bootloader configuration has no field for it
  (page 5).
- A hardware-clock UTC/local toggle — Guix sets the hardware clock itself and
  exposes no field for it.
- Any page whose content depends on a site, a fleet or a vendor.

## Where the page set came from

The stage boundaries and the individual settings are drawn from the installers
that have survived a decade of hardware and operator habits — YaST and Agama
on openSUSE, Anaconda on the AlmaLinux family — with the differences that
follow from Guix's model recorded in `install-flow.md`. What this page set
adds is the source page, the declaration as the review object, and the
refusals above: settings that cannot be expressed are not collected.
