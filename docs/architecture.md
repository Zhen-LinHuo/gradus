# Architecture

Gradus is one installer with many frontends. The core — the answer schema, the
wizard state machine, the storage operations and the install pipeline — knows
nothing about terminals, browsers or screens. A frontend renders the core's data
and feeds it input. The console TUI (`gradus/script.scm --tui`) and the web
front end (`gradus/server.scm` over `gradus/web/`) are both frontends: the
former speaks a terminal, the latter speaks XML over the wizard state
machine, and neither may change the core to do it.

Contract version: **1**. Product version: **0.3.0**.

## Design pattern

The pattern is **model–view–controller over a finite state machine**.

- **Model** — the core's data: the answer schema, the selection models, the
  filesystem capability table, and the pure functions that turn them into a
  declaration. Plain records, no UI imports, one truth for every frontend.
  **Hardware probing belongs here too** — disks, interfaces, carrier state,
  the leases DHCP handed out — because two frontends must never disagree about
  what the machine has. A probe belongs to the core when a wrong answer in one
  frontend would be a wrong answer elsewhere; a frontend that enumerates
  devices itself has taken a decision out of the model and into a widget.
  **A page's summary belongs here as well**: the function that renders a
  setting as the operator reads it is the same function for the console and
  the browser, and it lives next to the page that owns the value, not in a
  front end.
- **View** — the frontends. They render the model and report input; they never
  compute it. The ncurses TUI, the planned web front end and the
  `--config`/`--answers` CLI are three views of the same model.
- **Controller** — the state machines. `wizard.scm` decides which page follows
  which and how far back reaches; `review.scm` decides when a declaration is
  fit to install. They take the view's input, move the model, and hand the view
  a new state to draw.

The FSM half is why "back" is not a stack but a question the state machine
answers with guards. The MVC half is why three frontends can share one truth —
and the rule below is what keeps that true.

## Two layers of navigation

The wizard has **steps** and **pages**, and the distinction is structural
rather than cosmetic:

- `%wizard-steps` in `wizard.scm` is the list of **pages**: the reachable
  editing screens. Every front end walks exactly these.
- `%visible-steps` is the list of **steps**: what a browser shows in its
  sidebar. It is a *presentation* of the page list, and it is allowed to
  collapse several pages into one step.

The settings screen is a page like any other; what makes it a hub is that its
controls are summaries which name the page they stand for. Jumping from it to
a page needs no answers, and going back returns to it — that is a **guard in
the state machine**, not a front-end convention, so the console can adopt the
same shape later without the model changing.

The console currently walks the pages linearly and shows the rendered
declaration last. It is the same model with a different presentation; nothing
in the model knows which presentation is in use.

## Layers

```mermaid
flowchart TB
    subgraph core["core — pure data and pure functions, no UI imports"]
        ANS["answers.scm<br/>answer schema and validation<br/>(raises typed conditions)"]
        WIZ["wizard.scm<br/>page and field state machine<br/>(fields are plain data)"]
        SEL["selection models<br/>(channels, substitutes, proxy,<br/>package patterns, kernel arguments)"]
        FS["filesystem capability table<br/>(one row per supported file system)"]
        OPS["storage.scm · install.scm<br/>render.scm · serialize.scm<br/>review.scm"]
    end
    subgraph fe["frontends — thin clients"]
        TUI["tui.scm<br/>(ncurses)"]
        WEB["web front end"]
        CLI["--config / --answers<br/>(no interaction)"]
    end
    TUI --> WIZ
    WEB --> WIZ
    WIZ --> ANS
    WIZ --> SEL
    WIZ --> OPS
    OPS --> FS
```

The rule that keeps the layers honest: **core modules must not import a
frontend, and a frontend must not reach past the wizard state machine into
storage or install code.** Anything a frontend needs from the core must be
expressible as part of the data contracts below.

## The data contracts of the core

### 1. The answer schema (`answers.scm`)

The single source of truth for what an installation decision is. Keys, types,
required fields and cross-field rules live here. Both frontends and the CLI
validate against it; the validator is the same code.

### 2. The wizard page model (`wizard.scm`)

A page is a list of fields; a field is plain data:

```
(label, kind, value, options)
```

`kind` is one of `menu`, `text`, `password`, `check`, `action`. Defaults,
option lists and per-field validation are data, not code paths in a frontend.
The TUI draws this structure with ncurses; a web frontend renders the same
structure as HTML. When a page needs a new widget, the field kind is added
here first, and every frontend implements it.

### 3. Selection models (`selection.scm`)

Everything the operator *selects* rather than *types* is a core data model,
never a frontend feature:

| model | shape | notes |
|:--|:--|:--|
| channels | ordered list of `(name, url, commit)` | order is authority order; the official channel is always available and never hidden |
| substitutes | ordered list of `(url, kind, key)` | order is preference order — the first reachable server wins; adding a server places it first |
| proxy | `(http, https, no_proxy)` | applied to the live daemon for the install and persisted to the target |
| package groups | curated Guix manifests, see below | the fast path for a sensible base system |
| kernel arguments | preset + free list | offered as keep-default / none / edit |

**Package groups** follow the idea the openSUSE installer calls *patterns*: a named
group of packages that yields a working set of functionality — "internet
gateway", "file server", "console tools" — instead of asking the operator to
know package names. Each package group is a Guix manifest file under a
category subdirectory of `manifests/package-groups` — TW's own organisation,
one directory per category — identified by its file name, so the package
manager consumes it directly
(`guix package -m <file>`) and this installer only reads it: there is no
selection format of the installer's own. The files carry the openSUSE
Tumbleweed pattern of the same name, with packages that have no same-named
Guix package removed and none substituted; `manifests/README` records that
derivation and every pattern dropped whole.

The installed set is `%base-packages` + the chosen profile + the selected
package groups + explicitly named packages, expanded by `render.scm` into one
manifest. The package groups are curated in this repository and versioned with it;
delivering them from a channel instead is a possible later extension, and a
package group arriving as a metapackage in a channel is the variant that would make
the selection visible in the installed closure itself. Per-user software
after installation is the domain of `guix home` and out of scope here.

All five models are consumed by `install.scm` uniformly: changing the
substitute list or the proxy restarts the live `guix-daemon` with the new
settings as a fixed step of the install pipeline, not a special case.

### 4. The filesystem capability table (`fs.scm`)

A supported file system is one row of data, not a set of branches scattered
across modules. The general handling is uniform: prepare creates the file
system with its label, identification reads the label and UUID back, the
mount step addresses the volume by that identification, `render.scm` and
`serialize.scm` declare it, and the boot row states what the bootloader
needs to know.

| question | answered by |
|:--|:--|
| which package provides the tools | `tool-package` |
| how to create it and set its label | `mkfs` tool and label flag |
| how to read back its label and UUID | `identify` command |
| how the mounted source is addressed | `mount-source`: label, UUID or device |
| how it is settled after the last write | `settle` command, or none |
| what the Guix declaration looks like | `declaration` |
| what the bootloader needs to know | `boot-notes` |

Adding a file system is adding a row and running the acceptance matrix in
`docs/testing.md`; no module gains a new special case.

**Settling the target.** The installation does not end when the last file is
written: the target is unmounted and then settled with the tool its own row
names. An ext file system left mounted comes down with its journal unapplied,
stale free counts in the superblock and `orphan_present` still set — flags
GRUB does not understand, so the machine falls into rescue mode claiming
`normal.mod` is missing while the file sits in place. Every row therefore
unmounts; ext2/3/4 additionally run `e2fsck -fy`, which applies the journal
and corrects the superblock. Rows settle with their own checker when they
need one: `btrfs check` is a recovery tool rather than a routine one, and
e2fsck cannot read btrfs or xfs at all. The settle step reads the table — a
checker that does not understand the file system is an error to report, not a
check that passes.

**Known exception — identification on btrfs.** libblkid could not read a
btrfs file system created by current btrfs-progs, whose default on-disk
format (block-group-tree) predates libblkid's parser. The btrfs row therefore
identifies with `btrfs filesystem show`, which reads the superblock natively.
Every other row identifies with `blkid -o export`. Prepare, mount and
declaration code consume the row's `identify` command and never invoke blkid
directly.

### 5. Typed conditions

The core raises structured conditions, never prints. A condition carries a
category and a message:

| category | meaning |
|:--|:--|
| `decision` | the operator's input is incomplete or contradictory |
| `environment` | the machine or the network refuses — a busy or missing disk, a missing tool, an unreachable server |
| `defect` | the installer itself failed |

Frontends render conditions in their own idiom — the TUI below the form that
caused them, a web frontend as an XML `<error>` element. Categories are not exit
codes: the mapping onto `docs/contract.md` §7 follows the contract, not the
category. `decision` exits 2; an `environment` refusal before anything is
written to the target exits 3, one encountered during installation exits 4;
a `defect` exits 4. The CLI entry point applies the mapping, so every
frontend inherits it.

## Where the specification lives

`docs/contract.md` defines what the software accepts and produces;
`docs/pages.md` defines the wizard surface. Code is written from those two
documents. The parts of the specification the software does not implement yet
are listed in the roadmap in `README.md`; this document describes structure,
not progress.

## Cross-cutting invariants

**Secrets.** Passphrases and passwords never appear in a command line, a log
line or the provenance record. The only transport is `with-secret-file`: a
0600 file on `/dev/shm`, passed to the tool by path and removed when the
operation ends.

**Logs.** The core writes the transcript with stage markers (`[1/4]` …
`[4/4]`): `/var/log/gradus-install.log`, or `/tmp/gradus-install.log` when
`/var/log` cannot be written — on the live medium it is read-only. The path
in use is reported, so a reader never watches a file nobody writes. Every
command the install runs has its output copied into the same transcript.
Frontends display log output; they never write it.

**Language.** User-visible strings are tables in the core. The console TUI
serves English only — the Linux console cannot render CJK with its fixed
512-glyph font — and the web frontend serves the same tables including
Chinese. Translating is filling one table, not touching two codebases.

**Mount options.** The answers carry one field, in `mount(8)` spelling, and
the renderer splits it: tokens Guix names as mount flags — `noatime` becomes
`no-atime` — are written to the declaration's `flags`, and the rest, such as
`compress=zstd`, to its `options`. Written the other way round the kernel
refuses the mount at boot, long after the installation looked complete.

## Frontend requirements

A Gradus frontend is a thin client that:

1. renders the wizard page model (fields, options, defaults) and the
   selection models (lists, orderings, checkboxes);
2. captures input and applies the back semantics uniformly — inside an edited
   field, back cancels the edit; on a page, back moves one page earlier; the
   state machine decides how far back "back" goes;
3. renders typed conditions verbatim, including the category;
4. never formats or second-guesses core data. If the frontend needs a string
   the core does not provide, the core grows it.

## Packaging

The product is developed as a source checkout and ships as a Guix package:
`guix.scm` defines it, so the installer can be built with `guix build -f
guix.scm`, referenced by other Guix packages, and — as a channel — consumed
directly by image build pipelines that want to embed the installer in a
medium. A live medium is one such artefact: a downstream image recipe that
boots into the wizard with the required tools present. The core carries no
knowledge of any medium.

## Testing layers

| layer | what it proves | where |
|:--|:--|:--|
| unit | validators, layout arithmetic, serialization, page model transitions | `make check` |
| walkthrough | a frontend accepts a scripted input sequence across all pages | scripted pty / driver |
| install matrix | one VM install per file-system row × firmware | `docs/testing.md` T2/T9/T10 |

A change that passes the unit layer but not the install matrix is not done;
the filesystem findings that produced the capability table were all
matrix-layer discoveries.
