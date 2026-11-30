#!/usr/bin/env bash
# Regression test: the Installed source filter in catalog.js.
#
# Runs catalog.js in a node vm with a small DOM shim and checks that:
#   - an "Installed" source button (install icon + spinner + label + combined
#     installed count across community AND built-in plugins) is appended to
#     #source-filters, right of the site's Built-in button;
#   - clicking it shows a spinner + hides the list while assembling, then
#     builds ONE combined list: site source buttons lose .active, the URL
#     gets ?source=installed, browse-all is switched on, not-installed cards
#     hide, and the other source's installed cards are harvested into the
#     grid as clones (the site only ever renders one source); the clones get
#     their action buttons re-wired by the next scan;
#   - All plugins/Enabled/Disabled subfilter buttons appear in the category
#     bar with combined counts and filter the combined list;
#   - clicking it again removes the harvested cards and restores the previous
#     source in the URL;
#   - a source click by the site itself (URL rewrite + re-rendered source
#     buttons) turns the filter off, and a ?source=installed URL (reload or
#     back/forward) turns it on;
#   - built-in plugins never get an uninstall button;
#   - clicking an Install button never clicks the card's site copy button
#     (SECURITY.md: no implicit clipboard writes).
#
# Usage: test/installed-filter.sh   (exit 0 = all checks pass)
set -u

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
CATALOG_JS="${CATALOG_JS:-$REPO_ROOT/browser/extension/catalog.js}"

EXTENSION_CATALOG_JS="$CATALOG_JS" node - <<'NODE'
const fs = require("fs");
const vm = require("vm");

const failures = [];
const check = (label, ok) => { if (!ok) failures.push(label); };

// --- tiny DOM shim ---------------------------------------------------------
class El {
  constructor(tag) {
    this.tagName = String(tag).toUpperCase();
    this.children = [];
    this.attrs = {};
    this.dataset = {};
    this.listeners = {};
    this._text = "";
    this.style = {};
    this.hidden = false;
    this.parentNode = null;
    this._classes = new Set();
    this.classList = {
      add: (...cs) => cs.forEach((c) => this._classes.add(c)),
      remove: (...cs) => cs.forEach((c) => this._classes.delete(c)),
      contains: (c) => this._classes.has(c),
      toggle: (c, on) => (on ? this._classes.add(c) : this._classes.delete(c)),
    };
  }
  get className() { return [...this._classes].join(" "); }
  set className(v) { this._classes = new Set(String(v).split(/\s+/).filter(Boolean)); }
  setAttribute(k, v) {
    this.attrs[k] = String(v);
    if (k.startsWith("data-")) {
      const key = k.slice(5).replace(/-(\w)/g, (_, c) => c.toUpperCase());
      this.dataset[key] = String(v);
    }
  }
  getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; }
  hasAttribute(k) { return k in this.attrs; }
  appendChild(el) { el.parentNode = this; this.children.push(el); return el; }
  append(...nodes) {
    for (const n of nodes) {
      this.appendChild(n instanceof El ? n : Object.assign(new El("#text"), { _text: String(n) }));
    }
  }
  get firstElementChild() { return this.children[0] || null; }
  get parentElement() { return this.parentNode; }
  get lastElementChild() { return this.children[this.children.length - 1] || null; }
  get nextElementSibling() {
    if (!this.parentNode) return null;
    const i = this.parentNode.children.indexOf(this);
    return this.parentNode.children[i + 1] || null;
  }
  get previousElementSibling() {
    if (!this.parentNode) return null;
    const i = this.parentNode.children.indexOf(this);
    return i > 0 ? this.parentNode.children[i - 1] : null;
  }
  contains(el) { let n = el; while (n) { if (n === this) return true; n = n.parentNode; } return false; }
  cloneNode() {
    // Listeners are deliberately NOT copied, mirroring the real cloneNode.
    const c = new El(this.tagName.toLowerCase());
    c._classes = new Set(this._classes);
    c.attrs = { ...this.attrs };
    c.dataset = { ...this.dataset };
    c.style = { ...this.style };
    c.hidden = this.hidden;
    c._text = this._text;
    for (const child of this.children) c.appendChild(child.cloneNode());
    return c;
  }
  insertBefore(el, ref) {
    const i = ref ? this.children.indexOf(ref) : this.children.length;
    if (i < 0) return this.appendChild(el);
    el.parentNode = this;
    this.children.splice(i, 0, el);
    return el;
  }
  remove() {
    if (!this.parentNode) return;
    const i = this.parentNode.children.indexOf(this);
    if (i >= 0) this.parentNode.children.splice(i, 1);
    this.parentNode = null;
  }
  replaceWith(el) { this.parentNode?.insertBefore(el, this); this.remove(); }
  closest(sel) { let n = this; while (n) { if (matches(n, sel)) return n; n = n.parentNode; } return null; }
  matches(sel) { return matches(this, sel); }
  querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
  querySelectorAll(sel) {
    const out = [];
    const walk = (n) => n.children.forEach((c) => { if (matches(c, sel)) out.push(c); walk(c); });
    walk(this);
    return out;
  }
  addEventListener(type, fn) { (this.listeners[type] ||= []).push(fn); }
  dispatch(event) { (this.listeners[event.type] || []).forEach((fn) => fn(event)); }
  click() { this.dispatch({ type: "click", isTrusted: true }); }
  get textContent() { return this._text + this.children.map((c) => c.textContent).join(""); }
  set textContent(v) { this.children = []; this._text = String(v); }
}
// Selector subset: comma lists, tag, .class, [attr], [attr="value"],
// :not(...), :disabled.
const parsePart = (part) => {
  const sels = [];
  let rest = part;
  const notRe = /^:not\((.+)\)/;
  while (rest.length) {
    if (rest.startsWith(":not(")) {
      const m = notRe.exec(rest);
      if (!m) throw new Error("bad selector: " + part);
      sels.push({ kind: "not", inner: parsePart(m[1]) });
      rest = rest.slice(m[0].length);
    } else if (rest.startsWith(":disabled")) {
      sels.push({ kind: "disabled" });
      rest = rest.slice(9);
    } else if (rest.startsWith(".")) {
      const m = /^\.([\w-]+)/.exec(rest);
      sels.push({ kind: "class", v: m[1] });
      rest = rest.slice(m[0].length);
    } else if (rest.startsWith("[")) {
      const m = /^\[([\w-]+)(?:="([^"]*)")?\]/.exec(rest);
      sels.push({ kind: "attr", name: m[1], value: m[2] });
      rest = rest.slice(m[0].length);
    } else {
      const m = /^[a-zA-Z][\w-]*/.exec(rest);
      if (!m) throw new Error("bad selector: " + part);
      sels.push({ kind: "tag", v: m[0].toUpperCase() });
      rest = rest.slice(m[0].length);
    }
  }
  return sels;
};
const parseSelector = (sel) =>
  sel.replace(/^:scope\s*>\s*/, "").split(",").map((p) => parsePart(p.trim()));
const matchesPart = (el, sel) => sel.every((s) => {
  if (s.kind === "tag") return el.tagName === s.v;
  if (s.kind === "class") return el.classList.contains(s.v);
  if (s.kind === "disabled") return "disabled" in el.attrs;
  if (s.kind === "not") return !matchesPart(el, s.inner);
  if (s.name.startsWith("data-")) {
    // Real DOM reflects data-* between attrs and dataset; the shim does not,
    // so accept either side.
    const key = s.name.slice(5).replace(/-(\w)/g, (_, c) => c.toUpperCase());
    const actual = key in el.dataset ? el.dataset[key] : el.attrs[s.name];
    if (actual === undefined) return false;
    return s.value === undefined || actual === s.value;
  }
  if (!(s.name in el.attrs)) return false;
  return s.value === undefined || el.attrs[s.name] === s.value;
});
const matches = (el, sel) => parseSelector(sel).some((parts) => matchesPart(el, parts));

const document = {
  documentElement: new El("html"),
  head: new El("head"),
  body: new El("body"),
  readyState: "complete",
  createElement: (tag) => new El(tag),
  addEventListener: () => {},
  removeEventListener: () => {},
  getElementById: (id) => byId.get(id) || null,
  querySelector: (sel) => document.querySelectorAll(sel)[0] || null,
  querySelectorAll: (sel) => {
    const reg = registry.get(sel);
    // Registry arrays are live-ish snapshots; still apply the selector so
    // parts like :not([data-pi-seen]) work.
    if (reg) return reg.filter((el) => el.parentNode && matches(el, sel));
    // Resolve "#id descendant" selectors live (the site re-renders those roots).
    return sel.split(",").map((s) => s.trim()).flatMap((s) => {
      const m = /^#([\w-]+)\s+(.+)$/.exec(s);
      if (!m) return [];
      const root = byId.get(m[1]);
      return root ? root.querySelectorAll(m[2]) : [];
    });
  },
};
const registry = new Map(); // document-level querySelectorAll (exact-string keys)
const byId = new Map();
const setRegistry = (sel, els) => registry.set(sel, els);

class ResizeObserver { observe() {} unobserve() {} disconnect() {} }
const observers = [];
class MutationObserver {
  constructor(cb) { this.cb = cb; observers.push(this); }
  observe() {} disconnect() {}
  trigger() { this.cb(); }
}
const intervals = [];

// --- page fixture: one grid with the site's card markup --------------------
const makeCard = (id, kind) => {
  const card = new El("article");
  card.setAttribute("data-card-plugin", id);
  card.classList.add("plugin-card");
  if (kind === "copy") {
    const btn = new El("button");
    btn.classList.add("card-install");
    btn.setAttribute("data-copy-command", "omarchy plugin install " + id);
    btn.setAttribute("data-plugin-id", id);
    card.appendChild(btn);
  } else if (kind === "manual") {
    const span = new El("span");
    span.classList.add("card-install", "unavailable");
    span.textContent = "Manual";
    card.appendChild(span);
  } else if (kind === "link") {
    const a = new El("a");
    a.classList.add("card-install", "builtin-source-action");
    a.setAttribute("href", "https://github.com/omarchy-dev/omarchy");
    a.textContent = "View source";
    card.appendChild(a);
  }
  return card;
};

const cards = {
  a: makeCard("a", "copy"),        // installed community plugin, enabled
  b: makeCard("b", "copy"),        // not installed community plugin
  c: makeCard("c", "manual"),      // installed community plugin, disabled
  x: makeCard("x", "link"),        // installed built-in plugin, enabled
};
setRegistry("article[data-card-plugin]", Object.values(cards));
setRegistry("button.card-install[data-copy-command]:not([data-pi-seen])",
  Object.values(cards).flatMap((card) =>
    card.children.filter((n) => n.dataset && "copyCommand" in n.dataset)));

const catalog = {
  a: { id: "a", name: "Alpha", repo: "https://github.com/one/alpha", installCommand: ["omarchy", "plugin", "install", "a"], installAvailable: true, builtIn: false, sourceType: "community" },
  b: { id: "b", name: "Beta", repo: "https://github.com/two/beta", installCommand: ["omarchy", "plugin", "install", "b"], installAvailable: true, builtIn: false, sourceType: "community" },
  c: { id: "c", name: "Gamma", repo: "https://github.com/three/gamma", installCommand: "omarchy plugin install c", installAvailable: false, builtIn: false, sourceType: "community" },
  x: { id: "x", name: "Built in", repo: "https://github.com/omarchy-dev/omarchy", installCommand: "", installAvailable: false, builtIn: true, sourceType: "builtin" },
};

// statuses exactly as the (updated) host status_all sends them: every
// installed plugin, built-ins included, with firstParty and enabled flags.
const statuses = new Map([
  ["a", { id: "a", installed: true, enabled: true, barWidget: false, firstParty: false }],
  ["c", { id: "c", installed: true, enabled: false, barWidget: false, firstParty: false }],
  ["x", { id: "x", installed: true, enabled: true, barWidget: true, firstParty: true }],
]);

// --- sandbox ---------------------------------------------------------------
// Talk like the host so status refreshes during polling keep real data.
const talkToHost = (msg) => {
  if (msg.type === "ping") return Promise.resolve({ ok: true });
  if (msg.type === "status_all") return Promise.resolve({ ok: true, plugins: [...statuses.values()] });
  if (msg.type === "status") {
    const s = statuses.get(msg.id);
    return Promise.resolve(s ? { ...s, ok: true } : { ok: false });
  }
  return { type: msg.type, id: msg.id, ok: true };
};
const clicked = [];
const makeControl = (id, hidden) => {
  const el = new El("button");
  el.id = id;
  byId.set(id, el);
  if (hidden) { el.style.display = "none"; el.hidden = true; }
  el.addEventListener("click", () => clicked.push(id));
  return el;
};
const viewToggle = new El("div"); // the site's show-all toggle wrapper
byId.set("catalog-view-toggle", viewToggle);
const viewButton = makeControl("catalog-view-button", false);
const dockButton = makeControl("catalog-view-dock-button", true);
makeControl("catalog-view-dock", true);
// Mimic the site: browse-all reveals the dock to get back to pages.
viewButton.addEventListener("click", () => {
  for (const el of [dockButton, byId.get("catalog-view-dock")]) {
    el.style.display = "";
    el.hidden = false;
  }
});

const locationStub = { pathname: "/", search: "", hash: "" };
const historyStub = {
  replaceState(_state, _title, url) {
    const m = /\?[^#]*/.exec(String(url));
    locationStub.search = m ? m[0] : "";
  },
};

const sandbox = {
  window: null,
  document,
  location: locationStub,
  history: historyStub,
  URLSearchParams,
  console,
  setTimeout,
  clearTimeout,
  setInterval: (fn) => { intervals.push(fn); return 0; },
  clearInterval: () => {},
  addEventListener: () => {},
  getComputedStyle: (el) => el.style,
  ResizeObserver,
  MutationObserver,
};
sandbox.window = sandbox;

const PlugBrug = {
  talkToHost,
  installable: (p) => Boolean(
    p && p.installAvailable
      && p.upstreamCheckStatus !== "failed"
      && !p.builtIn
      && Array.isArray(p.installCommand) && p.installCommand.length > 0
      && typeof p.repo === "string"
      && /^https:\/\/(www\.)?github\.com\/[^/?#]+\/[^/?#]+\/?$/.test(p.repo)
  ),
  loadCatalog: async () => ({ plugins: Object.values(catalog) }),
  injectStyles: () => {},
  // util.js also owns the ping probe and the corner banner that catalog.js
  // destructures. The banner is mirrored here rather than stubbed to nothing:
  // a no-op would make the "no extension button or ribbon" checks below
  // vacuously true. Selector kept to the class form this sandbox parses.
  pingHost: async () => Boolean(await talkToHost({ type: "ping" })),
  setRibbon: (card, kind) => {
    if (!card) return;
    const ribbon = card.children.find((n) => n.classList && n.classList.contains("pi-ribbon"));
    if (!kind) {
      if (ribbon) ribbon.remove();
      return;
    }
    if (ribbon) return;
    const created = document.createElement("span");
    created.classList.add("pi-ribbon");
    if (kind === "installed") created.classList.add("pi-ribbon--stable");
    const banner = document.createElement("span");
    banner.textContent = kind === "installed" ? "INSTALLED" : "UPDATE";
    created.append(banner);
    card.append(created);
  },
  HOST_PING_TIMEOUT_MS: 2500,
  HOST_STATUS_TIMEOUT_MS: 4000,
  HOST_ACTION_TIMEOUT_MS: 12000,
};
sandbox.PlugBrug = PlugBrug;

const sourceRoot = new El("div");
byId.set("source-filters", sourceRoot);
const makeSourceButton = (source, active) => {
  const btn = new El("button");
  btn.classList.add("source-button");
  if (active) btn.classList.add("active");
  btn.setAttribute("data-source", source);
  btn.setAttribute("aria-pressed", active ? "true" : "false");
  sourceRoot.appendChild(btn);
  return btn;
};
const communityBtn = makeSourceButton("community", true);
const builtinBtn = makeSourceButton("builtin", false);

const categoryRoot = new El("div");
byId.set("category-filters", categoryRoot);
const siteChip = new El("button");
siteChip.classList.add("category-button", "active");
siteChip.setAttribute("data-category", "all");
categoryRoot.appendChild(siteChip);

const grid = new El("div");
byId.set("plugin-grid", grid);
Object.values(cards).forEach((card) => grid.appendChild(card));

// Mimic the site's source switching: the grid re-renders with only that
// source's cards (the real site never mixes sources) and rewrites the URL.
const showCards = (list) => {
  Object.values(cards).forEach((card) => card.remove());
  list.forEach((card) => grid.appendChild(card));
};
communityBtn.addEventListener("click", () => {
  communityBtn.classList.add("active");
  communityBtn.setAttribute("aria-pressed", "true");
  builtinBtn.classList.remove("active");
  builtinBtn.setAttribute("aria-pressed", "false");
  locationStub.search = "";
  showCards([cards.a, cards.b, cards.c]);
});
builtinBtn.addEventListener("click", () => {
  builtinBtn.classList.add("active");
  builtinBtn.setAttribute("aria-pressed", "true");
  communityBtn.classList.remove("active");
  communityBtn.setAttribute("aria-pressed", "false");
  locationStub.search = "?source=builtin";
  showCards([cards.x]);
});

const source = fs.readFileSync(process.env.EXTENSION_CATALOG_JS, "utf8");
const context = vm.createContext(sandbox);
new vm.Script(source, { filename: "catalog.js" }).runInContext(context);

(async () => {
  await new Promise((r) => setTimeout(r, 50)); // let init() finish

  // --- legacy card behavior still holds -----------------------------------
  const findButton = (card, state) =>
    card.children.find((n) => n.dataset && n.dataset.piState === state);

  check("installed card keeps uninstall button", findButton(cards.a, "uninstall"));
  check("install action is labelled", findButton(cards.a, "uninstall")?.textContent.includes("Uninstall"));
  check("uninstalled card gets install button", findButton(cards.b, "install"));
  check("site copy button kept next to extension button",
    cards.b.children.some((n) => n.dataset && "copyCommand" in n.dataset));
  check("unavailable card gets uninstall from passive mount", findButton(cards.c, "uninstall"));
  check("built-in keeps its source link",
    cards.x.children.some((n) => n.classList.contains("builtin-source-action")));
  check("built-in card has no extension button or ribbon",
    !cards.x.children.some((n) => n.dataset && n.dataset.piState) && cards.x.children.length === 1);

  // --- the Installed source button -----------------------------------------
  const installedBtn = sourceRoot.querySelector("button[data-pi-installed-source]");
  check("installed source button exists", installedBtn);
  registry.set("button[data-pi-installed-source]", [installedBtn]);
  check("placed right of the Built-in button",
    sourceRoot.children[1] === builtinBtn && sourceRoot.children[2] === installedBtn);
  check("site source buttons kept intact",
    sourceRoot.children[0] === communityBtn && sourceRoot.children[1] === builtinBtn);
  check("matches site button style", installedBtn.classList.contains("source-button"));
  check("labelled Installed", installedBtn.textContent.includes("Installed"));
  check("count is the combined installed total",
    installedBtn.textContent.includes("3"));
  check("icon first, spinner between icon and label",
    installedBtn.children[0]?.classList.contains("pi-icon-install")
      && installedBtn.children[1].classList.contains("pi-spinner")
      && installedBtn.children[2].textContent.includes("Installed"));

  const hidden = (card) => card.classList.contains("pi-filter-hidden");
  // The interval callback fires syncOnce without returning its promise, so
  // pump it and drain microtasks with a macrotask tick.
  const pump = async () => {
    await intervals[0]();
    await new Promise((r) => setTimeout(r, 0));
  };
  // Drain the async activation chain (harvest clicks + next ticks).
  const settle = async () => {
    for (let i = 0; i < 12; i++) await new Promise((r) => setTimeout(r, 0));
  };
  // The MutationObserver stub never fires on its own: trigger the debounced
  // scan by hand and outwait its debounce.
  const runScan = async () => {
    observers.forEach((o) => o.trigger());
    await new Promise((r) => setTimeout(r, 400));
  };
  const stashOf = (g) => g.children.filter((n) => n.dataset && n.dataset.piStash === "1");
  const registeredClones = new Set();
  const addClones = () => {
    for (const node of stashOf(grid)) {
      if (registeredClones.has(node)) continue;
      registeredClones.add(node);
      registry.get("article[data-card-plugin]").push(node);
    }
  };

  // --- install clicks never touch the clipboard -------------------------------
  // SECURITY.md invariant 8: a cancelled wizard must not leave the install
  // command on the clipboard, so the extension button must never auto-click
  // the card's site copy button. The old bug fired this listener during the
  // install click.
  const copyBtnB = cards.b.children.find((n) => n.dataset && "copyCommand" in n.dataset);
  let copyClicks = 0;
  copyBtnB.addEventListener("click", () => copyClicks++);
  findButton(cards.b, "install").click();
  await settle();
  check("install click never clicks the site copy button", copyClicks === 0);

  // --- activate by click (from the community view) ----------------------------
  installedBtn.click();
  check("spinner + hidden list while assembling",
    installedBtn.dataset.piLoading === "1"
      && document.body.classList.contains("pi-installed-loading"));
  await settle();
  check("spinner state cleared",
    !installedBtn.dataset.piLoading && !document.body.classList.contains("pi-installed-loading"));
  check("button becomes active", installedBtn.classList.contains("active"));
  check("site source buttons lose active state",
    !communityBtn.classList.contains("active") && !builtinBtn.classList.contains("active")
      && communityBtn.getAttribute("aria-pressed") === "false");
  check("sets source=installed in the URL",
    new URLSearchParams(locationStub.search).get("source") === "installed");
  check("browse-all switched on", clicked.includes("catalog-view-button"));
  const builtinClones = stashOf(grid);
  check("built-in cards harvested into the community grid",
    builtinClones.length === 1 && builtinClones[0].getAttribute("data-card-plugin") === "x");
  check("the site's own built-in card left the grid", !grid.children.includes(cards.x));
  check("installed community cards stay visible", !hidden(cards.a) && !hidden(cards.c));
  check("uninstalled card hidden", hidden(cards.b));
  check("harvested built-in card visible", builtinClones.length === 1 && !hidden(builtinClones[0]));
  addClones();
  await runScan();
  check("harvested built-in keeps its source link and gets no extension button",
    builtinClones[0]?.children.some((n) => n.classList.contains("builtin-source-action"))
      && !builtinClones[0]?.children.some((n) => n.dataset && n.dataset.piState));

  // --- subfilters -------------------------------------------------------------
  const subs = categoryRoot.querySelectorAll("button[data-pi-subfilter]");
  check("three subfilters in the Filter bar", subs.length === 3);
  check("site chips kept before subfilters",
    categoryRoot.children[0] === siteChip && categoryRoot.children[1] === subs[0]);
  check("site category chips hidden while Installed is active",
    siteChip.classList.contains("pi-filter-hidden"));
  const subText = categoryRoot.children.slice(1).map((b) => b.textContent).join("|");
  check("subfilter labels and combined counts",
    subText === "All plugins3|Enabled2|Disabled1");
  const subFor = (kind) => subs.find((b) => b.dataset.piSubfilter === kind);
  check("All plugins active by default",
    subFor("all").classList.contains("active")
      && !subFor("enabled").classList.contains("active")
      && !subFor("disabled").classList.contains("active"));
  subFor("enabled").click();
  check("Enabled hides the disabled cards",
    !hidden(cards.a) && hidden(cards.c) && builtinClones.length === 1 && !hidden(builtinClones[0]));
  subFor("disabled").click();
  check("Disabled hides the enabled cards",
    hidden(cards.a) && !hidden(cards.c) && builtinClones.length === 1 && hidden(builtinClones[0]));
  subFor("all").click();
  check("All plugins restores everything",
    !hidden(cards.a) && !hidden(cards.c) && builtinClones.length === 1 && !hidden(builtinClones[0]));

  // --- deactivate by click ------------------------------------------------------
  installedBtn.click();
  check("button deactivates", !installedBtn.classList.contains("active"));
  check("harvested cards removed from the grid", stashOf(grid).length === 0);
  check("community cards restored and visible",
    grid.children.includes(cards.a) && !hidden(cards.a) && !hidden(cards.b) && !hidden(cards.c));
  check("URL back to community default",
    new URLSearchParams(locationStub.search).get("source") === null);
  check("browse-all undone", clicked.includes("catalog-view-dock-button"));

  // --- activate from the built-in view: community cards get harvested ----------
  builtinBtn.click(); // the site's own source switch
  await pump();
  installedBtn.click();
  await settle();
  check("activated from built-in view", installedBtn.classList.contains("active"));
  check("real built-in card visible", grid.children.includes(cards.x) && !hidden(cards.x));
  const communityClones = stashOf(grid);
  check("installed community cards harvested into the built-in grid",
    communityClones.length === 2
      && ["a", "c"].every((id) =>
        communityClones.some((c) => c.getAttribute("data-card-plugin") === id))
      && !communityClones.some((c) => c.getAttribute("data-card-plugin") === "b"));
  addClones();
  await runScan();
  const aClone = communityClones.find((c) => c.getAttribute("data-card-plugin") === "a");
  check("harvested installed card gets its uninstall button back",
    aClone?.children.some((n) => n.dataset && n.dataset.piState === "uninstall"));
  check("harvested community card has no dead copy button",
    !aClone?.children.some((n) => n.dataset && "copyCommand" in n.dataset));
  check("count stays combined in the built-in view", installedBtn.textContent.includes("3"));
  check("subfilter counts stay combined",
    categoryRoot.querySelectorAll("button[data-pi-subfilter]").length === 3);

  // --- the site takes over the URL (source click / Reset) -----------------------
  builtinBtn.classList.add("active");
  locationStub.search = "?source=builtin";
  await pump();
  check("filter switched off by site source click", !installedBtn.classList.contains("active"));
  check("subfilters removed from Filter bar",
    categoryRoot.querySelectorAll("button[data-pi-subfilter]").length === 0);
  check("site chip visible again with the filter gone",
    categoryRoot.children.length === 1 && !siteChip.classList.contains("pi-filter-hidden"));
  check("harvested cards gone with the filter", stashOf(grid).length === 0);
  check("URL keeps the previous source",
    new URLSearchParams(locationStub.search).get("source") === "builtin");
  check("count is the combined installed total", installedBtn.textContent.includes("3"));

  // --- URL-driven activation (reload / back-forward) ---------------------------
  locationStub.search = "?source=installed";
  await pump();
  await settle();
  check("?source=installed URL activates the filter", installedBtn.classList.contains("active"));
  check("URL activation rebuilds the combined list (cached cards re-appended)",
    grid.children.includes(cards.x) && stashOf(grid).length === 2);
  check("URL keeps source=installed",
    new URLSearchParams(locationStub.search).get("source") === "installed");

  // --- deactivate the URL-driven activation -------------------------------------
  installedBtn.click();
  check("button deactivates", !installedBtn.classList.contains("active"));
  check("previous source restored in URL",
    new URLSearchParams(locationStub.search).get("source") === "builtin");
  check("combined list removed",
    stashOf(grid).length === 0 && !hidden(cards.x));

  if (failures.length) {
    console.log("FAILURES (" + failures.length + "):");
    failures.forEach((f) => console.log("  - " + f));
    process.exit(1);
  }
  console.log("all checks passed");
})().catch((e) => { console.log("SCRIPT ERROR", e); process.exit(1); });
NODE
status=$?
echo "(exit $status)"
exit $status
