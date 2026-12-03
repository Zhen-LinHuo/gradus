# Changelog

All notable changes to Gradus are documented here.
The format is [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the
numbering is [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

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

[Unreleased]: https://github.com/Zhen-LinHuo/gradus/compare/v0.6.0...development
[0.6.0]: https://github.com/Zhen-LinHuo/gradus/releases/tag/v0.6.0
[0.5.0]: https://github.com/Zhen-LinHuo/gradus/releases/tag/v0.5.0
