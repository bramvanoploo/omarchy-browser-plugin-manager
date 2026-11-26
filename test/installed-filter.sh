#!/bin/bash
# Smoke test for the catalog page's "Installed" category chip (catalog.js):
# chip placement/count/icon, card hiding incl. built-in cards (counted as
# installed, never given a button), site copy-button takeover, disabled
# buttons left alone, and the browse-all takeover. catalog.js runs in a
# node vm against a fake DOM supporting only the selectors and methods the
# script actually uses (node-vm pattern from extension-guards.sh).
#
# Usage: test/installed-filter.sh   (exit 0 = all checks pass)
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CAT="$REPO_ROOT/browser/extension/catalog.js"
[[ -f "$CAT" ]] || { echo "missing $CAT" >&2; exit 1; }

CAT="$CAT" node - <<'NODE'
const fs = require("node:fs");
const vm = require("node:vm");

let failures = 0;
const check = (label, ok) => {
  if (!ok) failures += 1;
  console.log(`${ok ? "ok   " : "FAIL "} ${label}`);
};

// --- fake DOM ------------------------------------------------------------
// Selector matching covers only the forms catalog.js uses: comma lists of
// tag/.class/[attr] parts, a trailing :not([attr]), and ":scope > ..."
// scoped to direct children. dataset keys map camelCase <-> data-kebab.
const datasetHas = (el, kebab) =>
  el.dataset[kebab.replace(/-(\w)/g, (_m, c) => c.toUpperCase())] !== undefined;
const parsePart = (part) => {
  const m = part.match(/^([a-z0-9]+)?((?:\.[\w-]+)*)((?:\[[\w-]+(?:="[^"]*")?\])*)((?::not\(\[([\w-]+)\]\))?(?::disabled)?)?$/i);
  if (!m) throw new Error(`fake DOM cannot parse selector part: ${part}`);
  const attrs = [...part.matchAll(/\[([\w-]+)(?:="([^"]*)")?\]/g)];
  return {
    tag: m[1] ? m[1].toLowerCase() : null,
    classes: [...part.matchAll(/\.([\w-]+)/g)].map((x) => x[1]),
    attrs: attrs.map((a) => [a[1], a[2]]),
    not: (part.match(/:not\(\[([\w-]+)\]\)/) || [])[1] || null,
    disabled: part.includes(":disabled"),
  };
};
const matchesPart = (el, part) => {
  const p = parsePart(part);
  if (p.tag && el.tagName !== p.tag) return false;
  for (const c of p.classes) if (!el.classList.contains(c)) return false;
  for (const [name, value] of p.attrs) {
    if (name.startsWith("data-")) {
      if (!datasetHas(el, name.slice(5))) return false;
    } else if (el.getAttribute(name) === null) return false;
  }
  if (p.disabled && el.disabled !== true) return false;
  if (p.not && datasetHas(el, p.not)) return false;
  return true;
};

class ClassList {
  constructor(el) {
    this.el = el;
    this.items = new Set();
  }
  add(...names) { names.forEach((n) => this.items.add(n)); }
  remove(...names) { names.forEach((n) => this.items.delete(n)); }
  contains(name) { return this.items.has(name); }
  toggle(name, on) { if (on) this.items.add(name); else this.items.delete(name); }
}

class El {
  constructor(tagName) {
    this.tagName = tagName.toLowerCase();
    this.children = [];
    this.parentElement = null;
    this.dataset = {};
    this.attrs = {};
    this.listeners = {};
    this.style = {};
    this.classList = new ClassList(this);
  }
  get className() { return [...this.classList.items].join(" "); }
  set className(value) {
    this.classList.items = new Set(String(value).split(/\s+/).filter(Boolean));
  }
  setAttribute(name, value) { this.attrs[name] = String(value); }
  getAttribute(name) { return name in this.attrs ? this.attrs[name] : null; }
  set textContent(value) { this._text = String(value); }
  get textContent() { return this._text ?? this.children.map((c) => c.textContent).join(""); }
  append(...nodes) { for (const n of nodes) { n.parentElement = this; this.children.push(n); } }
  insertBefore(node, ref) {
    node.parentElement = this;
    const at = Math.max(this.children.indexOf(ref), 0);
    this.children.splice(at, 0, node);
  }
  remove() {
    const at = this.parentElement ? this.parentElement.children.indexOf(this) : -1;
    if (at >= 0) this.parentElement.children.splice(at, 1);
    this.parentElement = null;
  }
  replaceWith(node) {
    const parent = this.parentElement;
    if (!parent) return;
    const at = parent.children.indexOf(this);
    parent.children[at] = node;
    node.parentElement = parent;
    this.parentElement = null;
  }
  get firstElementChild() { return this.children[0] || null; }
  get lastElementChild() { return this.children[this.children.length - 1] || null; }
  get nextElementSibling() {
    const sibs = this.parentElement ? this.parentElement.children : [];
    return sibs[sibs.indexOf(this) + 1] || null;
  }
  matches(selector) { return selector.split(",").some((p) => matchesPart(this, p.trim())); }
  closest(selector) {
    for (let node = this; node; node = node.parentElement) {
      if (node.matches(selector)) return node;
    }
    return null;
  }
  addEventListener(type, handler) { (this.listeners[type] ||= []).push(handler); }
  dispatch(type) { (this.listeners[type] || []).forEach((h) => h({ isTrusted: true })); }
  click() { this.dispatch("click"); }
  descendants() { return [...this.children, ...this.children.flatMap((c) => c.descendants())]; }
  querySelectorAll(selector) {
    const parts = selector.split(",").map((p) => p.trim());
    if (parts.some((p) => p.startsWith(":scope >"))) {
      const rest = parts.map((p) => p.replace(":scope > ", ""));
      return this.children.filter((c) => rest.some((r) => c.matches(r)));
    }
    return this.descendants().filter((el) => el.matches(selector));
  }
  querySelector(selector) { return this.querySelectorAll(selector)[0] || null; }
}

// Registry-driven: document-level queries answer from arrays the test owns
// (site renders replace innerHTML wholesale; the test simulates that).
const registry = new Map();
const byId = new Map();
const documentStub = {
  hidden: false,
  addEventListener() {},
  getElementById(id) { return byId.get(id) || null; },
  createElement(tagName) { return new El(tagName); },
  querySelectorAll(selector) { return registry.get(selector) || []; },
  querySelector() { return null; },
};

// --- page fixture ----------------------------------------------------------
const card = (id) => {
  const el = new El("article");
  el.classList.add("plugin-card");
  el.dataset.cardPlugin = id;
  return el;
};
const installBtn = (pluginId, { disabled = false } = {}) => {
  const el = new El("button");
  el.classList.add("card-install");
  el.dataset.copyCommand = `omarchy plugin install ${pluginId}`;
  el.dataset.pluginId = pluginId;
  if (disabled) el.disabled = true;
  return el;
};

// a: installable community plugin, installed on this machine.
const aCard = card("a");
const aCopy = installBtn("a");
aCard.append(aCopy);
// b: community plugin with the site's normal copy-install button, not
// installed on this machine.
const bCard = card("b");
const bCopy = installBtn("b");
bCard.append(bCopy);
// x: built-in plugin card - site renders a plain "View source" link.
const xCard = card("x");
const xLink = new El("a");
xLink.classList.add("card-install", "builtin-source-action");
xCard.append(xLink);
// c: community plugin, installed, no copy button (manual install).
const cCard = card("c");
const cSpan = new El("span");
cSpan.classList.add("card-install", "unavailable");
cSpan.textContent = "Manual";
cCard.append(cSpan);

const cardArticleEls = [aCard, bCard, xCard, cCard];
const cardEls = [...cardArticleEls]; // filter also hides split tiles
registry.set("article[data-card-plugin]", cardArticleEls);
registry.set("button.card-install[data-copy-command]:not([data-pi-seen])", [aCopy, bCopy]);
registry.set("#plugin-grid article[data-card-plugin], #split-grid [data-split-plugin]", cardEls);
registry.set('button.card-install[data-pi-state="install"], button.card-install[data-pi-state="uninstall"], button.card-install[data-pi-state="update"]', []);
registry.set("[data-pi-passive-ribbon]", []);

const categoryRoot = new El("div");
categoryRoot.id = "category-filters";
const siteChip = new El("button");
siteChip.className = "category-button active";
categoryRoot.append(siteChip);
byId.set("category-filters", categoryRoot);

const viewToggle = new El("div");
let viewButtonClicked = 0;
const viewButton = new El("button");
viewButton.addEventListener("click", () => {
  viewButtonClicked += 1;
  viewToggle.hidden = true; // what the site does when browse-all switches on
  viewDock.hidden = false;
});
byId.set("catalog-view-toggle", viewToggle);
byId.set("catalog-view-button", viewButton);
const viewDock = new El("div");
viewDock.hidden = true;
let dockButtonClicked = 0;
const dockButton = new El("button");
dockButton.addEventListener("click", () => {
  dockButtonClicked += 1;
  viewDock.hidden = true;
  viewToggle.hidden = false;
});
byId.set("catalog-view-dock", viewDock);
byId.set("catalog-view-dock-button", dockButton);
const clearEl = new El("button");
byId.set("clear-filters", clearEl);

const catalog = [
  { id: "a", name: "A", sourceType: "community", installAvailable: true, upstreamCheckStatus: "ok", installCommand: "omarchy plugin install a", repo: "https://github.com/o/a" },
  { id: "b", name: "B", sourceType: "community", installAvailable: true, upstreamCheckStatus: "ok", installCommand: "omarchy plugin install b", repo: "https://github.com/o/b" },
  { id: "c", name: "C", sourceType: "community", installAvailable: false },
  { id: "x", name: "X", sourceType: "builtin", builtIn: true },
];
const statuses = [{ id: "a", installed: true, enabled: true }, { id: "c", installed: true, enabled: true }];

let statusAllRequested = false;
let syncInterval = null;
const sandbox = {
  console,
  document: documentStub,
  getComputedStyle: () => ({ position: "static" }),
  MutationObserver: class { observe() {} },
  setInterval: (fn) => { syncInterval = fn; return 0; },
  setTimeout: (fn) => { fn(); return 0; },
  PlugBrug: {
    talkToHost: async (message) => {
      if (message.type === "ping") return { ok: true, host: "/bin/host", version: "test" };
      if (message.type === "status_all") { statusAllRequested = true; return { ok: true, plugins: statuses }; }
      return null;
    },
    // Mirrors the real util.js installable() rule for this fixture.
    installable: (plugin) => Boolean(
      plugin && plugin.installAvailable && plugin.upstreamCheckStatus !== "failed" &&
      !plugin.builtIn && (plugin.installCommand || "").length > 0 &&
      /^https:\/\/github\.com\/[^/]+\/[^/]+$/.test(plugin.repo || "")
    ),
    loadCatalog: async () => ({ plugins: catalog }),
    injectStyles: () => {},
  },
};
sandbox.window = sandbox;
vm.createContext(sandbox);
vm.runInContext(fs.readFileSync(process.env.CAT, "utf8"), sandbox, { filename: "catalog.js" });

const flush = () => new Promise((resolve) => setTimeout(resolve, 30));

(async () => {
  await flush();

  // Chip: last chip in the bar, label "Installed", install-button icon,
  // count scoped to the active source list (a + c installed = 2).
  const chip = categoryRoot.children[1];
  check("Installed chip appended after the site chips",
    categoryRoot.children.length === 2 && chip && chip.dataset.piInstalledFilter === "1");
  check("Chip label is Installed",
    chip && [...chip.children].some((el) => el.textContent === "Installed"));
  check("Chip icon is the install-button icon",
    chip && chip.children[0].classList.contains("pi-icon-install"));
  check("Chip count span shows the installed count",
    chip && chip.children[chip.children.length - 1].textContent === "2");

  const hidden = (el) => el.classList.contains("pi-filter-hidden");

  // Takeover: activating the chip clicks the site's browse-all button.
  chip.dispatch("click");
  check("Activate clicks the site's show-all button", viewButtonClicked === 1);
  check("Installed card stays visible", !hidden(aCard));
  check("Not-installed card is hidden", hidden(bCard));
  check("Built-in card stays visible (built-ins count as installed)", !hidden(xCard));
  check("Chip marked active", chip.classList.contains("active"));

  // The extension takes over installed cards: the site's own copy-install
  // button is replaced by the labelled Uninstall button...
  await flush();
  const aButton = aCard.querySelectorAll("button").find((el) => el.dataset.piState === "uninstall");
  check("Installed card gets the labelled Uninstall button",
    aButton && aButton.textContent.includes("Uninstall"));
  // ...the site copy-install-command button is gone (installed plugin),
  check("Site copy-install button removed from installed card", !aCard.children.includes(aCopy));
  // ...a not-installed plugin keeps its copy button and gets an Install button,
  check("Not-installed card gets extension Install button next to copy",
    bCard.children.includes(bCopy)
    && bCard.children.some((el) => el.classList.contains("pi-card-button") && el.dataset.piState === "install"));
  // ...and an installed but not installable plugin (no site button) gets an
  // Uninstall button in place of its manual span.
  check("Installed manual-install card gets an Uninstall button",
    cCard.children.some((el) => el.classList.contains("pi-card-button") && el.dataset.piState === "uninstall"));
  // Built-ins never get an uninstall button (they can only be disabled).
  check("Built-in card keeps its site link, no extension button",
    xCard.children.includes(xLink) && !xCard.children.some((el) => el.classList.contains("pi-card-button")));

  // Deactivating hands browse-all back to the site's dock button.
  chip.dispatch("click");
  check("Deactivate clicks the site's dock button", dockButtonClicked === 1);
  check("All cards visible again", cardEls.every((el) => !hidden(el)));
  check("Chip no longer active", !chip.classList.contains("active"));

  // The site's Reset button clears the extension filter too.
  chip.dispatch("click"); // re-activate
  await flush();
  clearEl.dispatch("click");
  check("Site Reset clears the extension filter",
    !chip.classList.contains("active") && cardEls.every((el) => !hidden(el)));
  check("Site Reset hands browse-all back", dockButtonClicked === 2);

  // State sync keeps the chip count current (c uninstalled on the desktop).
  statuses.length = 0;
  statuses.push({ id: "a", installed: true, enabled: true });
  await syncInterval();
  await flush();
  check("Chip count follows host state",
    chip.children[chip.children.length - 1].textContent === "1");
  chip.dispatch("click"); // filter on again: hiding uses the fresh snapshot
  check("Freshly uninstalled plugin is hidden", hidden(cCard));
  check("Still-installed plugin stays visible", !hidden(aCard));

  process.exit(failures === 0 ? 0 : 1);
})().catch((e) => { console.error(e); process.exit(2); });
NODE
status=$?
exit "$status"
