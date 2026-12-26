# Gradus

## A generic installer for GNU Guix System

[![License](https://img.shields.io/badge/license-AGPL--3.0--or--later-blue.svg)](LICENSE)
[![GitHub stars](https://img.shields.io/github/stars/Zhen-LinHuo/gradus)](https://github.com/Zhen-LinHuo/gradus)
[![GitHub last commit](https://img.shields.io/github/last-commit/Zhen-LinHuo/gradus)](https://github.com/Zhen-LinHuo/gradus)
[![Star history](https://api.star-history.com/svg?repos=Zhen-LinHuo/gradus&type=Date)](https://star-history.com/#Zhen-LinHuo/gradus&Date)

An unofficial project, not affiliated with or endorsed by the GNU Guix project.

You get the same thing every other distribution's installer gives you — language,
disk layout, bootloader, software selection, users — plus one thing they cannot
give you: **the installer's output is a `config.scm`**, not an opaque system
state. The machine is installed *from* that file, and the file is kept on the
machine afterwards.

> **Status: working, early.** An installation runs end to end on both
> firmwares — BIOS (GRUB on the disk) and UEFI (GRUB in the ESP, boot entry in
> NVRAM) — with partitioning, users and passwords, substitutes, and the
> artefacts the contract promises.  Two front-ends drive the same core: the
> **web** UI, which serves itself to a browser over the LAN — the surface a
> router or a NAS uses, since those have no display output — and the **console**
> wizard, which is what the web UI falls back to.  A graphical desktop
> installer does not exist yet; the options the software does not implement
> are listed under *Invocations*.

## Installing

Two ways: from a release image, or from the channel on a machine that already
runs Guix.

### From an image

Download `guix-system-gradus-<version>-x86_64-netinst.iso` from the
[releases page](https://github.com/Zhen-LinHuo/gradus/releases), write it to a
USB stick, and boot it. The medium starts the installer; it fetches what it
installs, so it needs a network.

**Secure Boot must be disabled in the firmware first.** Guix has no bootloader
signing, so a machine with Secure Boot enabled refuses to load the medium — and
a system installed from it. Support is a roadmap item: what exists today is the
signing tools and a design, not a bootloader Guix can run.

```sh
# write it (the device, not a partition)
sudo dd if=guix-system-gradus-<version>-x86_64-netinst.iso of=/dev/sdX bs=4M status=progress oflag=sync
```

To install without a network, build the DVD — it carries every guided
installation's closure, so any path through the wizard finishes offline. It is
several gigabytes and is not published; build it from the tag:

```sh
git clone https://github.com/Zhen-LinHuo/gradus && cd gradus
git checkout v<version>
guix shell -m release/guix.scm -- make dvd-iso
```

### From the channel

Every release attaches a `gradus-<version>-channels.scm` that pins the channel
commit for that version. Save it, then:

```sh
guix pull -C channels.scm
guix install gradus
```

On a machine that already has its own channel file, add this channel to the
list rather than replacing it — the file is a `cons*` for exactly that reason.

The channel is signed. Its introduction names the commit at which the signing
key first appears and the fingerprint it must have, so a rewrite of the
channel's history is refused rather than trusted. To check a channel
declaration before using it:

```sh
guix git authenticate <intro-commit> <fingerprint> -r <clone-of-capsa>
```

### Verifying a download

Each release carries `gradus-<version>-SHA256SUMS`:

```sh
sha256sum -c gradus-<version>-SHA256SUMS
```

CI builds the images and writes the checksums; it does not hold a signing key,
so an automatically built release carries no signature of its own. The channel
declaration is the signed artefact that matters — the images it points at are
the ones the channel's own package builds. `make sign-release` produces
signatures over the checksums and the channel declaration, for a maintainer
signing a release by hand.

## Running from a checkout

A release is packaged in a channel (see *Installing* above), but the tree is
also runnable straight from a clone while working on it. You need Guix
(`guix shell` drives everything, and the target is installed with
`guix system init`).

```sh
git clone https://github.com/Zhen-LinHuo/gradus && cd gradus

# The web front end: serve the installer to a browser, and open the address
# it prints (needs guile; on a foreign distribution use sudo for the writes):
guix shell -q guix guile -- ./bin/gradus

# The same installer as a console wizard — also what the web front end
# falls back to when it cannot start (needs guile-ncurses):
guix shell -q guix guile guile-ncurses -- ./bin/gradus --tui

# See what an install would do, touching nothing:
guix shell -q guix guile -- ./bin/gradus \
    --config my-config.scm --root /mnt/target --dry-run

# Install (the target's file systems must already exist, with the labels or
# UUIDs your config names; --config mode does not partition):
guix shell -q guix guile -- sudo ./bin/gradus \
    --config my-config.scm --root /mnt/target

# Or let an answer file describe the target, including its disk layout:
guix shell -q guix guile -- sudo ./bin/gradus \
    --answers my-answers.scm --root /mnt/target
```

`bin/gradus` is a two-line shell launcher; nothing needs to know how Guile
takes its arguments.

After a successful run, the target carries `/etc/config.scm` (the declaration
that was installed) and `/etc/gradus/provenance.scm` (which installer, contract
and Guix revision produced it).

## The name

*Gradus* is Latin for a step: the step at a threshold, and also a degree — one of
the steps of a course. An installer is exactly that. It establishes the ground
the system stands on, and then it is finished.

## Why another installer

The official Guix installer is a text-based wizard. It is a good wizard, but it
only covers a fraction of the system configuration surface: it cannot enter a
substitute server URL or import its signing key, it asks nothing about boot
menu entries or serial consoles, and its software selection is limited to a
desktop environment plus a few service checkboxes.

This project fills that gap **without** coupling the installer to any fleet,
role or vendor. It is a generic instrument: it knows about disks, networks,
bootloaders and packages — not about "routers" or "NAS boxes".

## Design principles

1. **`config.scm` is the artefact.** Every path through the installer ends with
   a complete, human-readable `operating-system` declaration. The installation
   is `guix system init` applied to that file. Nothing is configured by
   side effect.
2. **Generic surface, presets as data.** Roles (desktop, server, appliance) are
   starting configurations, not code paths. Adding one never changes the
   installer.
3. **Provenance is two-way.** The configuration reviewed before installation is
   byte-identical to the one stored on the target, together with the answers
   that produced it and the Guix revision used.
4. **Nothing destructive by default.** A device is only written when it is
   named and erasure is explicitly requested. An existing file system is left
   alone unless the operator says otherwise.
5. **Upstreamable, or it does not belong here.** A feature that cannot be
   proposed to the Guix project because it mentions this project's private
   infrastructure is a feature that belongs somewhere else.

## Invocations

The CLI below is the implemented part of the contract. The option list in
[`docs/contract.md`](docs/contract.md) is authoritative; the one thing it does
not take is `--target` alongside `--config` (roadmap v0.6).

```sh
# The installer: it serves itself to a browser and, when it cannot, runs the
# console wizard instead
gradus

# The console wizard, asked for explicitly (or used when the web assets are
# not on the medium)
gradus --tui

# Install an existing configuration as-is; the target's file systems must
# already exist with the labels/UUIDs the config names, and are mounted
# beneath --root
gradus --config config.scm --root /mnt/target

# Unattended: the answer file supplies the facts *and* the disk layout; the
# target disk is partitioned, formatted and mounted for you
gradus --answers answers.scm --root /mnt/target

# The same, with the disk named on the command line — the answers' disk is
# replaced, and the bootloader follows it, because BIOS GRUB is installed
# into a device
gradus --answers answers.scm --target /dev/sdb --erase --yes

# Behind a proxy the answer file does not mention
gradus --answers answers.scm --target /dev/sdb --erase --yes \
    --proxy http://192.168.1.10:3128 --no-proxy localhost,nas.local

# Validate everything, write nothing
gradus --answers answers.scm --dry-run
```

Set `GRADUS_NO_DAEMON_RESTART=1` to skip the guix-daemon restart the install
performs after authorising the declared keys: use it on a system where the
daemon is not the installer's to stop, knowing the daemon keeps its current
substitute URLs until an operator restarts it themselves.

See [`docs/contract.md`](docs/contract.md) for the authoritative definition of
each mode, the answer-file format, the artefacts left on the target, and the
guarantees the installer makes.

## Documentation

| Document | Purpose |
|:--|:--|
| [`docs/contract.md`](docs/contract.md) | The shared contract: CLI, answer file, artefacts, guarantees, versioning |
| [`docs/pages.md`](docs/pages.md) | Page-by-page specification of the interactive installer |
| [`docs/webui.md`](docs/webui.md) | The web front end: stack, theming, API, reach, feature baseline vs openSUSE TW and Agama |
| [`docs/install-flow.md`](docs/install-flow.md) | Stage-by-stage flow, and what is taken from YaST/Agama and Anaconda |
| [`docs/implementation.md`](docs/implementation.md) | Language, module layout, Guix boundary, upstream coding conventions |
| [`docs/testing.md`](docs/testing.md) | Acceptance tests and the VM/hardware matrix every release must pass |

Each page also exists in Simplified Chinese as `<name>.zh.md`.

## Implementation

Guile Scheme. The reasons, the module layout and the boundary with Guix are in
[`docs/implementation.md`](docs/implementation.md). The short version: the
artefact is a Scheme program, so it is generated and validated in the language
that evaluates it, and pages can still be offered upstream.

## Roadmap

The installer has one core — the page flow and the answer file it produces —
and several front-ends over it.  Which front-end matters depends on the
machine: a desktop gets a graphical installation; a router or a NAS usually has
no display output at all, so for those the order of preference is unattended
installation, then remote installation, and only then a console.

**Implemented today:** the answer schema and validator, the wizard page model
with its back semantics, typed conditions, the selection models for
substitutes, proxy and kernel arguments, the filesystem capability table with
its settling dispatch, the package-group manifests and their expansion into
the package set, the desktop environments as the official installer offers
them, the review workflow with its inspect, edit and confirm gates, the
storage operations for the supported file systems, the install pipeline —
mount plan, declaration, certificate trust, target files and pre/post-install
scripts — and both front-ends over that pipeline: the console TUI and the web
UI with its own API, three-step review surface and progress polling.
A channel is named in the answers, not pointed at a file: the installer writes
the channel file Guix reads, applies it with `guix pull -C` before installing,
keeps it at `/etc/gradus/channels.scm` on the target, and records the commit
each channel resolved to in provenance.

- [x] v0.1 — `--config` mode: mount a prepared target, install a given
      `operating-system`, keep provenance.
- [x] v0.2 — storage: `simple` and `lvm` targets prepared and declared; data
      volumes adopted, never created.
- [x] v0.3 — **installer core and TUI**: the page flow of `docs/pages.md`
      driven by one core, with a console front-end that also works over a
      serial line (the only front-end a board without display output can
      always fall back to).  The console serves English only — the Linux
      console cannot render CJK with its fixed 512-glyph font — and Simplified
      Chinese belongs to the web front-end, which shares the same string
      tables.  The answer schema of `docs/contract.md` is version 2: mount
      points and mount options on additional disks, a partition table choice,
      static addressing with DNS, the NTP policy, the root SSH policy, TLS
      certificates to trust, target files and pre/post-install scripts.
- [x] v0.4 — **ISO integration**: the wizard boots straight from the
      official-style ISO, which serves it over 9p to the machine it runs on.
- [x] v0.5 — **Web front-end**: a graphical installation for desktops, and
      remote installation for headless machines, served by the same core (the
      Agama shape: one service, front-ends as clients).
- [x] v0.6 — **The command line the contract specifies**: `--target`,
      `--erase`, `--yes`, `--proxy` and `--no-proxy`. The answer file already
      partitions and formats the disk it names, so the command line is the
      other way to say it: `--target` replaces the disk and moves the bootloader
      with it, `--erase` grants the consent, and `--yes` answers the
      confirmation a machine nobody is sitting at cannot.
- [ ] v0.7 — arm64 and RISC-V targets.
- [ ] Later — Secure Boot, when upstream lands it. Signing has to live in
      Guix's bootloader installer and survive `guix system reconfigure` and
      `guix system rollback`, which are upstream's code paths; three proposals
      are open (bug#68524, bug#72457, the 2025 systemd-boot RFC), and the
      current schema cannot describe a unified kernel image. The tools exist in
      the patch stream and the approach is settled — the wiring is not ours to
      build. Until then the medium and the installed system require Secure Boot
      disabled, which the download page says plainly.
- [ ] Future — programmable Guix manifests, including user-defined packages
      and manifest logic, with a design that keeps the installed declaration
      usable after the source manifest or installation medium is gone. The
      current `software.manifest` remains a declarative package list.

## Non-goals

- Not a distribution. The packages and the configuration language are Guix's.
- Not a package-manager GUI.
- Not a fleet configuration system. Fleet reproducibility belongs to the
  configuration repository that consumes this installer, never to the installer.
- Not a replacement for `guix system reconfigure`; once installed, the machine
  is managed with Guix's own tools.

## 中文摘要

**Gradus 是一个 GNU Guix System 的通用安装器。** 它用一份可读的 `operating-system`
声明完成安装，并把这份声明留在装好的机器上——系统的真相是一份声明，而不是一个
只有安装器自己看得懂的系统状态。

安装器有三个入口，共用同一条安装流水线：

- **网页界面**——把安装器自身提供给浏览器。路由器、NAS 这类没有显示输出的机器，
  从局域网另一台机器访问它；
- **控制台界面**——网页界面无法启动时的回退，也可在串口上运行；
- **命令行**——用 `--answers` 从答案文件无人值守安装，或用 `--config` 安装一份
  既有的声明。

安装的产物是声明、provenance（记录用了哪个安装器和哪些通道）、以及留在目标机上的
文件和脚本。

安装方式：

```sh
# 从 release 页下载 net-install ISO，写入 U 盘后引导
# 也可自行构建 DVD（携带全部引导用例的闭包，可完全离线安装）
guix shell -m release/guix.scm -- make dvd-iso

# 在已装 Guix 的机器上，通过 channel 安装
guix pull -C channels.scm
guix install gradus
```

当前状态：x86_64-linux 已构建并测试；aarch64 与 RISC-V 尚未支持（路线图 v0.7）；
**安全启动必须在固件中关闭**——Guix 尚无引导器签名支持，开启它的机器既不会
引导安装介质，也不会引导装出来的系统；补上签名要等上游的引导器改造。启动镜像
只包含自由软件。详细文档见 [`docs/`](docs/)。

---

## Licence and disclaimer

AGPL-3.0-or-later. See [`LICENSE`](LICENSE).

This is an independent project. It is not affiliated with or endorsed by the GNU
Guix project. "Guix" refers to the GNU Guix package manager and GNU Guix System.
