# Changelog

All notable changes to Gradus are documented here.
The format is [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the
numbering is [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.6.1] — 2026-12-29

### Added

- **A partition's `gnu/` directory can be the system's `/gnu`**: the
  `gnu-directory` mark on one partition or data volume names a disk that
  carries other trees as well and holds the store in its `gnu/` subdirectory,
  so the store needs no partition of its own. The mark is the only thing the
  operator writes; the arrangement — the volume at its own mount point, the
  same device mounted at `/gnu` so the bootloader can find the store, and the
  device's `gnu/` bound over `/gnu` — is derived in that order every time,
  because the order is what makes the machine boot. The partition's root also
  carries a `store` symlink to `gnu/store`, since Guix's GRUB generator strips
  the `/gnu` mount point from the kernel path and looks for `/store/...` on
  the device. The mark is refused on an entry already mounted at `/gnu` (the
  direct layout needs no mark) and a second mark is refused: one system has
  one `/gnu`. The console offers it as a checkbox with a hint that says what
  will happen, and never pre-selects it — a directory that happens to be
  there is information, not consent.

- **Wireless and 802.1X**: `network.kind` takes `ethernet`, `wireless`, `bond`
  or `bridge` (defaulting to `ethernet`), and `network.security` selects
  `none`, `wpa-psk` or `wpa-eap`; a connection with security needs an SSID.
  The installer joins the live network from a secret file rather than an
  argument, so a passphrase never reaches a command line or the transcript.
  `network.persist-credentials` defaults to `#f`: credentials are live-only
  and are discarded after the installation, and a target that needs to exist
  contains no secret and asks for it again. With an explicit `#t`, Gradus
  writes a NetworkManager keyfile beneath
  `/etc/NetworkManager/system-connections/`, owned by root and mode `0600`.
  Persisting requires a desktop profile, because NetworkManager is what reads
  that file — a headless target serves its connection through `dhcpcd` or
  `static-networking` and refuses `#t` rather than leaving behind a file no
  service reads. For `wpa-eap`, `network.eap` carries the EAP method,
  identity, optional anonymous identity, password or client certificate, and
  the CA certificate choice; a `#f` CA is allowed only with the explicit
  warning that the authentication server's identity is not verified. The
  console asks the same questions the browser does, and a secret is masked
  in the form as well as while it is typed.

- **Declarative package manifests**: `software.manifest` names a Guix
  manifest file — `(specifications->manifest (list "hello" "git"))` — which
  Gradus reads **as data** and never evaluates. Each specification is resolved
  before a pre-install script runs or the target is prepared, and the
  generated declaration carries the specifications, including any version and
  output suffixes, so it does not depend on that file after installation.
  Relative paths resolve from the installer's working directory, not the
  answer file's directory. Arbitrary Scheme manifests are refused.

- **Boot menu policy**: `boot.timeout` defaults to 5 seconds — zero boots
  immediately, `-1` waits indefinitely — and `boot.default-entry` names a
  non-negative menu index. Both reach the declaration and the review. Older
  answers that saved `boot.stop-at-menu` still override the timeout with `-1`,
  and an older `boot.keep-generations` is accepted with a warning that the
  count has no effect: it neither limits the menu nor enables automatic
  upgrades or deletion of system generations.

- **Files and scripts on the settings screen**: the additional files to place
  in the target and the pre- and post-install scripts now have a block on the
  settings screen, so a script that is about to run and a file that is about
  to be written can be read before Install is pressed.

- **The reviewed declaration saved to the medium**: the declaration and the
  answers may be written to removable media from the review page.
  `config.scm` goes out byte for byte and `answers.scm` as a file
  `read-answers` reads back, both refused before anything is prepared. The
  browser reaches it through `POST /api/review/save`; the console asks for a
  directory. Saving is how a reviewed configuration leaves the installer and
  reaches a repository.

### Fixed

- **A store the initrd cannot mount**: a machine whose store sits on a file
  system the initrd does not carry stops before it can read its own store —
  the boot ends with no login prompt and nothing in the log names the cause.
  Guix's own `file-system-modules` table answers the empty list for a type it
  does not know, exactly as it does for a driver built into the kernel, so a
  declaration naming zfs or ntfs reads as "no modules needed". The capability
  table now names the modules each row needs, `fs-driver-modules` asks that
  table and falls back to Guix's for anything else, and `store-file-system`
  finds which file system holds `/gnu/store` by longest mount point. When
  neither can name a driver, `store-driver-warning` says so before the disk is
  written.

- **File-system fields dropped from the declaration**: `emit-file-system`
  wrote only mount point, device, type, flags and options, so `mount-may-fail?`
  on efivarfs, `check?` on the pseudo file systems and `create-mount-point?`
  were lost. On a BIOS machine with no EFI runtime the lost `mount-may-fail?`
  made efivarfs a fatal mount and the installed system stopped at four
  seconds, the shepherd stuck after `Service loopback has been started` and
  udev never completing. Every non-default field is written now.

- **The whole declaration mounted while the target is written**:
  `mount-plan` mounted everything in the declaration, including the immutable
  store's self-bind and the pseudo file systems, and `guix system init` then
  failed trying to delete files from a read-only store. Only a real file
  system holding the target's own files is mounted now, and one the
  declaration marks may-fail logs instead of failing.

- **The initrd module list spelled two ways**: the generated declaration
  named a function the medium's older guix does not export, and a `/gnu` cell
  failed with `base-initrd-modules: unbound variable`. The file the installer
  reads now names the form both spellings have.

- **DNS beside DHCP read and dropped**: `dhcpcd-service-type` takes no DNS
  parameter, so a name-server list on a DHCP connection was accepted and
  quietly ignored — the operator would install a machine with resolvers they
  had not asked for and did not get. It is refused instead, and the network
  page writes `name-servers` only for a static row.

- **A review that disagreed with the answers**: a builder substitute service
  must carry a signing key, as the contract already said; `network.interface`
  must be a kernel interface name, since it is written verbatim into a keyfile
  and onto a command line; the review row names the NTP policy and its servers
  rather than just on or off, and shows the keyboard layout, which read the
  field as an association list while the contract makes it a string and so
  always showed a question mark.

- **Mount options not applied**: a file system is mounted the way its flags
  say, rather than the way the installer guessed.

- **A font the locale cannot read**: the virtual terminals get a font their
  locale can read, so a non-Latin console is not unreadable after the first
  prompt.

- **Seven faults a real installation found** (#104–#112): a bare
  keyboard-layout string where the field takes a record, so the declaration
  died on evaluation; a duplicate `ntp-service-type` on a desktop, so the
  install aborted; SSH keys collected on the users page and dropped, leaving
  `authorized-keys` empty; the emitted file systems replacing Guix's
  defaults, so `/dev/shm` stayed 64 MB and a browser aborted; a desktop user
  falling back to `wheel` alone; the channels file written only where no
  `guix` command reads it, so the first reconfigure needed the network; and
  `herd stop` aborting the install on a host with no shepherd.

- **`ntp.policy` off or once ignored on a desktop**: `%desktop-services`
  provides `ntp-service-type` unconditionally, so the policy was honoured only
  on headless paths. The service is filtered out of the base list itself when
  the policy is `off` or `once`, in both emitters.

- **Eight ways an answer file's own words were dropped** (the answer-key
  audit): the system disk written with no consent check; `storage.swap-size`
  under LVM creating no swap volume while the declaration declared one;
  `bootloader = none` failing to serialize; a desktop's static address
  reviewed then lost because the keyfile writer had no production caller;
  `scripts.pre-install` running only on the unattended path; `boot.kernel`
  collected and displayed then ignored by both emitters; and the LVM branch
  ignoring `storage.filesystem`, `storage.options`, `storage.esp-size` and
  `storage.root-size`.

### Changed

- The contract gains optional keys for the features above: `network.kind`,
  `network.security`, `network.ssid`, `network.passphrase`,
  `network.persist-credentials`, `network.eap`, `software.manifest`,
  `boot.timeout`, `boot.default-entry`. Every one is optional with a
  documented default, so the contract version is unchanged and existing
  answers remain readable.

### Notes

- The coverage matrix runs as seventeen cells — firmware, partition table,
  storage layout, egress and substitutes — each an install followed by a real
  boot of the installed system. Two of them pin down where the store sits:
  a second disk's partition mounted at `/gnu`, an adopted data volume at
  `/gnu`, and a `gnu/` directory inside a partition that also holds `/data`. The rig's own faults found on the way (a
  held lock recorded as a pass, a missing tool, a certificate probe defeated
  by an environment variable) are fixed too: a cell that cannot run is
  recorded as skipped, never as passed.

## [0.6.0] — 2026-12-04

### Added

- **The command line the contract specifies**: `--target`, `--erase`, `--yes`,
  `--proxy` and `--no-proxy`. The answer file already partitions and formats the
  disk it names; these are the other way to say it. `--target` replaces the
  system disk **and moves the bootloader with it** — BIOS GRUB is installed into
  a device, and a system on one disk with a bootloader on another does not start.
  `--erase` grants consent to write. `--yes` answers the confirmation and is
  refused without `--erase`, so a machine nobody is sitting at cannot erase a
  disk nobody asked it to. `--config` and `--answers` are refused together, and
  `--target` is refused with `--config`: that mode installs the declaration
  exactly as written.

- **Channels**: an ordered table of channels, each a name or repository URL with
  an optional commit pin. The installer writes the channel file Guix reads,
  applies it with `guix pull -C` before installing, keeps it on the target at
  `/etc/gradus/channels.scm`, and records the commit each channel resolved to in
  provenance. A pin must be a commit — a branch name is refused, because "the
  latest" is what a target should stop chasing.

## [0.5.0] — 2026-12-03

First release.

The installer's output is an `operating-system` declaration, not an opaque
system state: the machine is installed *from* that file, and the file is kept
on it afterwards.

### Added

- **Three modes over one core**: `--config` installs a declaration as it
  stands, `--answers` prepares the disk from an answer file and installs, and
  the interactive wizard collects the same values page by page. `--dry-run`
  validates and prints the plan without writing.
- **Storage**: `simple` and `lvm` layouts, LUKS encryption, GPT and msdos
  partition tables, swap sized from memory and capped, and data volumes that
  are adopted — never created, never formatted.
- **Bootloader**: GRUB on BIOS and on UEFI, or none for a machine that boots
  some other way.
- **Software**: the 17 package groups the upstream patterns provide, and the
  11 desktop environments the official installer offers.
- **Network, time and access**: DHCP or static addressing with DNS, the NTP
  policy, and root SSH access, all carried into the declaration.
- **Substitutes, proxy and certificates**: substitute services with their
  signing keys, an HTTP proxy, and TLS certificates to trust — applied to the
  live installation and written into the installed system.
- **Files and hooks**: files written into the target, with their mode, and
  pre/post-install scripts.
- **Web front end**: the installer serves itself to a browser, with a pairing
  code for the LAN listener, so a router or a NAS with no display output can
  still be installed from another machine.
- **Console front end**: the same flow in a terminal, including over a serial
  line.
- **Live medium**: an image that boots straight into the installer, and a DVD
  variant that carries every guided installation's closure so it can be
  installed without a network.
- **A channel**: `capsa` publishes the installer, so a Guix machine can run
  `guix install gradus` instead of cloning the repository.

### Changed

- The answer schema is version 2: mount points and mount options on
  additional disks, a partition table choice, static addressing with DNS, the
  NTP policy, the root SSH policy, TLS certificates to trust, target files and
  pre/post-install scripts.

### Notes

- Only `x86_64-linux` is built and tested. Other architectures and the Hurd
  are not offered: they have not been built or tested, and a medium nobody has
  run is not a medium to publish.
- The installation images carry free software only. Non-free firmware and
  kernel modules are not included; a channel that provides them can be added
  by the operator afterwards.

[Unreleased]: https://github.com/Zhen-LinHuo/gradus/compare/v0.6.1...development
[0.6.1]: https://github.com/Zhen-LinHuo/gradus/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/Zhen-LinHuo/gradus/releases/tag/v0.6.0
[0.5.0]: https://github.com/Zhen-LinHuo/gradus/releases/tag/v0.5.0
