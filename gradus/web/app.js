/* app.js — the browser client for the installer's core.
 *
 * The core owns the state; this file only renders what it is given and posts
 * what the operator typed. It never decides whether an answer is acceptable:
 * every transition goes through /api/wizard/next, which runs the same
 * validation the console front-end calls.
 *
 * The wire is XML, because the core's own language is Guile and a browser
 * cannot read S-expressions: SXML is what an S-expression looks like once it
 * has to leave. The DOM is read where it stands rather than copied into a
 * second object shape — the page is already a tree.
 */

const STYLES = ["apple", "expo", "dell-1996", "opencode"];
const STORAGE_STYLE = "gradus.style";
const STORAGE_THEME = "gradus.theme";

let state = null;
let dirty = false;

/* --- style and theme ------------------------------------------------- */

function applyStyle(style) {
  document.getElementById("tokens").href = `tokens/${style}.css`;
  const select = document.getElementById("style-select");
  if (select) select.value = style;
  localStorage.setItem(STORAGE_STYLE, style);
}

// Dark mode follows the system unless the operator overrides it; the
// override is remembered, and while "system" is chosen the page keeps
// listening to the system's own changes.
let themeMode = "system";
const prefersDark = window.matchMedia("(prefers-color-scheme: dark)");

function applyTheme(mode) {
  themeMode = mode;
  const effective =
    mode === "system" ? (prefersDark.matches ? "dark" : "light") : mode;
  document.documentElement.dataset.theme = effective;
  localStorage.setItem(STORAGE_THEME, mode);
  const toggle = document.getElementById("mode-toggle");
  if (toggle) toggle.textContent = mode;
}

function initChrome() {
  const saved = localStorage.getItem(STORAGE_STYLE);
  applyStyle(STYLES.includes(saved) ? saved : "opencode");

  const savedMode = localStorage.getItem(STORAGE_THEME);
  applyTheme(["system", "light", "dark"].includes(savedMode)
    ? savedMode
    : "system");

  const select = document.getElementById("style-select");
  if (select) {
    select.addEventListener("change", () => applyStyle(select.value));
  }

  const toggle = document.getElementById("mode-toggle");
  if (toggle) {
    // One control, three states: system → light → dark → system.
    toggle.addEventListener("click", () => {
      const order = ["system", "light", "dark"];
      applyTheme(order[(order.indexOf(themeMode) + 1) % order.length]);
    });
  }

  prefersDark.addEventListener("change", () => {
    if (themeMode === "system") applyTheme("system");
  });
}

/* --- XML ------------------------------------------------------------- */

function parseXml(text) {
  return new DOMParser().parseFromString(text, "application/xml");
}

function escapeXml(text) {
  return String(text)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

function xmlError(doc) {
  const root = doc.documentElement;
  if (!root || root.tagName !== "error") return null;
  const detail = root.querySelector("detail");
  const message = root.querySelector("message");
  return (
    (detail && detail.textContent) ||
    (message && message.textContent) ||
    "refused"
  );
}

/* Reading the page the server sent, straight off the DOM. */

function applyPage(doc) {
  const root = doc.documentElement;
  const title = root.querySelector("title");
  const intro = root.querySelector("intro");
  state = {
    step: root.getAttribute("step"),
    index: Number(root.getAttribute("index")),
    language: Number(root.getAttribute("language")),
    canBack: root.getAttribute("can-back") === "yes",
    canNext: root.getAttribute("can-next") === "yes",
    title: title ? title.textContent : "",
    intro: intro ? intro.textContent : "",
    // The sidebar's steps: three, with the editing pages collapsed into
    // "Installation Settings" (docs/pages.md, "Steps and pages").
    steps: Array.from(root.querySelectorAll("steps > step")).map((step) => ({
      name: step.getAttribute("name"),
      index: Number(step.getAttribute("index")),
      title: step.getAttribute("title"),
      current: step.getAttribute("current") === "yes",
    })),
    // The pages a front end may jump to, with the step each belongs to.
    pages: Array.from(root.querySelectorAll("pages > page")).map((page) => ({
      name: page.getAttribute("name"),
      index: Number(page.getAttribute("index")),
      title: page.getAttribute("title"),
      step: page.getAttribute("step"),
      current: page.getAttribute("current") === "yes",
    })),
    fields: Array.from(root.querySelectorAll("fields > field")).map((field) => {
      const kind = field.getAttribute("kind");
      if (kind === "summary") {
        // A summary shows values other pages own; it never collects one.
        return {
          label: field.getAttribute("label"),
          kind: "summary",
          page: field.getAttribute("page") || "",
          readOnly: field.getAttribute("read_only") === "yes",
          rows: Array.from(field.querySelectorAll("row")).map((row) => ({
            key: row.getAttribute("key"),
            value: (row.querySelector("value") || {}).textContent || "",
          })),
        };
      }
      if (kind === "table") {
        // docs/webui.md, "Tables on the wire": columns, the actions the page
        // allows, then rows in order.  A summary table has no <action>.
        return {
          label: field.getAttribute("label"),
          kind: "table",
          // Only the field's own columns: querySelectorAll would also pick
          // up the <detail> columns, which belong to the row page.
          columns: Array.from(field.children)
            .filter((node) => node.tagName === "column")
            .map((column) => ({
              name: column.getAttribute("name"),
              kind: column.getAttribute("kind"),
              options: Array.from(column.querySelectorAll("option")).map(
                (option) => option.textContent),
            })),
          // The row page's columns (docs/pages.md, "Tables").  A table
          // without them collects everything in its summary columns.
          detail: Array.from(field.querySelectorAll("detail > column")).map(
            (column) => ({
              name: column.getAttribute("name"),
              kind: column.getAttribute("kind"),
              options: Array.from(column.querySelectorAll("option")).map(
                (option) => option.textContent),
            })),
          actions: Array.from(field.querySelectorAll("actions > action")).map(
            (action) => action.textContent),
          rows: Array.from(field.querySelectorAll("row")).map((row) =>
            Array.from(row.querySelectorAll("cell")).map((cell) =>
              cell.textContent)),
        };
      }
      return {
        label: field.getAttribute("label"),
        kind,
        value: field.getAttribute("value"),
        options: Array.from(field.querySelectorAll("option")).map(
          (option) => option.textContent,
        ),
      };
    }),
  };
}

/* --- rendering ------------------------------------------------------- */

function showNotice(message, kind) {
  const notice = document.getElementById("notice");
  if (!message) {
    notice.hidden = true;
    return;
  }
  notice.hidden = false;
  notice.className = "notice";
  notice.dataset.kind = kind || "info";
  notice.textContent = message;
}

function renderSteps() {
  const list = document.getElementById("steps");
  list.replaceChildren();
  state.steps.forEach((step, position) => {
    const item = document.createElement("li");
    const button = document.createElement("button");
    button.type = "button";
    button.className = "step";
    button.textContent = `${position + 1}. ${step.title}`;
    if (step.current) {
      button.setAttribute("aria-current", "step");
      button.dataset.state = "current";
    }
    // A step is a presentation of one or more pages; jumping to a step means
    // jumping to the page it opens.
    button.addEventListener("click", () => goTo(step.index));
    item.append(button);
    list.append(item);
  });
}

function renderField(field, index) {
  const wrap = document.createElement("div");
  wrap.className = "field";
  wrap.dataset.kind = field.kind;

  const label = document.createElement("label");
  label.textContent = field.label;
  label.htmlFor = `field-${index}`;
  wrap.append(label);

  if (field.kind === "section") {
    // A heading on a run of controls.  It carries no setting, so it is not a
    // field with a label and an input; it is a heading and nothing else.
    //
    // The `field` class stays: collectValues walks `#form .field` so that the
    // value list has one entry per field the server emitted, and a section
    // whose class overwrote it would drop its own empty slot — the submit
    // would then be short by exactly one value per section and the server
    // would refuse it ("the field list and the value list disagree").
    wrap.classList.add("section");
    wrap.replaceChildren();
    const heading = document.createElement("h3");
    heading.textContent = field.label;
    wrap.append(heading);
    return wrap;
  }

  if (field.kind === "summary") {
    wrap.append(renderSummary(field));
    return wrap;
  }

  if (field.kind === "table") {
    wrap.append(renderTable(field, index));
    return wrap;
  }

  let control;
  switch (field.kind) {
    case "secret":
    case "password":
      control = document.createElement("input");
      control.type = "password";
      break;
    case "check":
      control = document.createElement("input");
      control.type = "checkbox";
      break;
    case "menu": {
      control = document.createElement("select");
      field.options.forEach((option) => {
        const element = document.createElement("option");
        element.value = option;
        element.textContent = option;
        element.selected = option === field.value;
        control.append(element);
      });
      break;
    }
    case "action":
      control = document.createElement("button");
      control.type = "button";
      control.className = "action";
      control.textContent = field.label;
      break;
    default:
      control = document.createElement("input");
      control.type = "text";
  }

  if (field.kind !== "action") {
    control.id = `field-${index}`;
    if (field.kind !== "check") control.value = field.value ?? "";
    if (field.kind === "check") control.checked = field.value === "yes";
    control.addEventListener("change", () => {
      dirty = true;
    });
  }
  wrap.append(control);
  return wrap;
}

/* The values travel in the order the fields were sent: the server matches
 * them by position, exactly as the console does. */

/* --- the settings screen ---------------------------------------------
   A block standing for one page: its rows are read-only, and the heading
   carries the one action — change, which opens the page that owns the
   values (docs/pages.md, "The summary block"). */

function renderSummary(field) {
  const block = document.createElement("div");
  block.className = "summary";
  block.dataset.page = field.page;

  const head = document.createElement("div");
  head.className = "summary-head";

  const title = document.createElement("h3");
  title.textContent = field.label;
  head.append(title);

  if (!field.readOnly && field.page) {
    const change = document.createElement("button");
    change.type = "button";
    change.className = "summary-change";
    change.textContent = "Change…";
    change.dataset.page = field.page;
    change.addEventListener("click", () => goToPage(field.page));
    head.append(change);
  }
  block.append(head);

  const table = document.createElement("dl");
  table.className = "summary-rows";
  field.rows.forEach((row) => {
    const dt = document.createElement("dt");
    dt.textContent = row.key;
    const dd = document.createElement("dd");
    dd.textContent = row.value;
    table.append(dt, dd);
  });
  block.append(table);
  return block;
}

function goToPage(name) {
  const page = (state.pages || []).find((p) => p.name === name);
  if (!page) return;
  goTo(page.index);
}

function collectValues() {
  return Array.from(document.querySelectorAll("#form .field")).map((wrap) => {
    // A section heading and a summary block collect nothing: their slot in the
    // value list stays empty, which is what keeps the real values' positions
    // unchanged (docs/pages.md, "Sections").
    if (wrap.dataset.kind === "section" || wrap.dataset.kind === "summary") {
      return "";
    }
    if (wrap.dataset.kind === "table") {
      // A table's value is its rows, in the order shown — read back from the
      // inputs, so a row edited since the last structural change is included.
      const table = wrap.querySelector("table");
      if (!table) return [];
      return Array.from(table.rows).slice(1).map((tr) =>
        Array.from(tr.querySelectorAll("input, select")).map((c) =>
          c.type === "checkbox" ? c.checked : c.value));
    }
    const control = wrap.querySelector("input, select, button");
    if (!control) return "";
    if (control.type === "checkbox") return control.checked ? "yes" : "no";
    if (control.tagName === "BUTTON") return "";
    return control.value;
  });
}

/* --- Tables ---------------------------------------------------------
   A table is a control like any other: it carries its columns, its rows and
   the row actions the page allows (docs/pages.md, "Tables").  A summary
   table arrives with no actions, so no buttons are drawn — the row order is
   the answer's order, so up/down edit the answer rather than the view. */

function renderTable(field, index) {
  const wrap = document.createElement("div");
  wrap.className = "table-wrap";
  wrap.dataset.table = String(index);

  const table = document.createElement("table");
  const head = document.createElement("tr");
  // The summary columns only.  Everything else is on the row's own page:
  // docs/pages.md, "Tables" — a table shows what identifies a row, and a
  // fifteen-column table is a wall nobody reads.
  field.columns.forEach((column) => {
    const cell = document.createElement("th");
    cell.textContent = column.name;
    head.append(cell);
  });
  if (field.actions.length) head.append(document.createElement("th"));
  table.append(head);

  const fieldsFor = (row, offset) =>
    field.columns.concat(field.detail || []).map((column, i) => ({
      label: column.name,
      kind: column.kind,
      options: column.options || [],
      value: row[offset + i] === undefined ? "" : row[offset + i],
    }));

  field.rows.forEach((row) => {
    table.append(renderRow(field, index, row, field.rows.indexOf(row)));
  });
  wrap.append(table);

  // The rendered inputs are the source of truth; read them back before any
  // structural change so a half-typed row is not lost.
  const rowsNow = () => Array.from(table.rows).slice(1).map((tr) =>
    Array.from(tr.querySelectorAll("input, select")).map((c) =>
      c.type === "checkbox" ? c.checked : c.value)
      // keep the detail cells of the row this row came from
      .concat(JSON.parse(tr.dataset.detail || "[]")));

  const syncSelection = () => {
    Array.from(table.rows).slice(1).forEach((tr, i) => {
      tr.classList.toggle("selected", String(i) === wrap.dataset.selected);
    });
  };
  const select = (i) => { wrap.dataset.selected = String(i); syncSelection(); };
  const commit = (rows) => {
    // Append, do not insert at rows[1]: inserting at a fixed index reverses
    // the list, because each new row lands before the previously inserted one.
    while (table.rows.length > 1) table.deleteRow(1);
    rows.forEach((row, i) => table.appendChild(renderRow(field, index, row, i)));
    syncSelection();
  };

  if (field.actions.length) {
    const bar = document.createElement("div");
    bar.className = "table-actions";
    const selectedIndex = () => {
      const i = Number(wrap.dataset.selected);
      return Number.isNaN(i) ? -1 : i;
    };

    if (field.actions.includes("add")) {
      bar.append(tableButton("Add", () => {
        const rows = rowsNow();
        const blank = field.columns.map((c) =>
          c.kind === "menu" ? (c.options || [""])[0] : "");
        const detail = (field.detail || []).map((c) =>
          c.kind === "menu" ? (c.options || [""])[0] : "");
        rows.push(blank.concat(detail));
        commit(rows);
        select(rows.length - 1);
      }));
    }
    if (field.actions.includes("edit")) {
      bar.append(tableButton("Edit", () => {
        const i = selectedIndex();
        if (i < 0) return;
        openRowPage(field, index, i, rowsNow, commit, select);
      }));
    }
    if (field.actions.includes("remove")) {
      bar.append(tableButton("Remove", () => {
        const i = selectedIndex();
        if (i < 0) return;
        const rows = rowsNow();
        rows.splice(i, 1);
        commit(rows);
        select(-1);
      }));
    }
    if (field.actions.includes("up")) {
      bar.append(tableButton("Up", () => {
        const i = selectedIndex();
        if (i <= 0) return;
        const rows = rowsNow();
        [rows[i - 1], rows[i]] = [rows[i], rows[i - 1]];
        commit(rows);
        select(i - 1);
      }));
    }
    if (field.actions.includes("down")) {
      bar.append(tableButton("Down", () => {
        const i = selectedIndex();
        const rows = rowsNow();
        if (i < 0 || i >= rows.length - 1) return;
        [rows[i + 1], rows[i]] = [rows[i], rows[i + 1]];
        commit(rows);
        select(i + 1);
      }));
    }
    if (field.actions.includes("test")) {
      bar.append(tableButton("Test", () => {
        const i = selectedIndex();
        if (i < 0) return;
        const url = rowsNow()[i][1] || "";
        showNotice(`testing ${url} ...`, "info");
        fetch(`/api/source/test?url=${encodeURIComponent(url)}`)
          .then((r) => r.text())
          .then((text) => showNotice(text.trim() || "no answer", "info"))
          .catch((e) => showNotice(e.message, "error"));
      }));
    }
    wrap.append(bar);
  }

  return wrap;
}

/* --- the row's own page ------------------------------------------------
   A row that carries more than the summary columns gets a page of its own,
   opened by `edit`: the row's detail fields, grouped, with Save and Cancel.
   Cancel leaves the row as it was.  docs/pages.md, "Tables". */

function openRowPage(field, tableIndex, rowIndex, rowsNow, commit, select) {
  const row = rowsNow()[rowIndex];
  // The row page shows the row's own fields: its detail columns.  A table
  // without detail columns collects everything in its summary, and then the
  // page is the whole row.  docs/pages.md, "Tables".
  const hasDetail = (field.detail || []).length > 0;
  const columns = hasDetail ? field.detail : field.columns;
  const offset = hasDetail ? field.columns.length : 0;

  const overlay = document.createElement("div");
  overlay.className = "row-page";
  overlay.id = "row-page";

  const panel = document.createElement("div");
  panel.className = "row-page-panel";

  const title = document.createElement("h2");
  // The first summary column identifies the row: that is the name the
  // operator used to pick it.
  const identity = field.columns.length ? row[0] : `row ${rowIndex + 1}`;
  title.textContent = `${field.label}: ${identity}`;
  panel.append(title);

  const form = document.createElement("div");
  form.className = "row-page-fields";
  const inputs = [];
  columns.forEach((column, i) => {
    const wrap = document.createElement("div");
    wrap.className = "field";
    const label = document.createElement("label");
    label.textContent = column.name;
    wrap.append(label);
    let control;
    if (column.kind === "menu") {
      control = document.createElement("select");
      (column.options || []).forEach((option) => {
        const element = document.createElement("option");
        element.value = option;
        element.textContent = option;
        element.selected = option === row[offset + i];
        control.append(element);
      });
    } else if (column.kind === "secret" || column.kind === "password") {
      // A secret cell masks what is typed.  docs/pages.md: the value is never
      // written to the transcript, a log or the DOM's text.
      control = document.createElement("input");
      control.type = "password";
      control.autocomplete = "off";
      control.value = row[offset + i] === undefined ? "" : row[offset + i];
    } else if (column.kind === "check") {
      control = document.createElement("input");
      control.type = "checkbox";
      control.checked = row[offset + i] === true || row[offset + i] === "yes";
    } else {
      control = document.createElement("input");
      control.type = "text";
      control.value = row[offset + i] === undefined ? "" : row[offset + i];
    }
    inputs.push(control);
    wrap.append(control);
    form.append(wrap);
  });
  panel.append(form);

  const bar = document.createElement("div");
  bar.className = "row-page-actions";
  const cancel = tableButton("Cancel", () => overlay.remove());
  const save = tableButton("Save", () => {
    const rows = rowsNow();
    const edited = inputs.map((c) =>
      c.type === "checkbox" ? c.checked : c.value);
    // Detail cells replace the row's tail; summary cells stay as they were.
    rows[rowIndex] = hasDetail
      ? rows[rowIndex].slice(0, offset).concat(edited)
      : edited;
    commit(rows);
    select(rowIndex);
    overlay.remove();
  });
  bar.append(cancel, save);
  panel.append(bar);

  overlay.append(panel);
  // Clicking the dimmed background cancels, like any dialog.
  overlay.addEventListener("click", (event) => {
    if (event.target === overlay) overlay.remove();
  });
  document.body.append(overlay);
}

function tableButton(label, onClick) {
  const button = document.createElement("button");
  button.type = "button";
  button.className = "table-action";
  button.textContent = label;
  button.addEventListener("click", onClick);
  return button;
}

function renderRow(field, index, row, rowIndex) {
  const tr = document.createElement("tr");
  tr.dataset.row = String(rowIndex);
  // The summary cells are inputs; the detail cells are not drawn here but
  // must travel with the row (up/down/remove rebuild rows from the DOM), so
  // they ride on the element.
  tr.dataset.detail = JSON.stringify(row.slice(field.columns.length));
  // Read the row number from the element, not from the closure: commit()
  // rebuilds rows, and a closure would keep pointing at the old position.
  const select = () => {
    const wrap = tr.closest(".table-wrap");
    if (!wrap || !wrap.querySelector(".table-actions")) return;
    wrap.dataset.selected = tr.dataset.row;
    Array.from(wrap.querySelectorAll("tr")).forEach((r) =>
      r.classList.toggle("selected", r === tr));
  };
  tr.addEventListener("mousedown", select, true);
  tr.addEventListener("click", select);

  field.columns.forEach((column, columnIndex) => {
    const td = document.createElement("td");
    const value = row[columnIndex] === undefined ? "" : row[columnIndex];
    let control;
    if (column.kind === "menu") {
      control = document.createElement("select");
      (column.options || []).forEach((option) => {
        const element = document.createElement("option");
        element.value = option;
        element.textContent = option;
        element.selected = option === value;
        control.append(element);
      });
    } else if (column.kind === "secret" || column.kind === "password") {
      // A secret summary cell is masked too, so a passphrase typed into the
      // table is never shown in clear on the page or in a screenshot.
      control = document.createElement("input");
      control.type = "password";
      control.autocomplete = "off";
      control.value = value;
    } else if (column.kind === "check") {
      control = document.createElement("input");
      control.type = "checkbox";
      control.checked = value === true || value === "yes";
    } else {
      control = document.createElement("input");
      control.type = "text";
      control.value = value;
    }
    td.append(control);
    tr.append(td);
  });
  return tr;
}

function render() {
  document.getElementById("page-title").textContent = state.title;
  document.getElementById("page-intro").textContent = state.intro;

  const form = document.getElementById("form");
  form.replaceChildren(...state.fields.map(renderField));
  appendActions(form);

  document.getElementById("back").disabled = !state.canBack;
  // The settings screen has no Next: Install is the only way forward there
  // (docs/pages.md, "Steps and pages"), so the button is hidden rather than
  // merely disabled — a disabled Next invites the operator to look for a
  // reason it is off.
  const next = document.getElementById("next");
  next.disabled = !state.canNext;
  next.hidden = !state.canNext && state.step === "review";
  dirty = false;
}

/* --- The confirm, the start, and the progress they report ------------- */

function actionButton(label, id, handler) {
  const button = document.createElement("button");
  button.id = id;
  button.type = "button";
  button.textContent = label;
  button.addEventListener("click", handler);
  return button;
}

function appendActions(form) {
  if (state.step === "review") {
    form.append(actionButton("Confirm and prepare", "confirm-install",
                             confirmInstall));
    // docs/contract.md §5 and docs/pages.md, "The settings screen": the
    // reviewed declaration and the answers may be saved to removable media,
    // and saving is how a configuration leaves the installer.
    form.append(actionButton("Save configuration…", "save-configuration",
                             saveConfiguration));
  }
  if (state.step === "install") {
    form.append(actionButton("Start the installation", "start-install",
                             startInstall));
    const box = document.createElement("div");
    box.id = "progress";
    form.append(box);
    // Ask once as soon as the page is drawn: a run that is already going (or
    // already finished) must show its state without the operator pressing
    // anything.
    pollProgress();
  }
}

async function saveConfiguration() {
  // The declaration and the answers go to a directory the operator names -- a
  // mounted medium, a USB stick, a share.  The server validates the path; this
  // only asks for it and reports where the files landed.
  const directory = window.prompt(
    "Save config.scm and answers.scm to which directory?",
    "/mnt");
  if (!directory) return;
  try {
    const doc = await request("/api/review/save", {
      method: "POST",
      headers: { "content-type": "application/xml" },
      body: `<request><directory>${escapeXml(directory)}</directory></request>`,
    });
    const files = Array.from(doc.querySelectorAll("saved > file > path"))
      .map((node) => node.textContent);
    showNotice(`Saved to ${files.join(" and ")}`);
  } catch (error) {
    showNotice(error.detail || error.message, "error");
  }
}

async function confirmInstall() {
  // The first confirmation the contract asks for: this erases the target.
  try {
    await request("/api/install/begin", { method: "POST" });
    showNotice(null);
    // Review was an action page; the confirm is what makes Install reachable.
    await goTo(10);
  } catch (error) {
    showNotice(error.detail || error.message, "error");
  }
}

async function startInstall() {
  try {
    await request("/api/install/run", { method: "POST" });
    showNotice(null);
    progress.stage = "installing";
    await pollProgress();
  } catch (error) {
    showNotice(error.detail || error.message, "error");
  }
}

const progress = { stage: "idle", log: "", error: "", logFile: "" };

async function pollProgress() {
  try {
    const doc = await request("/api/progress");
    const root = doc.documentElement;
    progress.stage = root.getAttribute("stage") || "idle";
    progress.logFile = root.getAttribute("log-file") || "";
    const log = root.querySelector("log");
    progress.log = log ? log.textContent : "";
    const error = root.querySelector("error");
    progress.error = error ? error.textContent : "";
    const box = document.getElementById("progress");
    if (box) showProgress(box);
    // Keep polling while work is in flight; a stage that has settled is not
    // polled again, or the page would fight the operator's next action.
    if (progress.stage === "installing" || progress.stage === "preparing") {
      setTimeout(pollProgress, 2000);
    }
  } catch (error) {
    showNotice(error.detail || error.message, "error");
  }
}

function showProgress(box) {
  box.replaceChildren();

  // The stage, in words the operator can act on (docs/pages.md, "Progress
  // and the end of the run").
  const stage = document.createElement("p");
  stage.id = "progress-stage";
  stage.dataset.stage = progress.stage;
  stage.textContent = {
    idle: "Nothing is running yet.",
    preparing: "Preparing the target…",
    installing: "Installing — this usually takes 10–30 minutes.",
    done: "Installation finished.",
    failed: "The installation failed.",
  }[progress.stage] || progress.stage;
  box.append(stage);

  if (progress.error) {
    const error = document.createElement("p");
    error.className = "progress-error";
    error.textContent = progress.error;
    box.append(error);
  }

  if (progress.logFile) {
    const where = document.createElement("p");
    where.className = "progress-logfile";
    where.textContent = `Full log: ${progress.logFile}`;
    box.append(where);
  }

  if (progress.log) {
    const pre = document.createElement("pre");
    pre.id = "progress-log";
    pre.textContent = progress.log;
    pre.scrollTop = pre.scrollHeight;
    box.append(pre);
  }

  // The finish state: the page stops collecting here, so the only control
  // left is what to do next.
  if (progress.stage === "done" || progress.stage === "failed") {
    const bar = document.createElement("div");
    bar.className = "finish-actions";
    if (progress.stage === "failed") {
      bar.append(actionButton("Retry", "retry-install", startInstall));
    }
    bar.append(actionButton("Reboot", "reboot", () => {
      showNotice("Reboot from the console when you are ready; this page does "
                 + "not restart the machine for you.", "info");
    }));
    box.append(bar);
  }
}

/* --- API ------------------------------------------------------------- */

async function request(path, options) {
  const response = await fetch(path, options);
  const doc = parseXml(await response.text());
  const error = xmlError(doc);
  if (!response.ok || error) {
    const failure = new Error(error || response.statusText);
    failure.detail = error;
    throw failure;
  }
  return doc;
}

async function load() {
  try {
    applyPage(await request("/api/wizard"));
    showNotice(null);
    renderSteps();
    render();
  } catch (error) {
    showNotice(
      `The installer's web API is not reachable at /api/wizard. ` +
        `Start the installer, or open this page from it. (${error.message})`,
      "error",
    );
  }
}

function valueXml(value) {
  // A plain value is its text; a table's value is its rows (docs/webui.md,
  // "Tables on the wire"), so the server never has to guess which it got.
  if (Array.isArray(value)) {
    return value
      .map((row) =>
        "<row>" +
        row.map((cell) => `<cell>${escapeXml(cell)}</cell>`).join("") +
        "</row>")
      .join("");
  }
  return escapeXml(value);
}

async function stageValues() {
  // Always submit what the page holds, not only when a change event was seen:
  // the operator may have typed into a field, edited a table cell, or the
  // value may have changed without a change event (a table row reordered by
  // its buttons sets the data directly).  A dirty flag that misses one of
  // those silently drops the answer and the page appears to ignore Next.
  const values = collectValues();
  if (!values.length) return;
  const body =
    "<values>" +
    values.map((value) => `<value>${valueXml(value)}</value>`).join("") +
    "</values>";
  await request("/api/wizard/values", {
    method: "POST",
    headers: { "Content-Type": "application/xml" },
    body,
  });
  dirty = false;
}

async function goTo(index) {
  try {
    applyPage(
      await request("/api/wizard/jump", {
        method: "POST",
        headers: { "Content-Type": "application/xml" },
        body: `<jump><index>${index}</index></jump>`,
      }),
    );
    showNotice(null);
    renderSteps();
    render();
  } catch (error) {
    showNotice(error.detail || error.message, "error");
  }
}

async function advance(direction) {
  try {
    await stageValues();
    applyPage(await request(`/api/wizard/${direction}`, { method: "POST" }));
    showNotice(null);
    renderSteps();
    render();
  } catch (error) {
    showNotice(error.detail || error.message, "error");
  }
}

document.getElementById("next").addEventListener("click", () => advance("next"));
document.getElementById("back").addEventListener("click", () => advance("back"));

initChrome();
load();
