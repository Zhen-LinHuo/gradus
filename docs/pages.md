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

Rule 2: **the operator installs what they have seen.** Nothing is applied that
could not be reviewed first: the installation settings screen shows every value
that will be written, and the rendered declaration is one click away from it.
There is no path to `install/run` that skips both.

Rule 3: **a value the declaration cannot express is refused on the page that
would collect it**, with the reason stated there. The page never collects a
value it cannot honour.

Rule 4: **a setting has exactly one owner.** Every value is collected on one
page, and it is that page — not a summary, not the settings screen, not a
second front end — that defines its shape and its validation. Two places
writing the same value is how they end up disagreeing.

## Steps and pages

The wizard has two layers, and separating them is what makes a reviewable
proposal possible:

- A **step** is what the operator sees in the sidebar. There are three:
  `Language`, `Installation Settings`, `Install`.
- A **page** is a reachable editing screen. There are eight, and all of them
  hang beneath *Installation Settings*.

```
Language
Installation Settings  ──┬── Localisation ─┐
  (summary of every      ├── Source        │
   setting, each block   ├── Desktop       │  each opens from its block
   with change…)         ├── Storage       │  and returns here
                         ├── Boot          │
                         ├── Software      │
                         ├── Network       │
                         └── Users ────────┘
  [ View declaration ]   ── the rendered config.scm, read-only
  [ Install ]
Install
```

Rules that follow from this shape:

- **`Installation Settings` is the proposal and the review.** It is the same
  screen: the operator reads the whole configuration there, opens whatever
  they want to change, and confirms by pressing Install. There is no separate
  review step, because a summary one has to walk through nine pages to reach
  is not a summary.
- **Going from the settings screen into a page needs no answers**; going back
  returns to the settings screen, never to the page before it. The pages are
  therefore not a sequence at all — the order they are listed in is the order
  they are *offered*, not a path that must be walked.
- **The settings screen has no Next.** Its only forward action is Install,
  which is what "confirm" means here.
- **A page reached from the settings screen is required, not optional**, in
  one specific sense: a page whose values are unknown is listed as
  `not set` rather than as a default, and Install is refused until it is
  answered. Values that have defaults are never "unknown" — the default is
  the answer until the operator says otherwise.

The console front end walks the eight pages as a linear sequence and shows the
rendered declaration as its last screen. It is a different view of the same
model, not a second model: the pages, their defaults and their validation are
identical. Making the console follow the same three-step shape is a later
question, deliberately deferred — the hub is a way to present a proposal, and
the console's linear walk already shows one at the end.

## Controls

A page is described as a list of **controls**. A control is data, not a
widget: the same list renders in the console, in the browser and in
anything else, and a front end chooses the widget for the kind it is given.
The kinds below are the whole vocabulary; a page that seems to need another
one is a page that has not been thought through.

| Kind | Carries | Front end must provide |
|:--|:--|:--|
| `text` | one line | an input; the current value is the default |
| `secret` | one line, not echoed | an input that masks what is typed, and never writes the value into the transcript, a log or the DOM's text |
| `menu` | one choice from `options` | a list; the whole list, never a sample, because a truncated list is how an operator picks the wrong value |
| `check` | one boolean | a switch; the answer is `yes`/`no` |
| `multi` | any number of `options` | a list with independent toggles |
| `table` | columns, rows, and the actions the page allows | a table with those columns and one button per action; see below |
| `action` | nothing; a thing to do | a button labelled with the control's `label` |
| `note` | nothing; a thing to read | static text, not editable |
| `section` | nothing; a heading for the controls that follow | a subheading; values still travel in control order |
| `summary` | a heading, key/value rows, and the page that owns them | a block whose rows are read-only and whose heading carries a **Change** action opening that page; see "The summary block" |

Values travel in control order, and every control's value has a defined
shape on the wire — a single string, except `table`, which travels as rows,
and `summary`, which carries no value at all (it is a view of values other
pages already own).

### Sections

A page with more than about six controls groups them under **sections**: a
heading, and the controls that follow it. A section is a *label on a run of
controls*, not a container with its own value — the values still travel in
control order, so `page-apply` is unaffected and a section cannot change what
an answer means.

The rule for grouping is the operator's mental model, not the data model: a
page groups what is decided together. The storage page therefore has
*system disk*, *mount points* and *erase consent* as separate sections even
though all three land in one `(storage …)` alist.

A control whose kind is `section` and whose value is its heading text opens a
run; a page ends any open run when it ends. Two consecutive sections with no
controls between them are a page-structure mistake, not a rendering case.

### The summary block

The installation settings screen is a list of `summary` controls, one per
page that has answers worth showing. A summary carries:

- a **heading** — the page's title;
- **rows**, each a key and a rendered value, in the order the page decides;
- the **page** it belongs to, which its **Change** action opens;
- optionally **read_only**, for a block the front end must show but not let
  the operator open (a value that came from the live environment and cannot
  be changed, for instance).

A summary row's text is produced by the page that owns the value, through the
same function in both front ends — the browser and the console must never
disagree about what a setting reads as. A page that cannot summarise itself
shows its raw answers, which is a signal that the page is not finished, not a
feature.

The screen also carries two actions that belong to no page: **View
declaration**, which shows the rendered `config.scm` read-only, and
**Install**, which is the only way forward.

### Tables

A table is the primitive behind every repeated decision: partitions and
mount points, substitute services, NTP servers, additional files, SSH keys.
Modelling any of them as free text is what this section exists to stop — a
text blob cannot be validated per row, cannot be reordered, and cannot be
summarised later.

**A table is a list, not a form.** It shows the few columns that identify a
row — the ones an operator scans to decide *which* row they care about — and
nothing else. Everything that configures the row belongs to the row's
**detail page**, opened by the row's `edit` action. This is the shape YaST and
Agama use for the same reason: a connection has ten settings and a partition
has fifteen, and a fifteen-column table is a wall nobody reads. A table that
needs a horizontal scrollbar is a table that has absorbed a detail page.

| Where | What belongs there |
|:--|:--|
| Table row | identity: the interface, the mount point, the server name — plus at most two or three values an operator compares across rows (method, size, kind) |
| Detail page | everything else: addresses, gateways, DNS, credentials, EAP method and identity, per-disk consent |

A `table` control therefore carries:

- **columns** — the identifying ones, each with a name, a kind (`text`,
  `menu`, `check`) and, for `menu`, its options;
- **detail** — the columns the row's detail page collects, same shape. A table
  with no detail collects everything in its columns;
- **rows**, in the order the page shows them, each cell a value shaped as
  its column's kind — **summary cells first, then detail cells**, so one row
  is always the whole record;
- **row-actions**: which of `add`, `remove`, `up`, `down`, `test`, `edit` the
  page allows. `edit` opens the detail page for the selected row; a table
  with detail columns offers it, a table without them does not.

The **detail page** behaves like a page inside the page: it shows only that
row's detail fields, it applies them when the operator is done (not on every
keystroke), and it has Cancel, which leaves the row as it was. Moving to
another wizard step from an open detail page is refused by the front end
rather than silently discarding the edit — the same rule as any other form.

**Row order is data** (see below), so a table's order is never a display
preference, and a detail page never reorders anything.

The table's **row order is data**. For substitute services and NTP servers
the order is the order they are tried in; for mount points it is the order
they are mounted in; for additional files it is the order they are written.
Reordering is therefore a real edit, not a display preference.

Three rules keep a table honest:

1. **Validation is per row, and names the row.** A refusal says which row
   and which cell, with the reason, on the page that owns the table — never
   after the declaration is built. Rule 3 above applies per cell.
2. **A summary table is not editable.** Where a page shows the consequence
   of other values (the resulting mount table, the partition layout), it is
   rendered from the answers and offers no row actions; Review is where
   such tables are read.
3. **An empty table is a value.** "No additional NTP server", "no extra
   file", "no authorised key" are legitimate answers and appear as an empty
   table with its `add` button, not as a missing control.

### Progress and the end of the run

The install page reports what it is doing, because a page that says nothing
for half an hour is indistinguishable from a page that has failed:

- **stage**: one of `idle`, `preparing`, `installing`, `done`, `failed`;
- **percent**: optional, and honest when present — a stage that cannot know
  its fraction reports none rather than a guess;
- **transcript**: the tail of the install log, appended as it grows, so the
  operator reads the same lines the log file holds;
- **log location**: stated on the page, so the transcript can be read in
  full elsewhere when it matters.

When the stage becomes `done` the page stops collecting and shows the
**finish** state — what was installed, where, and what to do next:

- `done`: what was installed and where, and a **Reboot** action that is the
  only control left;
- `failed`: the failing step, the transcript and the exit status, with
  **Reboot** and **Retry** — never a silent return to an earlier page.

The finish state is a page like any other: it is reached because
`install/run` finished, and no front end may decide for itself that the
work is over.

## Page sequence

| Step | Page | Collects | Defaults |
|:--|:--|:--|:--|
| Language | Localisation | interface language | live environment's language |
| **Installation Settings** | *(the proposal: every page below, summarised)* | — | — |
| ↳ | Localisation | territory, keyboard layout and variant, timezone, NTP policy and servers | live environment's locale, NTP as daemon |
| ↳ | Source | channels file, substitute services (name, URL, kind, key), proxy and `no_proxy`, TLS certificates to trust | official channels, official substitutes, no proxy, system certificates only |
| ↳ | Desktop | desktop environments (multi-select) | none — headless |
| ↳ | Storage | system disk, partition table type, scheme, sizes, root file system and mount options, encryption, swap; additional disks with their own consent and partitions; data volumes | no disk selected; erase off; GPT; `/` on ext4 |
| ↳ | Boot | bootloader (including `none`), target, kernel, extra kernel arguments, menu policy, serial console, NVRAM policy | GRUB EFI on the ESP, timeout 5, no serial console, NVRAM updated |
| ↳ | Software | profile (derived), package groups, extra packages, manifest file | headless base |
| ↳ | Network | host name, the connections table (interface, DHCP or static addressing, wireless, 802.1X, role), proxy and `no_proxy` | every interface with carrier probed by DHCP; the detected lease becomes the default |
| ↳ | Users | root policy including SSH login, user accounts, groups, SSH keys | one administrative user, root login disabled |
| Install | — *(progress, transcript, finish state)* | — | — |

Two further things live on the **Installation Settings** screen and belong to
no page: **View declaration** (the rendered `config.scm`, read-only) and the
**Install** action itself.

`--config` mode replaces every page with a single validation step and goes
straight to Install.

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
logs cannot be compared with anyone else's. The server list is a **table**
with one column (`Server`), row-actions `add`, `remove`, `up` and `down`,
and it defaults to the standard pool; an operator on an isolated network
sets `off` or names their own server rather than waiting for a timeout. The
row order is the order the servers are tried in, so `up`/`down` are edits to
the answer, not to the view.

### 2. Source

The page the official installer lacks. It collects:

- an ordered list of **channels**, each with a name (or a repository URL) and an
  optional commit to pin it to — collected as a **table**, not a file path: the
  installer writes the channel file Guix reads. A pin is a 40-character commit,
  never a branch;
- an ordered list of **substitute services**, each with a name, a URL, a kind
  (`official`, `mirror` or `builder`) and, for a builder, a signing key —
  collected as a **table** with four columns (`Name`, `URL`, `Kind`, `Key`),
  where `Kind` is a menu and `Key` is required only for `builder` rows. The
  row-actions are `add`, `remove`, `up` and `down`; the order is the order
  the services are tried in. A row whose `Kind` forbids a key and carries one
  anyway is refused **on that row**;
- a proxy, with `http`, `https` and `no_proxy` values;
- **TLS certificates to trust**, as PEM files or paths.

The same values must reach two places, and the page must show both:

1. the **live** environment, so the installation itself can use substitutes;
2. the **target's** `guix-configuration`, so the installed system keeps using
   them. When `authorize-key?` is true — the default — the target's
   `/etc/guix/acl` cannot be edited after the fact; the key must be in the
   declaration from the start.

One input, two destinations, never two lists.

The page has the shape YaST gives its software repositories, and for the same
reason: a repository list is the one thing an operator edits repeatedly, and
every one of them has a name, an address, a kind and its own trust. Four
tables, each with the actions it needs, and nothing hidden behind a text box:

| Table | Columns | Row-actions |
|:--|:--|:--|
| Substitute services | `Name`, `URL`, `Kind`, `Key` | `add`, `remove`, `up`, `down`, `test` |
| Channels | `Channel`, `Pin`, `Resolved` | `add`, `remove`, `up`, `down` |
| TLS certificates | `Name`, `Source` (`file`/`url`/`media`), `Subject` | `add`, `remove` |
| Extra files for the target | `Source`, `Destination`, `Mode` | `add`, `remove`, `up`, `down` |

`test` is a row-action like the others: it fetches one narinfo through the
configured proxy and reports, **on that row**, whether the source answered —
so a mistyped cache is found here rather than twenty minutes into an
installation. `Resolved` on the channels table is filled by the installer and
is read-only; the operator's `Pin` is never rewritten.

The list is edited in place: add, remove, reorder. Order is visible because
order is the policy — the fastest reachable source goes first.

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

The **virtual terminals** get a font their locale can read: `%base-services`
sets every tty to Guix's default console font, which carries no Cyrillic, so a
machine installed for Russian, Greek, Ukrainian and their neighbours boots to
tofu on tty1. For those languages the declaration names `LatGrkCyr-8x16`, the
same font the official installer chooses; every other locale keeps the default
font untouched.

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

**The page is two levels: disks, then partitions.** A disk is a row in the
first table; its partitions are rows in the second, attributed by the disk's
device name. This is the shape every installer an operator has met uses, and
it is the shape `contract.md` already has — `storage.mounts` is a list of
disks, each carrying its own `erase`, `table-type` and `partitions`.

| Table | Columns (summary) | Row actions |
|:--|:--|:--|
| Additional disks | `Device`, `Erase`, `Table type` | `add`, `edit`, `remove` |
| Partitions | `Device`, `Mount point`, `File system`, `Size` | `add`, `edit`, `remove`, `up`, `down` |

The disk row's **detail page** carries the device, its consent and its table
type; the partition row's carries the mount point, file system, size, options
and — for btrfs — its subvolumes. Editing a partition is a page, not a cell:
a partition has as many settings as a connection, and the argument is the same
one that makes the network page a list (see "Tables").

A disk appears in the partition table only because a partition names it; a
disk with no partitions is a disk the operator has not finished. The page says
so rather than hiding the disk.

A second disk is added by naming it, consenting to write it, and giving its
partitions mount points. The page offers four **presets** for those mount
points and accepts any other absolute path:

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

**A mount point other than `/gnu` can hold the store too.** A disk that is
already going to carry `/data` — projects, caches, containers — need not give a
partition up to the store as well: its `gnu/` subdirectory can be the system's
`/gnu`. The partition editor offers this as a checkbox, **"place the `/gnu`
directory under this partition"**, and it is never pre-selected: what the disk
already contains is information, not consent.

The hint under the checkbox says what will happen, and it changes with the two
states the pair can be in:

| Checkbox | The partition already has `gnu/` | The hint reads |
|:--|:--|:--|
| off | no | — |
| off | yes | *a `/gnu` directory was found under this partition* |
| on | no | *will create the `/gnu` directory and its subdirectories under this partition* |
| on | yes | *will reuse the existing `/gnu` directory under this partition* |

The same checkbox appears on a data volume, where reusing what is already
there is the usual answer.

That box is the whole of what the operator writes. Everything else the layout
needs — the volume mounted at its own mount point, the same device mounted at
`/gnu` so the bootloader can find the store, and the device's `gnu/` directory
bound over `/gnu` — is derived, in that order, every time: the order is what
makes the machine boot, so it is not something an answer file gets to vary. The
mark is refused where the mount point is already `/gnu` (that is the direct
layout above), and refused a second time — one system has one `/gnu`.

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
The page offers the layout as a list and **shows the resulting mount
table**: an editable table of mount points (`Mount point`, `File system`,
`Size`, `Encrypt`), row-actions `add`, `remove`, `up`, `down`, plus a
read-only table of what the answers will actually produce. The two are
different objects and must not be confused: the editable table is where
decisions live, the read-only one is the consequence, and only the former
carries buttons.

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
arguments, menu behaviour and the serial console.

Non-negotiable behaviours:

- **`none` is a value.** Choosing it installs no bootloader and leaves the
  existing one untouched. The page states that the machine will not boot
  unaided; it does not refuse the choice.
- **Extra kernel arguments are listed, not concatenated silently.** A headless
  machine needs `console=ttyS0`; a workaround may need one more parameter. The
  full resulting line is shown on the review page.
- **Menu behaviour is explicit**: boot immediately, count down (5 seconds by
  default), or wait indefinitely for a selection.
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

A package-group selection plus free-form package names plus an optional
declarative package-list manifest in the form
`(specifications->manifest (list "hello" "git"))`. The file is read as data,
not evaluated; arbitrary Scheme manifests are not accepted. Relative paths are
relative to the installer's working directory. The installed declaration
contains the selected package specifications and no longer needs the file.
It is deliberately **not** a catalogue browser: Guix has tens of
thousands of packages, and a picker that pretends to rank them is worse than
a text field with completion. Installing a specific package is a job for
after the installation, in the declaration, where the whole toolchain for
finding one already exists.

**Package groups are not patterns, and the difference is stated.** openSUSE's
patterns are first-class objects: a pattern owns its name, its summary, its
category, its icon, its dependencies, and it can express "one of these",
"recommended", "conflicts" and per-product variations. Guix has no such
object — it has packages and package specifications. So a *package group*
here is a curated list of package names, versioned with this repository,
which **imitates the idea of a pattern without yet reproducing it**: it
cannot recommend, conflict, or vary by product, and it does not appear as an
object in the installed system. The page says as much, so an operator who knows
patterns knows what they are getting.

**The profile is derived, not chosen.** It records how much of a desktop the
installation carries, and it is a function of what the operator picked:

| Situation | profile | What it changes |
|:--|:--|:--|
| no environment chosen | `headless` | base packages; the installer's own DHCP/static networking |
| at least one environment chosen | `desktop` | the base plus the desktop services, fonts and NetworkManager |
| the operator turns on **custom** | `custom` | nothing is added automatically; the package groups and extra names decide everything |

So the page shows the profile as **read-only text with an explanation**
("this is a desktop because you chose GNOME"), and offers one switch: *custom*,
for the operator who wants to control the package list by hand. It is not a
second place that can disagree with the desktop page — Rule 4 — it is a view
of that decision, plus an escape hatch.

**X is a consequence, not a checkbox.** Whether the target needs an X server
follows from the environments chosen: `gnome` brings its own (Wayland with an
X compatibility layer), `sway` is Wayland and needs no X at all, and `i3`,
`openbox`, `icewm`, `ratpoison` and `exwm` need an X server and its keyboard
configuration. The page therefore:

- adds the X service and the X keyboard configuration **only** when a chosen
  environment requires it — a pure-Wayland target must not be given an X
  server it will never start;
- offers `xorg-server` as an ordinary **extra package** for an operator who
  wants X applications without a desktop environment. That is the only case
  where X is genuinely a choice.

The groups cover the rest: a desktop group carries the compositor, the
terminal and the launcher its environment expects, so choosing "sway" gives a
working Wayland session rather than a bare compositor.

The resulting `operating-system` is shown on the review page, and a profile
that cannot be expressed as a configuration is a bug in the profile.

### 7. Network

The page starts from what the machine actually has, not from what an
interface is usually called. **Probe first, then show**:

1. **Interfaces** are enumerated from the system (`/sys/class/net`, skipping
   loopback and the interfaces the live environment itself created), each with
   its name, its kind (`ethernet`, `wireless`, `bond`, `bridge`) and its
   **carrier state** — cable in or out, associated or not. An interface with
   no carrier is shown as such and is not offered as the management interface
   until the operator overrides it.
2. **Addressing is detected.** If an interface already has an address — from
   the live environment's DHCP, from a kernel command-line `ip=` argument, or
   from a config the operator booted with — the page shows it as the detected
   state, with its lease and DNS, rather than silently proposing DHCP again.
   The operator can accept the detected configuration, or edit it.
3. **Automatic configuration is attempted before the page is shown.**
   Interfaces with carrier are brought up with DHCP; the page reports, per
   interface, whether a lease arrived and what it was. This is what makes a
   network installation possible on a machine whose address nobody typed in,
   and it is the state YaST and Agama both start from.
4. **The page never blocks on a timeout it could avoid.** A machine with no
   DHCP server is a normal case (an isolated switch, a lab cable): the
   detection ends, the page says no address arrived, and static input is one
   field away.

The network model is a **list of connections**, not a single management
interface — the same shape YaST and Agama use, because a machine may have two
wired ports, a wireless card and a bond, and the install may target more than
one of them. A connection is a table row:

| Output | Columns | Row-actions |
|:--|:--|:--|
| Connections | `Interface`, `Kind` (`ethernet`/`wireless`), `Method` (`auto`/`static`/`disabled`), `Security` (`none`/`wpa-psk`/`wpa-eap`), `SSID`, `Passphrase`, `Remember credentials`, `Address`, `Gateway`, `DNS` | `add`, `remove`, `up`, `down`, `test` |

- `Method = auto` is DHCP, and its `Address`/`Gateway`/`DNS` cells are
  **filled from the detection** and are read-only — they are what the lease
  gave, not fields to type in.
- `Method = static` requires an address in CIDR form and a gateway; its cells
  are editable and refused **on that row** when inconsistent (the per-row rule
  from Controls).
- `DNS` belongs to `Method = static` for the same reason: the target's `dhcpcd`
  takes its resolver from its own lease, so a server list collected on a DHCP
  row would be this machine's answer, not the target's. A DHCP row shows what
  the lease gave, read-only, and contributes no name servers to the answer.
- `Method = disabled` keeps the interface out of the target's configuration.
- One connection is marked as **the management connection** (the one the
  installer's own web UI is reachable on); it cannot be removed while the
  session depends on it, and the page says so.
- `test` re-runs the detection for that row and reports the result there.

**Wireless** is a column set rather than a separate page: `Wireless SSID`,
the passphrase as a `secret` cell, and a `Remember credentials` check. The
check is off by default. When it is off, the passphrase lives for the live
session and is discarded; when it is on, the target receives a root-only
NetworkManager profile with mode `0600`. A wireless interface with no association is shown with its
available networks as the `SSID` cell's menu options when the kernel exposes
them.

#### Networks that authenticate with more than a passphrase

A network that asks for a personal passphrase is the easy case, and it is not
the only one. Three others must be covered, because an installer that cannot
join them cannot install anything — and because the machines this installer
is first used on sit behind exactly these.

**802.1X (EAP).** Wired or wireless, the identity is checked by a RADIUS
server, not by a shared key. The connection row grows a `Security` cell whose
menu offers `none`, `wpa-psk` and `wpa-eap`; when it is `wpa-eap` the row
opens a sub-table of its own:

| Field | Values |
|:--|:--|
| EAP method | `PEAP`, `TTLS`, `TLS`, `PWD` |
| Inner method (PEAP/TTLS) | `MSCHAPv2`, `GTC`, `PAP` |
| Identity | the outer identity the server sees |
| Anonymous identity | optional, when the realm must not learn the user |
| Password or client certificate | a `secret`, or a certificate chosen from the TLS table on the Source page — never a path typed twice; the password follows `Remember credentials` |
| CA certificate | from the same table, or **`none` — with the page stating plainly that the server's identity is then unverified** |

The last row is the one that matters. An operator on a network with a
self-signed RADIUS server can join it, and the page says what that costs
instead of hiding the choice or refusing to proceed. What the page must never
do is *silently* accept any certificate: the risk is stated once, in the row
that carries it.

**Captive portals.** The interface gets a lease, names resolve, and nothing
else works until a browser signs in somewhere. Such a network cannot carry an
installation, and the honest behaviour is to say so: detection reports a
captive portal — the probe reaches the portal instead of the internet — and
the page states that this network needs a browser sign-in, offers the portal's
address, and lets the operator finish it in the installer's own web UI. What
it must not do is let the operator press Install and learn the truth twenty
minutes later as a substitute timeout.

Detection therefore ends with a **reachability report**, per connection:
*link up / lease obtained / default route / name resolution / substitute
reachable*. The last is the only one that predicts whether the installation
will work, and it is what lets the page say "this network is fine for the
installer" rather than "this network needs something you have not configured
yet".

The **resulting configuration is shown before it is written** — for each
connection, the interface configuration the target will receive — as a
read-only table below the editable one.

**The table is a collection surface, not the answer's shape.** The answer file
and the declaration keep `contract.md`'s single `(network …)`: one management
interface, one method. The table therefore has to say which row *is* that
answer, and it says so explicitly rather than by taking the first one:

- exactly one row carries the management role — the connection the installer
  itself is reachable through, marked in its `Role` cell;
- when the operator changes the role, or removes the marked row, the page
  requires a new row to be marked **before it will continue**. A page that
  silently promoted row two would be choosing a network on the operator's
  behalf;
- rows that are not the management connection are still collected, and are
  written to the target as additional `static-networking` entries when their
  method is `static`. A row with `method = auto` that is not the management
  connection contributes **nothing** to the declaration: `dhcpcd` in the
  target handles every interface with a carrier, and naming one would be a
  value the declaration cannot carry.

That last point is the honest limit of the current schema, and the page states
it: one interface's addressing is expressible, several are not. An operator
who needs two static interfaces is told so on the page, not after the install.

**Host name** is collected here, defaulting to what the live environment has,
and the page states plainly that a host name that was already registered (see
a registration step, when the product has one) cannot be changed afterwards.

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

Authorised SSH keys are collected as text, from a file, or from a URL —
as a **table** with three columns (`Source`, `Where`, `Key`), where
`Source` is a menu of `text`, `file` and `url`, row-actions `add` and
`remove` (order is irrelevant to keys), and the page shows where each key
will be installed — the administrative account or root, according to the
root setting above. An empty table is allowed and leaves password
authentication as the only route, which the page states plainly.

### 9. The settings screen

**This is the proposal, and it is the review.** It is where the operator
confirms the whole configuration and the only place Install can be pressed.
There is no page called "Review": a summary that one must walk nine pages to
reach is not a summary (see "Steps and pages").

The screen shows what will be installed — host name, target, layout, mount
table, bootloader, the network connection, substitutes, packages, accounts
and the system identity — one block per page, each with a **Change** action
that jumps into the page owning those values and returns here. The network
block names the interface, how it is addressed, its security and SSID when it
is wireless, and which credentials policy was chosen — **the policy, never
the secret**: a passphrase or an EAP password is not shown here, or anywhere
else the answers are displayed. Before the target is prepared the
blocks come from the answers; afterwards they are read back from the
declaration, so a hand edit is what the screen shows.

Two groups of settings are edited from here rather than on a page of their
own, because they are not decisions about the machine's shape but about what
happens to it:

- **Additional files** — files to place in the target, each with its source
  (content or URL), destination, owner and mode. This is how a certificate, a
  sysctl drop-in or an SSH key for an existing account reaches the system
  without a page of its own.
- **Scripts** — a pre-install script, run in the live environment before the
  target is written, and a post-install script, run inside the target after
  the declaration is installed and before it is unmounted. Both are shown in
  full before they run, and neither is run by `--dry-run`.

**Install** asks for the erase consent — the default answer is no — and
prepares the target. From that point the declaration file is the truth:
the blocks are read back from `config.scm`. **View declaration** shows the
whole file read-only; **edit declaration** hands it to an editor on the
console. Changing a setting afterwards re-renders the file, which discards a
hand edit — the screen says so while one is present. A file that no longer
reads as a system declaration is reported here and again at the install
confirmation, and cannot be installed.

The complete declaration may also be saved to removable media, together with
the answers that produced it — the artefacts listed in `contract.md` §5,
written to a medium the operator chooses. The console offers the same action
from its review page; both write `config.scm` byte for byte and the answers as
a file this installer reads back.

### 10. Install

A second, explicit confirmation — the default answer is no — names the disk
one last time. From there the page belongs to the install log: the
declaration is built and installed, and the page reports **stage**,
**percent** (when known), the **transcript** and the log's location, as
described under Controls. Because the build happens before the target is
written, a declaration that does not build stops the install before it
reaches the system. On failure the report is the state of the target as it
actually is, not as it was intended to be, and the page offers **Reboot**
and **Retry**. On success it offers **Reboot** alone.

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
