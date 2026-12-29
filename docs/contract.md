# The installer contract

This document is the authoritative definition of what the installer accepts,
what it produces, and what it promises. Anything that consumes the installer —
an automated pipeline, a CI job, a human with a USB stick — may rely on this file
and on nothing else.

Contract version: **1**. Product version: **0.6.1**.

Which parts of this contract the software implements today is tracked in the
roadmap in `README.md`. This file states the contract; it does not narrate
progress.

## 1. Scope

The installer turns *installation decisions* into an installed Guix System and
into the `operating-system` declaration that describes it.

It is not a configuration manager. After installation, the machine is managed
with `guix system reconfigure` and the configuration file the installer left
behind.

## 2. Invocation modes

| Mode | Command shape | What is required | What is written |
|:--|:--|:--|:--|
| Interactive | `gradus` | Nothing | Target disk, only after explicit confirmation |
| From configuration | `gradus --config FILE` | `FILE`'s file systems must resolve on the target | Target disk, bootloader |
| Unattended | `gradus --answers FILE [--target DEV] [--erase]` | Complete answer file; the disk it names, or `--target` | Everything the answers describe |
| Validation | any of the above plus `--dry-run` | As above | Nothing |

`--dry-run` performs every check, renders the resulting `operating-system`,
prints it to standard output, and exits without touching any device.

### 2.1 Option reference (v1)

| Option | Effect |
|:--|:--|
| `--config FILE` | Install this `operating-system` declaration as written |
| `--answers FILE` | Read installation decisions from `FILE`; render the configuration from them |
| `--target DEV` | The system disk, replacing the one the answer file names. It also moves the bootloader: BIOS GRUB is installed into a device, and a system on one disk whose bootloader went to another does not start |
| `--erase` | Grant consent to write to that disk. The answer file's own `erase` flag is the other place consent can come from; without either, a disk carrying a file system is refused |
| `--proxy URL` | Use this HTTP/HTTPS proxy for the installation, overriding the answer file |
| `--no-proxy LIST` | Comma-separated hosts that bypass the proxy, overriding the answer file |
| `--root DIR` | Mount point under which the target's file systems are mounted (default `/mnt`) |
| `--dry-run` | Check and print; write nothing |
| `--yes` | Answer confirmation prompts affirmatively. It requires `--erase`: a machine nobody is sitting at must not confirm an erase the operator did not ask for |
| `--log FILE` | Write the transcript to `FILE` in addition to the default location |
| `--version` | Print product and contract version, exit 0 |

`--config` and `--answers` are mutually exclusive.  `--target` is not used with
`--config`: that mode installs the declaration exactly as written, and
replacing its devices on the command line would install a system the file does
not describe.

## 3. Configuration mode

In `--config` mode the installer does **not** modify the declaration. It:

1. validates the declaration (`guix system build --dry-run` equivalent);
2. checks that every `file-system` device in it resolves on the target — by
   label or UUID, before any mount is attempted;
3. checks that the bootloader target is plausible (UEFI system partition
   present, or BIOS boot area available);
4. mounts the declared file systems under the target root;
5. runs `guix system init` with the declaration;
6. installs the bootloader as the declaration describes.

Device names in the declaration are therefore a caller concern. This mode
deliberately performs no partitioning: a configuration cannot express partition
sizes, so inferring a layout from it would be guesswork.

## 4. Answer-file format

An answer file is an S-expression read with Scheme's `read`. It describes the
*installation*, not the whole system: it carries facts and a small number of
policies, and the renderer fills in everything else from the selected profile.

`schema-version` is **2** below. Every key the version adds is optional and
takes the default shown, so a version-1 file remains valid, and a version-2
file is rejected by an older installer with the unknown-key error rather than
silently partly applied.

```scheme
;; answers.scm — schema version 2
((schema-version . 2)
 (profile . "desktop")
 (locale . "en_GB.utf8")
 (timezone . "Europe/London")
 (keyboard . "gb")
 (host-name . "workstation")
 (root-password . "$y$j9T$…")        ; hashed; plaintext is accepted and hashed on read
 (root-ssh . key-only)               ; disabled (default) | key-only | password
 (root-ssh-keys "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRQ5qo7QqONl9NTwcIQD6Pm0xZMTtmgdPdtWVVarZBT alice@workstation") ; what key-only lets root log in with

 (ntp
  (policy . daemon)                  ; off | once | daemon  (default: daemon)
  (servers . ("0.pool.ntp.org")))     ; used when policy is daemon

 (proxy
  (http . "http://proxy.example.net:3128")
  (https . "http://proxy.example.net:3128")
  (no-proxy . ("localhost" "cache.example.net")))

 (source
  (channels                           ; where the packages come from, in order
   ((channel . "guix")                ; a name, or a repository URL
    (pin . "d69c96f6c3e8b0d0e4b3e5e1a2c3d4e5f6a7b8c9"))  ; optional commit
   ((channel . "capsa")
    (pin . "70f01d2f8ae7e273aa7780007c3cdea755532aeb")))
  (substitute-services
   ((name . "official")
    (url . "https://ci.guix.gnu.org")
    (kind . official))
   ((name . "lan-cache")
    (url . "http://cache.example.net")
    (kind . builder)
    (key . "cache.example.net.pub")))
  (tls-certificates . ("ca.pem")))    ; PEM files or paths; trusted by the live
                                      ; environment and installed into the target

 (storage
  (mode . simple)                   ; simple | lvm | existing
  (disk . "/dev/nvme0n1")
  (erase . #f)
  (table-type . gpt)                ; gpt (default) | msdos
  (esp-size . 1024)                 ; MiB; the ESP (EFI) or BIOS Boot partition
  (swap-size . 0)                   ; MiB; 0 means no swap partition
  (root-size . 0)                   ; MiB; 0 means the rest of the disk
  (filesystem . "ext4")             ; any name in the capability table
  (options . "noatime")             ; mount options for /
  (encryption (mode . luks)         ; LUKS1 — GRUB must read the root at boot
              (name . "cryptroot")
              (passphrase . "…"))   ; never written to the declaration
  (mounts                           ; additional disks and their mount points,
   ((device . "/dev/sdb")          ; each written only under its own erase flag
    (erase . #t)
    (table-type . gpt)
    (partitions
     ((mount-point . "/gnu")        ; / /home /data /gnu or any absolute path
      (size . 0)                    ; MiB; 0 means the rest of the disk
      (filesystem . "btrfs")
      (options . "compress=zstd:3,noatime")
      (gnu-directory . #f)          ; #t: this partition's gnu/ is the /gnu below
      (subvolumes                   ; btrfs only; created and declared
       ((name . "home") (mount-point . "/home")))))))
  (data-volumes . ()))              ; never formatted unless erase? is #t per volume

 (boot
  (bootloader . grub-efi)           ; grub-efi | grub-bios | extlinux | u-boot | none
  (target . "/dev/nvme0n1")
  (kernel . linux-libre)
  (extra-kernel-arguments . ("console=ttyS0,115200"))
  (timeout . 5)                     ; -1 waits indefinitely
  (default-entry . 0)                ; non-negative menu index
  (update-nvram . #t)                ; EFI: #f uses the removable path; BIOS ignores it
  (terminal-outputs . (console serial))
  (terminal-inputs . (serial))
  (serial-unit . 0)                 ; ttyS0; both are needed before GRUB talks
  (serial-speed . 115200))

 (network
  (management . dhcp)               ; dhcp | static
  (kind . wireless)                 ; ethernet | wireless
  (interface . "wlp1s0")
  (security . wpa-psk)              ; none | wpa-psk | wpa-eap
  (ssid . "ExampleNet")
  (passphrase . "[REDACTED]")       ; used during installation only by default
  (persist-credentials . #f))       ; explicit #t stores a root-only keyfile

 (users
  ((name . "alice")
   (groups . ("wheel" "audio" "video"))
   (ssh-keys . ("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRQ5qo7QqONl9NTwcIQD6Pm0xZMTtmgdPdtWVVarZBT alice@workstation"))))

 (desktop
  (environments . (gnome sway)))     ; system services and package sets

 (software
  (package-groups . ())
  (extra-packages . ())
  (manifest . #f))

 (files                             ; written into the target after install
  ((source . "ca.pem")              ; content, or a path, or a URL
   (destination . "/etc/ssl/certs/site.crt")
   (owner . "root:root")
   (mode . "0644")))

 (scripts
  (pre-install . "pre.sh")          ; run in the live environment, before writing
  (post-install . "post.sh")))      ; run inside the target, after the declaration
```

`table-type` is a choice, not a hint.  UEFI firmware finds its loader through a
GPT entry, so `grub-efi` with `msdos` is refused; an LVM target is prepared with
GPT (the layout reserves a BIOS boot partition or an ESP before the physical
volume) and `msdos` is refused there too.  BIOS accepts either: on GPT it uses
a 1 MiB BIOS boot partition, on msdos it embeds GRUB in the gap after the MBR.

Rules:

- Unknown keys are an error, not ignored. Silent acceptance of a typo is how an
  unattended install ends up different from what the operator reviewed.
- **Every refusal happens before a disk is written.** A value the declaration
  cannot express is rejected while the answers are read, with the reason
  attached to the key that carried it.
- `software.package-groups` names the installer's bundled package groups.
  Each package group is a Guix manifest file the machine can also consume on
  its own with `guix package -m <file>`; an unknown name is an error, and the
  group's packages are added to the named packages in
  `software.extra-packages`.
- `software.manifest` is an optional path to a declarative package list in
  Guix manifest form: `(specifications->manifest (list "hello" "git"))`.
  Specify the key at most once. Before running a pre-install script or
  preparing the target, Gradus reads the list as data and resolves each
  specification. It never evaluates the form. It adds the package
  specifications after the package groups and `software.extra-packages`, in
  list order. Relative paths are resolved from the installer's working
  directory, not the answer file's directory. The generated declaration
  contains the specifications, including any version and output suffixes,
  and does not depend on this file after installation.
  Arbitrary Scheme manifests are not accepted.
- `network.kind` distinguishes an Ethernet connection from a wireless one,
  taking `ethernet`, `wireless`, `bond` or `bridge` — the kinds the page's
  detection reports. It defaults to `ethernet` when omitted. `network.security`
  selects `none`,
  `wpa-psk` or `wpa-eap`; a wireless connection with security needs an SSID.
  A WPA-PSK passphrase and an EAP password are secret answer values: they are
  used by the live installer but are never put in `/etc/config.scm`, the Guix
  store, a command line or the installation transcript.
- `network.name-servers` belongs to static addressing. A headless target on
  DHCP gets its resolver from the lease and the generated
  `dhcpcd-service-type` has no DNS setting, so a server list on a DHCP
  connection is refused rather than read and dropped.
- `network.persist-credentials` defaults to `#f`. With `#f`, credentials are
  live-only and are discarded after the installation; a target profile that
  needs to exist contains no secret and asks for it again. With explicit `#t`,
  Gradus writes the selected NetworkManager connection profile beneath
  `/etc/NetworkManager/system-connections/`, owned by root and mode `0600`,
  so the target can reconnect without prompting. The review shows which
  policy was chosen, but never shows the secret itself. Persisting requires a
  desktop profile, because NetworkManager is what reads that profile; a
  headless target serves its connection through `dhcpcd` or
  `static-networking` and refuses `#t` rather than leaving behind a file no
  service reads.
- For `wpa-eap`, `network.eap` carries the EAP method, identity, optional
  anonymous identity, password or client certificate and the CA certificate
  choice. A CA value of `#f` is allowed only with the explicit warning that
  the authentication server's identity is not verified. The same persistence
  policy applies to the EAP password; certificate paths are written only as
  NetworkManager keyfile references and are not copied into the declaration.
- `desktop.environments` names the environments the official Guix installer
  offers: `gnome`, `xfce`, `mate` and `plasma` arrive as system services,
  `icewm`, `openbox`, `awesome`, `i3`, `ratpoison`, `exwm` and `sway` as
  package sets. An unknown name is an error, and so is an unknown key inside
  `desktop`. The profile must agree with the choice: environments require
  `desktop` or `custom`, and `desktop` without an environment is an error.
- Every key is optional except `schema-version`, `profile`, `storage` and
  `users`; omitted keys take documented defaults.
- `erase` defaults to `#f`. A data volume is never formatted implicitly; each
  volume carries its own `erase?` flag, and each disk in `storage.mounts`
  carries its own `erase` — one consent never covers two disks.
- `boot.timeout` defaults to 5 seconds. Zero boots immediately; -1 waits
  indefinitely. In older answers `boot.stop-at-menu` set to `#t` overrides
  the timeout with -1. A missing or false flag leaves the timeout unchanged.
- Gradus accepts `boot.keep-generations` in older answers and warns that the
  count has no effect. It neither limits the menu nor enables automatic
  upgrades or deletion of system generations.
- With `bootloader` set to `none`, the declaration includes `(bootloader #f)`
  because the field has no default. Gradus passes `--no-bootloader` to
  `guix system init`, leaving the existing bootloader untouched. The review
  warns that the machine will not boot unaided.
- A substitute service's `kind` decides whether a key is required. `mirror`
  serves official store paths signed by their original builders and needs no new
  key; `builder` signs its own artefacts and must carry one.
- `network.interface` is a kernel interface name: at most 15 characters, no
  whitespace and no `/` or `:`. It is written verbatim into a NetworkManager
  keyfile and onto the `wpa_supplicant` command line, so a name that could carry
  a newline would inject a keyfile setting rather than name a device.
- Values not written by the installer are not read back: the answer file is the
  operator's, and the installer never rewrites it to match.
- The renderer is deterministic: the same answer file and the same profile at
  the same version produce the same declaration.
- Encryption is refused where the installer cannot honour it, before anything
  is written to a disk: with `lvm` storage, and together with a swap partition
  (the swap would be plaintext outside the container). The passphrase is used
  to format the container and is never written to the declaration; the
  declaration carries the container's LUKS UUID, which is the only form GRUB
  can unlock. A declaration without that UUID is not written.
- `storage.mounts` entries name mount points, not partitions. A mount point
  that is not absolute, or that would shadow a parent of another declared mount
  point, is an error.
- `gnu-directory` marks the one partition or data volume whose `gnu/`
  subdirectory is the system's `/gnu`. It is how a disk that carries other
  trees as well — projects, caches, containers — also carries the store,
  instead of the store taking a whole partition of its own. The mark is the
  only thing the operator writes: the arrangement it names is derived, and
  derived the same way every time, because getting the order wrong is an
  unbootable machine rather than an ugly one. The marked volume is mounted at
  its own mount point, the same device is then mounted at `/gnu` so the
  bootloader can find the store, and the device's `gnu/` directory is then
  bound over `/gnu` — the first two as boot file systems, in that order, and
  the bind after them. The mark is refused on the entry whose mount point is
  already `/gnu`: that is the direct layout, and it needs no mark. A second
  mark is refused too — one system has one `/gnu`. On a partition the
  installer formats, the mark creates `gnu/`; on an adopted volume it reuses
  the `gnu/` already there, and creates only that directory if it is missing.
  An adopted volume is never formatted either way. The partition's root also
  carries a `store` symlink to `gnu/store`: the bootloader reads the device
  directly, without the bind, and Guix's GRUB generator strips the `/gnu`
  mount point from the kernel path — so the file it looks for is `/store/…`
  on that device, and only the symlink makes that path exist.
- `scripts` are executed, not interpreted by the installer: `pre-install` runs
  in the live environment before the target is written, `post-install` runs
  inside the target after the declaration is installed and before it is
  unmounted. `--dry-run` runs neither. A non-zero exit stops the installation
  and is reported as the script's failure, not as an installer error.

### 4.1 Sources and trust

The installer never adds a source of its own. The source list in the answer file
is used in the order written, both in the live environment and in the target's
`guix-configuration`.

Signature checking is never relaxed. A mirror accelerates; it does not vouch.
The keys authorised for the live environment are the same keys written into the
target, so a key that is only present during installation does not silently
disappear at the first boot.

A `tls-certificates` entry is trusted for the duration of the installation and
kept on the target, so that the first fetch on the new system succeeds too.
Certificates are read from a file or a path — never fetched over the
connection they are meant to authenticate.

The mechanism is a PEM bundle built by concatenation: the certificates this
host already trusts, followed by the ones the answer file names. The installer
needs no tool to build it — no `openssl rehash`, which `nss-certs` itself uses
only at build time, and adding a run-time dependency to the installation medium
to save one file copy is not a trade worth making. A source that is not a
certificate is refused before the bundle is written, and so before anything is
fetched with it.

The bundle lands in `/etc/gradus/ca-certificates.crt` on the target — a
directory the installer already owns, never `/etc/ssl`, which the system profile
owns. `SSL_CERT_FILE`, `GIT_SSL_CAINFO` and `CURL_CA_BUNDLE` are pointed at it:
in the live environment for the duration of the installation, and in the
target's `guix-configuration` afterwards. `GIT_SSL_CAINFO` is the variable git
reads and refuses to work without, and the same three are the ones Guix's own
services set. That the chain holds end to end can only be shown on the
installation medium, not on a developer host — test T13 measures it.

A channel is named, not pointed at a file: the installer writes the channel file
Guix reads.  A name that is not a URL is resolved against the distribution's own
vocabulary, and an unknown name is passed through rather than guessed into a
URL — a wrong guess is a channel that silently does not build.

`pin` is a commit, not a branch: the installer refuses a branch name because
"the latest" is what a target is supposed to stop being.  A channel without a
pin follows its default branch.

The channels are applied to the live installation environment with
`guix pull -C` before anything is installed — `guix system init` takes no
channel option, so a package the declaration asks for can only come from a
channel that is already there.  The installer writes the channel file to
`/etc/gradus/channels.scm` on the target and records the commit each channel
resolved to in provenance; it never rewrites the file afterwards.

## 5. Artefacts

On the target, after a successful installation:

| Path | Content |
|:--|:--|
| `/etc/config.scm` | The exact `operating-system` declaration that was installed |
| `/etc/gradus/answers.scm` | The answers used, or a statement that `--config` mode was used |
| `/etc/gradus/provenance.scm` | Installer version, contract version, Guix revision, UTC timestamp |
| `/var/log/gradus-install.log` | Full transcript — falls back to `/tmp/gradus-install.log` when `/var/log` is read-only, as it is on the live medium; the path in use is the one the run reports |

`/etc/config.scm` is byte-identical to the file that was reviewed: no
reformatting, no regeneration after the fact. Provenance exists so that "what is
on this machine" and "what was requested" can be compared without guesswork.

The declaration and the answers may also be saved to removable media from the
review page. Saving is how a reviewed configuration leaves the installer and
reaches a repository.

## 6. Guarantees

1. **Nothing is written without consent.** A device carrying a file system is
   refused unless `--erase` names it, and the confirmation repeats the device
   name and its size.
2. **An existing file system is left alone.** A data volume with `erase? = #f`
   is mounted, never prepared. This is how a reinstall preserves data.
3. **The declaration is the artefact.** What is installed and what is stored on
   the target are the same file, byte for byte.
4. **Refusals precede writes.** Every check that can fail runs before the first
   byte reaches a disk.
5. **Failure reports the state of the target as it is**, not as it was intended
   to be.

## 7. Exit status

| Code | Meaning |
|:--|:--|
| 0 | Success |
| 1 | Usage error |
| 2 | Validation error in the configuration or answer file |
| 3 | Target unsuitable (mounted, missing, too small, live medium, insufficient privileges) |
| 4 | Installation failed |
| 5 | Interrupted by the operator |

A failure of a script declared in `scripts` is an installation failure: exit 4,
with the script's own status and output in the report.

After exit 3 or 4, the installer reports exactly which step failed and what is
currently on the target. It does not attempt an automatic repair.

## 8. Non-guarantees

- No resume of a partially written disk in v1. A failed installation is
  re-attempted from the beginning; the operator is told what state the target is
  in.
- No migration or upgrade of an installed system.
- No post-install configuration. That is `guix system reconfigure`'s job.
- No rollback of an activation performed on a running live system. The installer
  installs; it does not mutate a running system.

## 9. Compatibility and versioning

- **Contract version** changes only when an existing caller would break:
  option removal, answer-file key removal, artefact path change, altered
  guarantee. Product major version follows the contract major version.
  Adding an optional answer key — including every key schema version 2 adds —
  is not a break: a version-1 file stays valid.
- **Product version** is SemVer. Adding a page, an optional answer key or a
  target architecture is a minor bump.
- The answer file declares its own `schema-version`; the installer refuses a
  schema it does not implement rather than ignoring unknown fields.
- Supported Guix System: the current stable release at the time of the product
  release, recorded in `/etc/gradus/provenance.scm`.
