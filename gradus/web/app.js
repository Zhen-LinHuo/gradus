/* app.js — the browser client for the installer's core.
 *
 * The core owns the state; this file only renders what it is given and posts
 * what the operator typed. It never decides whether an answer is acceptable:
 * every transition goes through /api/wizard/next, which runs the same
 * validation the console front-end calls.
 */

const STYLES = ["apple", "expo", "dell-1996", "opencode"];
const STORAGE_STYLE = "gradus.style";
const STORAGE_THEME = "gradus.theme";

let state = null;

/* --- style and theme ------------------------------------------------- */

function applyStyle(style) {
  document.getElementById("tokens").href = `tokens/${style}.css`;
  document.querySelectorAll(".theme").forEach((button) => {
    button.setAttribute("aria-pressed", String(button.dataset.style === style));
  });
  localStorage.setItem(STORAGE_STYLE, style);
}

function applyTheme(theme) {
  document.documentElement.dataset.theme = theme;
  localStorage.setItem(STORAGE_THEME, theme);
}

function initChrome() {
  const saved = localStorage.getItem(STORAGE_STYLE);
  applyStyle(STYLES.includes(saved) ? saved : "opencode");
  applyTheme(localStorage.getItem(STORAGE_THEME) || "light");

  document.querySelectorAll(".theme").forEach((button) => {
    button.addEventListener("click", () => applyStyle(button.dataset.style));
  });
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
  state.steps.forEach((step) => {
    const item = document.createElement("li");
    const button = document.createElement("button");
    button.type = "button";
    button.className = "step";
    button.textContent = `${step.index}. ${step.title}`;
    button.dataset.state = step.state;
    if (step.index === state.index) button.setAttribute("aria-current", "step");
    button.addEventListener("click", () => goTo(step.index));
    item.append(button);
    list.append(item);
  });
}

function renderField(field) {
  const wrap = document.createElement("div");
  wrap.className = "field";

  const label = document.createElement("label");
  label.textContent = field.label;
  label.htmlFor = `field-${field.name}`;
  wrap.append(label);

  let control;
  switch (field.kind) {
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
    control.id = `field-${field.name}`;
    control.name = field.name;
    if (field.kind !== "check") control.value = field.value ?? "";
    if (field.kind === "check") control.checked = Boolean(field.value);
    control.addEventListener("change", () => setValue(field.name, control));
  }
  wrap.append(control);

  if (field.hint) {
    const hint = document.createElement("p");
    hint.className = "field-hint";
    hint.textContent = field.hint;
    wrap.append(hint);
  }

  return wrap;
}

function render() {
  document.getElementById("page-title").textContent = state.title;
  document.getElementById("page-intro").textContent = state.intro || "";

  const form = document.getElementById("form");
  form.replaceChildren(...state.fields.map(renderField));

  document.getElementById("back").disabled = !state.canBack;
  document.getElementById("next").disabled = !state.canNext;
}

/* --- API ------------------------------------------------------------- */

async function request(path, options) {
  const response = await fetch(path, {
    headers: { "Content-Type": "application/json" },
    ...options,
  });
  const body = await response.json();
  if (!response.ok) {
    const error = new Error(body.error || response.statusText);
    error.detail = body.detail;
    throw error;
  }
  return body;
}

async function load() {
  try {
    state = await request("/api/wizard");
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

async function setValue(name, control) {
  const value = control.type === "checkbox" ? control.checked : control.value;
  try {
    await request("/api/wizard/values", {
      method: "POST",
      body: JSON.stringify({ name, value }),
    });
    showNotice(null);
  } catch (error) {
    showNotice(error.detail || error.message, "error");
  }
}

async function goTo(index) {
  try {
    state = await request("/api/wizard/jump", {
      method: "POST",
      body: JSON.stringify({ index }),
    });
    showNotice(null);
    renderSteps();
    render();
  } catch (error) {
    showNotice(error.detail || error.message, "error");
  }
}

async function advance(direction) {
  try {
    state = await request(`/api/wizard/${direction}`, { method: "POST" });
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
