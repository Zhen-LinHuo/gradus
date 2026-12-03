# Gradus Web UI

The web face of the installer: the same core state machine
(`gradus/review.scm`, `gradus/wizard.scm`, `gradus/selection.scm`,
`gradus/fs.scm`) that drives the TUI, rendered by a browser. Per
`architecture.md`, the web frontend is a client of the core — it renders
fields, submits answers, polls progress — and never owns installation state.

## Stack

Deliberately **vanilla**: static HTML + CSS + JS served directly by the
Guile web server alongside the XML API. No build chain, no npm, no CI node
step — the assets run from the installer environment (live ISO, offline
LAN). Interactivity is `fetch` + DOM; if a screen ever needs heavier
state, a vendored `preact/htm` file can be added without a build step.

```
gradus/web/
  index.html      single-page shell: step nav + view container
  frame.css       layout skeleton (top step rail, form column, footer actions)
  tokens/*.css    one theme per enlisted style (custom properties, light+dark)
  app.js          core API client + field renderer + progress poller
```

## Theming

Tokens follow the enlisted vocabulary convention: each style is one
`tokens/＜style＞.css` of custom properties (`--color-*`, `--font-*`,
`--space-*`, `--radius-*`), light scope on `:root`, dark on
`[data-theme="dark"]`. The frame reads only custom properties, so switching
style = swapping one stylesheet. Dark mode follows `prefers-color-scheme`
with a manual override on `data-theme`.

The token files provided are **apple**, **expo**, **dell-1996** and
**opencode**. The shell loads **opencode** by default — the screen is mostly
identifiers rather than prose, so its mono is reserved for values while the
body keeps a sans face — and the other three stay one click away on the
switcher. Other enlisted styles can be generated the same way at any time.

Offline rule: no webfonts. Each token file names a system/bundled stack;
styles whose identity needs a licensed face (Sohne, Aeonik Pro) fall back
per their substitution table.

### Credit

The vocabulary — which styles exist, and what they are called — follows the
DESIGN.md collection at `VoltAgent/awesome-design-md` (MIT), where apple,
expo, dell-1996 and opencode are listed; the DESIGN.md format itself is
Google's specification (`google-labs-code/design.md`, Apache-2.0). Both
licences are compatible with this repository's AGPL-3.0-or-later.

The token files are written for this project: no palette, component style or
rule is copied from those documents. The names describe the look they imitate
and imply no affiliation with the companies behind them, and no font is
bundled — every stack names a system face with fallbacks.

Two rules apply when a style is imported from outside. Its licence must be
MIT, Apache-2.0 or CC-BY; anything Non-Commercial or Non-Derivative
(CC-BY-NC, CC-BY-ND, SSPL) is refused, because AGPL-3.0 cannot carry it. And
its source is named here, so a reader can tell what is ours and what is not.
Nothing offered upstream to Guix comes out of `tokens/`: those patches are
GPL-3.0 and are written for that tree (`implementation.md`).

## Layout

The step list lives in a **left sidebar**, not spread across the top: a
column scales to however many steps the wizard gains without ever needing a
second row, and it keeps the whole path visible at once — the shape YaST
and Agama use for the same reason. The style picker and the dark-mode
switch are **two controls at the bottom of the sidebar** — one dropdown for
the style, one three-state button for system/light/dark — clear of the step
list and always visible while the path scrolls. The page's own content is
centred in the space the sidebar leaves.

## What the browser does better

The page set in `pages.md` is the same for both front ends. The browser
changes how two of its pages *feel*, not what they collect:

- **Every list is fully visible and filterable.** The locale, timezone,
  keyboard, package-group and disk lists render as native scrollable
  controls with a filter box. Nothing is hidden below a fold the operator
  cannot reach, and nothing has to be selected blind. The core keeps
  returning the whole option list; the front end decides how much of it is
  on screen at once.
- **Storage is edited as a table, not a form.** Each disk in
  `storage.mounts` is a row: device, consent, mount point, file system,
  size, mount options. The mount-point column offers the four presets
  (`/`, `/home`, `/data`, `/gnu`) plus any absolute path, and the `/gnu`
  row carries the explanation from `pages.md` inline — what lives there,
  and what happens if that disk is lost. Adding a disk is adding a row;
  removing one is removing it.

Both are rendering choices over answers the schema already accepts, so the
TUI and `--answers` get the same capabilities without waiting for the
browser.

## API

The core exposes an XML API over the same state machine. The front end
reads wizard state, posts field values, and polls progress; the core
validates on every transition, so an invalid answer is rejected with the
same typed condition the CLI reports.

XML is the wire format because Guile itself cannot be the wire. The core's
data is S-expressions, and a browser has no reader for them. XML is the
closest thing an S-expression has to a portable form — both are trees of
named nodes with no fixed arity — so `sxml->xml` and `xml->sxml` carry the
same structure across with nothing invented for the journey: no key
renaming, no distinction to draw between a list and an object. What the
browser posts back is the values in field order, which is exactly what
`page-apply` takes.

| Method | Path | Purpose |
|:--|:--|:--|
| POST | `/api/pair` | Exchange the pairing code for the session cookie every other endpoint on the LAN listener requires; it is the only open route |
| GET | `/api/wizard` | Current step, its fields, their values and option lists |
| POST | `/api/wizard/next` | Advance one step; runs the step's validation |
| POST | `/api/wizard/back` | Return one step |
| POST | `/api/wizard/jump` | Move to a step by index; refuses if a page in between must be answered first |
| POST | `/api/wizard/values` | Set field values on the current step |
| POST | `/api/install/begin` | First confirmation (erase consent) |
| GET | `/api/review` | The rendered declaration and the answers behind it |
| POST | `/api/install/run` | Second confirmation; starts the installation |
| GET | `/api/progress` | Stage, log tail, exit state |

The API is a transport for the state machine, not a second implementation of
it: every mutation goes through the same validation the TUI calls, and the
installation itself is the same `guix system init`.

### Message shapes

One element per response. Attributes carry what a page is; children carry
what it says.

```xml
<!-- GET /api/wizard -->
<wizard step="locale" index="1" language="1" can-back="yes" can-next="yes">
  <title>Localisation</title>
  <intro></intro>
  <steps>
    <step name="language" index="0" title="Interface language" current="no"/>
    <step name="locale" index="1" title="Localisation" current="yes"/>
    <!-- one per step, in wizard order -->
  </steps>
  <fields>
    <field label="Keyboard layout" kind="menu" value="us">
      <option>us</option>
      <option>gb</option>
      <!-- the whole list, never a sample -->
    </field>
    <field label="NTP servers" kind="text" value="0.pool.ntp.org"></field>
  </fields>
</wizard>
```

| Message | Shape |
|:--|:--|
| `POST /api/wizard/values` | `<values><value>…</value></values>` — one per field, in field order |
| `POST /api/wizard/jump` | `<jump><index>3</index></jump>` |
| `POST /api/pair` | `<pair><code>…</code></pair>` |
| a success with nothing more to say | `<status ok="yes"/>` |
| any refusal | `<error code="400"><message>…</message><detail>…</detail></error>` |
| `GET /api/review` | `<review prepared="no">…<summary><row><key>…</key><value>…</value></row>…</summary></review>` |
| `GET /api/progress` | `<progress stage="idle"><log>…</log></progress>` |

### Tables on the wire

A `table` control carries its columns, its rows and the actions the page
allows. Rows travel as `<row>`, cells as `<cell>` in column order, and a
menu cell names its options the same way a field does:

```xml
<field label="Substitute services" kind="table">
  <column name="Name" kind="text"/>
  <column name="URL" kind="text"/>
  <column name="Kind" kind="menu">
    <option>official</option>
    <option>mirror</option>
    <option>builder</option>
  </column>
  <column name="Key" kind="text"/>
  <actions><action>add</action><action>remove</action>
           <action>up</action><action>down</action></actions>
  <row><cell>sjtu</cell><cell>https://mirror.sjtu.edu.cn/guix</cell>
       <cell>mirror</cell><cell></cell></row>
  <row><cell>local</cell><cell>https://cache.example.org/guix</cell>
       <cell>mirror</cell><cell></cell></row>
</field>
```

A read-only summary table is the same element with no `<actions>`: the front
end renders its rows and offers no buttons. Submitting values sends a table
back in the same shape — `<field>` replaced by the control's position, rows
and cells in order — so a round trip never changes row order by accident.

### Sections on the wire

A section is a control like any other, carrying only its heading:

```xml
<field label="System disk" kind="section" value=""/>
<field label="Target disk" kind="menu" value="/dev/vda">…</field>
```

It opens a run of controls; the page ends the run. It contributes one empty
value to the value list like any control without a value, so the positions of
the real values do not shift.

### The settings screen on the wire

The hub is a page whose controls are summaries. Each summary names the page
it stands for, so **Change** is a jump to that page, not a different call:

```xml
<wizard step="settings" index="1" …>
  <fields>
    <field kind="summary" label="Localisation" page="locale">
      <row key="Language"><value>English</value></row>
      <row key="Keyboard"><value>us</value></row>
      <row key="Timezone"><value>UTC</value></row>
    </field>
    <field kind="summary" label="Storage" page="storage" read_only="no">
      <row key="Disk"><value>/dev/vda (24 GiB)</value></row>
      <row key="Root"><value>ext4, rest of disk</value></row>
    </field>
    <field kind="summary" label="Live environment" page="" read_only="yes">
      <row key="Firmware"><value>BIOS</value></row>
    </field>
    <field kind="action" label="View declaration" value=""/>
    <field kind="action" label="Install" value=""/>
  </fields>
</wizard>
```

A summary carries **no value**: its rows are a rendering of answers other
pages own, and posting them back would be a second writer for the same
setting (Rule 4 in `pages.md`). Its `page` attribute is the page **Change**
opens; empty means the block is not openable, and `read_only="yes"` says so
explicitly for a front end that would otherwise offer the action.

The settings screen has **no Next**: the jump to `install` is the only forward
move, and `POST /api/wizard/jump` with the install step is how it is made.


The `stage` of a progress element is one of `idle`, `preparing`,
`installing`, `done`, `failed`. A page that has reached `done` or `failed`
renders the finish state from the same element: the front end offers
**Reboot** (and **Retry** when `failed`) and no other control.

`kind` is one of `text`, `secret`, `menu`, `check`, `multi`, `table`, `action`
and `note` — the vocabulary `pages.md` defines, which is the whole list.
Values travel
in field order because that is the order `page-fields` produced them in and
the order `page-apply` takes them in — the same order the console reads.

A body that declares an entity (`<!DOCTYPE`) is refused before the parser
sees it: Guile's parser resolves external entities, and a request must never
name a file on this machine.

### From review to install

Review is an action page: it collects nothing, so `page-apply` cannot
advance it — the page has to act. The browser's Review page therefore
offers a **confirm** control, which calls `POST /api/install/begin` (the
erase consent of `contract.md`): the declaration is prepared, the review
becomes `prepared="yes"`, and only then does the Install step become
reachable. The Install page offers **start**, which calls
`POST /api/install/run`, and reads `GET /api/progress` until the log says
the installation finished.

Jumping over Review is refused with `409 that step has to be answered
first`: pages are answered on the way forward, and the confirm is what gets
past Review. Jumping *back* is always allowed — no page needs answering to
go down.

## Reach

The server binds to the live environment's address so a second machine on
the same network can drive the installation — the headless case the console
TUI serves over serial, served over HTTP instead. The address and the
self-signed certificate's fingerprint are printed on the console of the
machine being installed, because a certificate nobody can verify is an
invitation to type a root password into the wrong page.

The listener's address is a parameter, not a constant: `127.0.0.1` when
only this machine should reach it, and `0.0.0.0` on the live medium, which
has no browser of its own — there the page is read from another machine,
and a loopback bind would leave nothing to reach.

## Two kinds of machine

The web front end is one path, not the path, and it must not assume a
console exists.

- **The machine has some output, and the operator is elsewhere.** A screen,
  a serial port, a service processor's console — something readable exists,
  and the session's trust anchor is drawn from it. This is the only case the
  web front end drives.
- **The machine has no output at all** — a NAS or a soft router with no
  video and no serial. The install is **unattended**: the answers are
  prepared on another machine and carried by the medium or fetched at boot,
  and nothing is driven from a browser. That is `--answers` in `contract.md`,
  and it needs no pairing, no fingerprint and no console.

Where the interactive path cannot establish its anchor, the answer is the
unattended path, not a weaker check. A console is never assumed: the only
thing assumed is that whoever drives interactively can produce the proof the
session was set up with.

## Authentication

The loopback listener asks for nothing. A browser on the machine itself has
no network path to attack, and that is the case the local install lives in.

The LAN listener asks for proof that the operator can read this machine's
output. The proof is the **pairing code**, printed where the other output is
printed:

```text
Web UI:              https://192.168.1.5:8443/
pairing code:        K7M2QDXZ
certificate SHA-256: a65fdc99d251d045ee97a079261080f675e67ce9e85456bd84c256ffde52fde1
```

The code is made when the servers start, exchanged once for a session cookie
at `POST /api/pair`, and required on every other LAN request; without it the
API answers `401` and renders nothing.

What that buys, precisely: someone else on the network cannot drive the
installation. What it does not buy: it does not prove this machine is the one
it claims to be — that is the fingerprint's job, and both come from output
only an operator at this machine can read. Neither replaces the other.

## TLS

The LAN listener is HTTPS, because the pairing code and then the passwords
would otherwise travel down the same clear wire.

- `certtool` makes a self-signed certificate and key when the servers start,
  in a fresh temporary directory, and the console prints the certificate's
  SHA-256. The operator holds it against the one the browser refuses to
  trust — the same shape, comparable by eye.
- The loopback listener stays plain HTTP. Nothing leaves the box, and a local
  install should not open with a certificate warning for a connection that
  cannot be intercepted.
- The two listeners run side by side in one process. If the LAN one cannot
  start — gnutls or certtool missing, the port taken — it says so and the
  loopback one keeps serving: an unavailable transport must not take the
  installer down with it.

`gradus/tls.scm` is the only module that touches gnutls, and it is loaded on
demand, so the modes that never listen on a LAN never need it.

## Live medium

The web front end runs from the medium, so the medium carries it — and an
offline LAN gets everything it needs from this image: no CDN, no npm, no
registry.

- `gradus/web/` — the shell, the four token files, `app.js`. The server
  serves them from disk; nothing is fetched from anywhere else.
- `GRADUS_WEB_ROOT` — where those files are, set for the live system so the
  installer finds them without guessing. Outside a checkout and without the
  variable, the interactive mode falls back to the console (see above),
  because assets that are not there cannot be wished into place.
- `gnutls` — the Scheme bindings and `certtool`, which makes the
  certificate. Only the LAN listener needs it: the console front end and the
  loopback one run without it, and when it is absent the installer says so
  and keeps serving on the loopback address rather than refusing to start.

## Which front end

For an interactive install — contract §2's `gradus` with nothing else — the
web front end is tried first: it is the friendlier surface, and openSUSE's
installer made the same choice. The console is the fallback rather than a
mode: when the web server cannot start, for want of its assets or a free
port, the installer still comes up as a TUI. Which surface happens to be
available must never decide whether the machine can be installed.

`--tui` asks for the console directly, and validation mode (`--dry-run`)
stays there: the web server has no notion of a dry run, and sending it one
would install for real.

An unattended install reaches neither — see the section above.

## Non-goals

- No build tooling, no framework runtime, no remote registry assets.
- No state on the browser side beyond the current step index — refresh
  resumes from the core.
- No dark-mode toggle persistence beyond `localStorage` (cosmetic).
