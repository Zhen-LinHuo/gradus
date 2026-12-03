# YaST / Agama installer: a full design study

Read against Gradus's page model. The point is not to copy screens — it is to
copy the *structure*. This distils `control-file.md` (78 KB, read in full),
the installer overview, and the network and storage-ng specs.

## 0. The single biggest structural difference

YaST's installation is **not a sequence of pages an operator fills in**. It is
a **proposal** — one screen already holding a complete, installable
configuration derived from probing — plus an install/progress screen. Going
deeper into any part is *optional*.

```
        ┌─────────────────────────────────────────────┐
        │  Installation Settings  (proposal)          │
        │  ┌───────────────────────────────────────┐  │
        │  │ Language         English     [change] │  │
        │  │ Keyboard/Time    us / UTC    [change] │  │
        │  │ Partitioning     /dev/sda…   [change] │  │
        │  │ Software         GNOME       [change] │  │
        │  │ Network          eth0 DHCP   [change] │  │
        │  │ Users            root pw set [change] │  │
        │  └───────────────────────────────────────┘  │
        │                       [ Install ]           │
        └─────────────────────────────────────────────┘
```

Gradus walks ten equal pages and only at the end shows a review. That makes
every decision mandatory and leaves no place for a default an operator can
accept.

## 1. The process is data: workflows, stages, modules

```xml
<workflows config:type="list">
  <workflow>
    <label>Base Installation</label>       <!-- the sidebar's entry -->
    <defaults><arguments>false,false</arguments></defaults>
    <stage>initial</stage>                 <!-- initial | continue -->
    <mode>installation,update</mode>
    <modules config:type="list">
      <module><name>info</name><arguments>false,true</arguments></module>
      <module><name>proposal</name><arguments>true,true,`ini</arguments>
              <label>Installation Settings</label></module>
      <module><name>prepdisk</name><label>Perform Installation</label></module>
      <module><name>kickoff</name><label>Perform Installation</label></module>
      <module><name>rpmcopy</name><label>Perform Installation</label></module>
      <module><name>finish</name><label>Perform Installation</label></module>
    </modules>
  </workflow>
</workflows>
```

Facts that shape the design:

- **Two stages**: `initial` runs in the live system; `continue` runs after
  the reboot. Modern openSUSE/SLE no longer use `continue` — the whole
  install is `initial`.
- **Modules sharing a `label` collapse into one visible step.** prepdisk,
  kickoff, rpmcopy and finish all read as "Perform Installation": one step in
  the wizard, four clients behind it. The step is complete when the last one
  finishes.
- **`mode`** (installation / update / autoinst) selects a different flow from
  the same control file.
- Each module is an `inst_*` client; `arguments` is a comma-separated list
  that may contain booleans and symbols; `execute` names a script that does
  not follow the `inst_` convention, or calls the same one twice.
- **Hooks**: `prescript` / `postscript` run before and after any module, with
  an interpreter (shell or perl) and an embedded CDATA body.

**Against Gradus**: `%wizard-steps` is a hard-coded list in `wizard.scm`.
YaST made it data so a product can trim or reorder it.

## 2. Proposals: the page that anchors everything

A proposal is itself declared:

```xml
<proposal>
  <label>Installation Settings</label>
  <mode>installation</mode>
  <stage>initial</stage>
  <name>initial</name>
  <unique_id>inst_initial</unique_id>
  <enable_skip>no</enable_skip>
  <proposal_modules config:type="list">
    <proposal_module>
      <name>bootloader</name>
      <presentation_order>20</presentation_order>
    </proposal_module>
    <proposal_module>
      <name>hwinfo</name>
      <presentation_order>80</presentation_order>
    </proposal_module>
    <proposal_module>
      <name>timezone</name>
      <read_only config:type="boolean">true</read_only>
    </proposal_module>
  </proposal_modules>
</proposal>
```

- **`presentation_order`** decides where a block appears; only relative order
  matters.
- **`read_only`** makes a block visible but not editable — the operator sees
  the detected value but cannot change it here.
- Each proposal module is a client `<name>_proposal`, responsible for its own
  **summary text** and for opening its **editing page** on "change…".

That is the one Gradus must take: **the summary and the editor are two views
of the same module**, not two separate wizard pages.

## 3. Partitioning: guided proposal, and the expert partitioner

The control file's `partitioning` section configures the **guided setup**
("Guided Setup" in the UI):

- `proposal` subsection: `lvm`, `encryption_method` (luks1/luks2),
  `encryption_pbkdf`, `separate_vgs`, `allocate_volume_mode` (`auto` = pick
  among candidate disks; `device` = the operator names the disk per volume).
- `volumes` subsection: **one `<volume>` per mount point**, with
  `mount_point`, `mount_options`, `proposed` (create it?),
  `proposed_configurable` (may the operator toggle it?), `fs_types`,
  `fs_type`, `desired_size`, `min_size`, `max_size`.

So the guided partitioner is **a list of volumes with sizes and defaults**,
not a partition table the operator builds: they toggle volumes and sizes, and
the proposal distributes the space (see storage-ng's "how the proposal
distributes the space").

The **expert partitioner** is table + dialogs:

> "shows a table with the columns: Device, Size, F, Enc, Type, FS Type,
> Label, Mount Point, Start, End … shows the actions: 'Add Partition',
> 'Edit', 'Move', 'Resize' and 'Delete' … **starts wizard** … shows the disk
> view … shows the edition dialog"

Principles worth copying:

- The table carries **identifying information only**; it is a report you
  recognise a row in.
- **All editing is in a dialog or wizard**, keyed to the current selection.
- **Actions are contextual**: with a disk selected, Add means "add a
  partition to this disk"; with a partition selected, it means "add to that
  partition's disk". Edit opens the disk view for a disk, the edition dialog
  for a partition.
- `expert_partitioner_warning` puts an extra warning before the operator
  enters the expert partitioner during installation — a deliberate speed bump
  on the destructive path.

## 4. Network: a list, then an Add/Edit dialog with tabs

> "The **Overview tab** displays a **list** of all detected network
> interfaces…"
> "frontend mostly describes **Add/Edit dialog** for interfaces which is
> **the most complex** … Tabs"

- The page is a **list** of interfaces showing identifying information.
- Selecting one opens an **Add/Edit dialog** with **tabs** (General /
  Address / Routes / Hardware / …).
- 802.1X lives in the connection dialog's **Authentication** tab.
- The control file carries only defaults: `force_static_ip`, `startmode`
  (`hotplug`/`auto`/`ifplugd`/`manual`/`nfsroot`/`off`), `network_manager`
  (`always`/`never`/`laptop`), `ipv4_forward`, `ipv6_forward`.

Agama keeps the same model in its profile: `network.connections[]`, each with
`id`, `method4`/`method6`, and `wireless` (ssid, password, security, mode).
It states its own limit honestly: bridges and bonds work in the profile and
CLI but not yet in the UI.

## 5. Software, desktops, and system roles

- **Software**: `default_desktop`, `default_patterns`, update behaviour
  (`delete_old_packages` plus a regexp reverse list),
  `minimalistic_libzypp_config`, `selection_type`.
- **Supported desktops**: the list of desktop ids the product offers.
- **System roles** (FATE#317481, evolution of SLE 11's "server scenarios"):
  the operator picks a role, and the role **overrides the partitioning,
  network and software proposals**. A role may define **additional dialogs**
  shown when selected, with Abort/Cancel/Next; going back walks those dialogs
  first, then the role selection. The first role is preselected unless it
  carries `no_default`.

This is a pattern Gradus has no equivalent for: **a role is a named preset
that reshapes several proposals at once** — the cheapest way to be good at
the 80% case without hiding the remaining 20%.

## 6. Product features, adaptation, layout

- **Product features**: values that change YaST behaviour (proposals etc.),
  overridable per product; the base product's values survive unless an add-on
  redefines them.
- **Workflow adaptation**: documented operations to insert / remove / replace
  a proposal item, and to insert / append / remove / replace workflow steps,
  plus a diff-file format for expressing them.
- **Look & feel**: `installation_layout.mode` = `steps` (left sidebar),
  `title-on-left`, `title-on-top`; `banner` toggles the top banner; the
  default is title-on-left with a banner (SLE flavour). Gradus chose the
  sidebar, which is YaST's `steps` mode.
- **Special product variables**: `enable_firewall`, `enable_clone`,
  `boot_timeout`, `skip_language_dialog`, `show_online_repositories`,
  `root_password_as_first_user`, `enable_local_users`,
  `enable_autoconfiguration`, `autoconfiguration_default`.

## 7. What Gradus is missing, in priority order

| # | Gap | Why it matters |
|:--|:--|:--|
| 1 | **No proposal screen.** Ten equal pages, review at the end. | Every decision is mandatory; no default is offerable; no "accept and install". |
| 2 | **Settings have no owner page.** In YaST a module owns both its summary line and its editor. | Our summary rows cannot open the page that owns them. |
| 3 | **Steps are hard-coded.** | Cannot trim or reorder per product/mode. |
| 4 | **No system roles / presets.** | The common case takes as many steps as the rare one. |
| 5 | **Tables are still half-forms** (Network fixed; Storage/Source pending). | A row with twelve settings needs its own page with tabs. |
| 6 | **No guided storage proposal.** | We ask for a disk and sizes; YaST proposes a volume list with defaults the operator adjusts. |
| 7 | **No `read_only` blocks, no `presentation_order`.** | A proposal needs both to be composable. |

## 8. A structure Gradus could take (needs operator approval)

```
1. Language
2. Installation Settings   (proposal: blocks with summary + Change…)
3. Install                 (progress, transcript, finish state)
```

Each block opens the page that owns it and returns to the proposal. Pages that
are complex (Network, Storage) then get room for their own internal structure —
a connection list with a connection dialog, a volume list with per-volume
editing — instead of squeezing everything into one form.

This changes `docs/pages.md`'s page sequence (from a line of ten pages to a
proposal-centred flow) and must be agreed before implementation.

## Sources

- `yast-installation/doc/control-file.md` (read in full, 78 KB) — workflows,
  proposals, partitioning, software, system roles, product features,
  adaptation, layout.
- `yast-installation/doc/installation_overview.md` — `inst_setup`, First-Stage
  steps, ProductControl.
- `yast-network/README.md` — Overview tab, Add/Edit dialog, tabs.
- `yast-storage-ng/doc/user-stories/expert-partitioner.md` — table, actions,
  wizard/dialog, contextual behaviour.
- `yast-storage-ng/doc/old_and_new_proposal.md` — how the proposal
  distributes space (referenced; not yet read in full).
- Agama: `/docs/overview/webui`, `/docs/user/reference/profile/network`.
