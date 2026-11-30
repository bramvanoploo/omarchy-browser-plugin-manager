#!/bin/bash
# Regression harness for the plugin-page id swap in the extension's content
# script (browser/extension/content.js, swapPluginId + the 1s state poll).
#
# What is verified (content.js runs UNMODIFIED inside a node vm against a
# minimal DOM shim - no browser, no npm):
#   - an installable installed page mounts its button group left of the
#     site's Copy button and starts the watch beacon
#   - the id moving in the URL WITHOUT a popstate event (a SPA pushState
#     navigation) is followed by the state poll: the old plugin is unwatched,
#     exactly one group remains, and it carries the NEW plugin's buttons
#     (the lastState baseline is cleared - mounting from the old plugin's
#     state would show Disable/Uninstall on a plugin that is not installed)
#   - the old poll/beacon intervals are cleared per swap (no pile-up) and
#     the visibilitychange handlers do not stack across navigations
#   - history back/forward (popstate) takes the same path
#   - navigating to a URL with no id tears everything down and never sends
#     an "unwatch" with a null id
#
# Usage: test/plugin-page-swap.sh   (exit 0 = all checks pass)
set -u

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
CONTENT_JS="${CONTENT_JS:-$REPO_ROOT/browser/extension/content.js}"
[[ -f $CONTENT_JS ]] || { echo "content script not found: $CONTENT_JS"; exit 1; }
command -v node >/dev/null 2>&1 || { echo "node is required for this test" >&2; exit 1; }

EXTENSION_CONTENT_JS="$CONTENT_JS" node - <<'NODE'
"use strict";
const fs = require("fs");
const vm = require("vm");

const failures = [];
const check = (label, ok) => {
  if (ok) console.log(`ok   ${label}`);
  else { failures.push(label); console.log(`FAIL ${label}`); }
};

// --- minimal DOM shim (only what content.js touches) ------------------------
// A selector step is a list of compound parts (#id, .class, [attr], tag) that
// all must hold for the same element; compound parts split on # . [
const matchPart = (el, p) => {
  if (p.startsWith("#")) return el.getAttribute("id") === p.slice(1);
  if (p.startsWith(".")) return el.classList.contains(p.slice(1));
  if (p.startsWith("[")) return el.hasAttribute(p.slice(1, -1));
  return el.tagName === p.toUpperCase();
};
const matchesStep = (el, step) => step.every((p) => matchPart(el, p));

// "#id", ".class", "[attr]", tag, comma lists, descendant (space) and child
// (">") steps - enough for content.js's fixed selector set.
const parseSelector = (sel) =>
  sel.trim().split(/\s+/).map((step) => {
    if (step === ">") return ">";
    return step.split(/(?=[.#\[])/).filter(Boolean);
  });

class El {
  constructor(tag) {
    this.tagName = String(tag).toUpperCase();
    this.children = [];
    this.attrs = {};
    // dataset.label writes must mirror into attrs: content.js mounts its
    // button labels through dataset, and the harness reads them back with
    // the [data-label] selector.
    this._dataset = new Proxy({}, {
      get: (t, k) => (k in t ? t[k] : null),
      set: (t, k, v) => {
        t[k] = v;
        this.attrs["data-" + k.replace(/[A-Z]/g, (m) => "-" + m.toLowerCase())] = String(v);
        return true;
      },
    });
    this._listeners = {};
    this._cls = new Set();
    this._text = "";
    this.parentNode = null;
  }
  get className() { return [...this._cls].join(" "); }
  set className(v) { this._cls = new Set(String(v).split(/\s+/).filter(Boolean)); }
  get classList() {
    const s = this._cls;
    return { contains: (c) => s.has(c), add: (c) => s.add(c), remove: (c) => s.delete(c) };
  }
  get dataset() { return this._dataset; }
  setAttribute(k, v) { this.attrs[k] = String(v); }
  getAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attrs, k) ? this.attrs[k] : null; }
  hasAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attrs, k); }
  get parentElement() { return this.parentNode && this.parentNode.tagName ? this.parentNode : null; }
  appendChild(node) {
    if (node.parentNode) node.parentNode.children.splice(node.parentNode.children.indexOf(node), 1);
    node.parentNode = this;
    this.children.push(node);
    return node;
  }
  append(...nodes) { nodes.forEach((n) => this.appendChild(n)); }
  insertBefore(node, ref) {
    const i = this.children.indexOf(ref);
    if (i < 0) return this.appendChild(node);
    if (node.parentNode) node.parentNode.children.splice(node.parentNode.children.indexOf(node), 1);
    node.parentNode = this;
    this.children.splice(i, 0, node);
    return node;
  }
  remove() {
    if (!this.parentNode) return;
    const i = this.parentNode.children.indexOf(this);
    if (i >= 0) this.parentNode.children.splice(i, 1);
    this.parentNode = null;
  }
  contains(node) {
    for (let n = node; n; n = n.parentNode) if (n === this) return true;
    return false;
  }
  closest(sel) {
    const steps = parseSelector(sel);
    for (let n = this; n; n = n.parentNode) {
      if (!n.tagName) continue;
      if (matchesStep(n, steps[steps.length - 1])) return n;
    }
    return null;
  }
  querySelectorAll(sel) {
    const out = [];
    const walk = (el) => {
      for (const c of el.children) {
        if (matchesSelector(c, sel)) out.push(c);
        walk(c);
      }
    };
    walk(this);
    return out;
  }
  querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
  addEventListener(type, fn) { (this._listeners[type] = this._listeners[type] || []).push(fn); }
  removeEventListener(type, fn) {
    const l = this._listeners[type] || [];
    const i = l.indexOf(fn);
    if (i >= 0) l.splice(i, 1);
  }
  get textContent() {
    return this.children.length ? this.children.map((c) => c.textContent).join("") : this._text;
  }
  set textContent(v) { this.children = []; this._text = String(v); }
}

// Right-to-left match of the selector's step sequence over the ancestors.
function matchesSelector(el, sel) {
  const steps = parseSelector(sel);
  let i = steps.length - 1;
  if (i < 0 || steps[i] === ">") return false;
  if (!matchesStep(el, steps[i])) return false;
  let node = el.parentNode;
  i--;
  while (i >= 0) {
    let childMode = false;
    if (steps[i] === ">") { childMode = true; i--; }
    if (i < 0 || steps[i] === ">") return false;
    let matched = false;
    for (let n = node; n && n.tagName; n = n.parentNode) {
      if (matchesStep(n, steps[i])) { node = n.parentNode; matched = true; break; }
      if (childMode) break;
    }
    if (!matched) return false;
    i--;
  }
  return true;
}

const document = {
  hidden: false,
  readyState: "complete",
  createElement: (t) => new El(t),
  _listeners: {},
  addEventListener(type, fn) { (this._listeners[type] = this._listeners[type] || []).push(fn); },
  removeEventListener(type, fn) {
    const l = this._listeners[type] || [];
    const i = l.indexOf(fn);
    if (i >= 0) l.splice(i, 1);
  },
  fire(type, data = {}) { (this._listeners[type] || []).slice().forEach((fn) => fn(data)); },
  count(type) { return (this._listeners[type] || []).length; },
  hasFocus: () => true,
  querySelector: (sel) => document.documentElement.querySelector(sel),
  querySelectorAll: (sel) => document.documentElement.querySelectorAll(sel),
};
document.documentElement = new El("html");

// Fixture page: installable detail page with a command-panel Copy button
// and the async-rendered detail section.
const detail = new El("div");
detail.setAttribute("id", "detail-content");
const article = new El("div");
article.className = "plugin-detail-article";
const preview = new El("div");
preview.className = "detail-preview";
const tags = new El("div");
tags.className = "plugin-tags";
article.append(preview, tags);
const head = new El("div");
head.className = "command-panel-head";
const copyBtn = new El("button");
copyBtn.setAttribute("data-install-copy", "");
copyBtn.textContent = "Copy install command";
head.appendChild(copyBtn);
detail.append(article, head);
document.documentElement.appendChild(detail);

// --- sandbox: live intervals (clearInterval really removes), listener
// capture on window, host message log ---------------------------------------
const intervals = new Map();
let nextInterval = 1;
const messages = [];

const sandbox = {
  console,
  document,
  location: { search: "?id=one" },
  URLSearchParams,
  setTimeout: (fn, ms) => setTimeout(fn, ms),
  clearTimeout: (h) => clearTimeout(h),
  setInterval: (fn, ms) => {
    const id = nextInterval++;
    intervals.set(id, { fn, delay: ms });
    return id;
  },
  clearInterval: (id) => { intervals.delete(id); },
  MutationObserver: class {
    observe() {}
    disconnect() {}
  },
  PlugBrug: {
    talkToHost: async (msg) => {
      messages.push(msg);
      if (msg.type === "status") {
        return msg.id === "one"
          ? { ok: true, installed: true, enabled: true, barWidget: true, updateAvailable: false, firstParty: false }
          : { ok: true, installed: false, enabled: false, barWidget: false, updateAvailable: false, firstParty: false };
      }
      return { ok: true };
    },
    pingHost: async () => true,
    loadCatalog: async () => ({
      plugins: [
        { id: "one", name: "One", repo: "https://github.com/acme/one", installCommand: ["omarchy", "plugin", "add", "one"], installAvailable: true },
        { id: "two", name: "Two", repo: "https://github.com/acme/two", installCommand: ["omarchy", "plugin", "add", "two"], installAvailable: true },
      ],
    }),
    installable: (p) => Boolean(p && p.installAvailable),
    injectStyles: () => {},
    setRibbon: (target, kind) => {
      if (!target) return;
      const existing = target.querySelector(".pi-ribbon");
      if (!kind) { if (existing) existing.remove(); return; }
      const r = existing || target.appendChild((() => {
        const n = document.createElement("div");
        n.className = "pi-ribbon";
        return n;
      })());
      r.className = "pi-ribbon pi-ribbon-" + kind;
    },
    HOST_STATUS_TIMEOUT_MS: 4000,
    HOST_ACTION_TIMEOUT_MS: 12000,
  },
};
sandbox.window = sandbox;
sandbox.window.addEventListener = (type, fn) => {
  (document._windowListeners = document._windowListeners || {});
  (document._windowListeners[type] = document._windowListeners[type] || []).push(fn);
};
sandbox.window.removeEventListener = (type, fn) => {
  const l = ((document._windowListeners || {})[type] || []);
  const i = l.indexOf(fn);
  if (i >= 0) l.splice(i, 1);
};
sandbox.window.fire = (type, data = {}) => {
  (((document._windowListeners || {})[type]) || []).slice().forEach((fn) => fn(data));
};

const source = fs.readFileSync(process.env.EXTENSION_CONTENT_JS, "utf8");
vm.createContext(sandbox);
new vm.Script(source, { filename: "content.js" }).runInContext(sandbox);

const settle = async () => { for (let i = 0; i < 12; i++) await new Promise((r) => setTimeout(r, 0)); };
const pump = async () => {
  // Snapshot the ids, but skip any that were cleared by an earlier tick -
  // a real clearInterval cancels the pending call, and the swap relies on
  // the old beacon tick never running after teardown.
  for (const [id, t] of [...intervals.entries()]) {
    if (!intervals.has(id)) continue;
    await t.fn();
  }
  await settle();
};
const groups = () => document.querySelectorAll(".pi-group");
const group = () => groups()[0] || null;
const labels = (g) => (g ? g.querySelectorAll("button").map((b) => {
  const l = b.querySelector("[data-label]");
  return l ? l.textContent : "";
}).filter(Boolean) : []);

(async () => {
  await new Promise((r) => setTimeout(r, 50));

  // 1. Installed installable page: one group, live-state buttons, watch sent.
  check("one pi-group mounted for ?id=one", groups().length === 1);
  check("group sits inside the command panel head",
    Boolean(group() && head.contains(group())));
  check("buttons follow the live state (Position/Disable/Uninstall)",
    JSON.stringify(labels(group())) === JSON.stringify(["Position", "Disable", "Uninstall"]));
  check("the site Copy button lives inside our group", Boolean(group() && group().contains(copyBtn)));
  check("page started the watch beacon",
    messages.some((m) => m.type === "watch" && m.id === "one"));
  check("one poll + one beacon interval live", intervals.size === 2);
  check("visibilitychange handlers: state-sync + beacon", document.count("visibilitychange") === 2);

  // 2. SPA pushState swap: the URL moves with NO popstate; the 1s poll follows.
  sandbox.location.search = "?id=two";
  await pump();
  await settle();
  check("old plugin was unwatched", messages.some((m) => m.type === "unwatch" && m.id === "one"));
  check("exactly one group after the swap", groups().length === 1);
  check("the new page mounted the NEW plugin's buttons (not the old state)",
    JSON.stringify(labels(group())) === JSON.stringify(["Install"]));
  check("old poll + beacon intervals were cleared (still two live)", intervals.size === 2);
  check("visibilitychange handlers did not stack across the swap",
    document.count("visibilitychange") === 2);
  check("new plugin starts its own watch",
    messages.some((m) => m.type === "watch" && m.id === "two"));

  // 3. History back/forward: popstate takes the same swap path.
  sandbox.location.search = "?id=one";
  sandbox.window.fire("popstate");
  await settle();
  check("popstate back to one: buttons remounted",
    JSON.stringify(labels(group())) === JSON.stringify(["Position", "Disable", "Uninstall"]));
  check("plugin two unwatched on the way back",
    messages.some((m) => m.type === "unwatch" && m.id === "two"));

  // 4. Swap to a page without an id: full teardown, no null-id unwatch.
  sandbox.location.search = "";
  sandbox.window.fire("popstate");
  await settle();
  await pump();
  check("no buttons left on a non-plugin page", groups().length === 0);
  check("no unwatch with a null id was sent",
    !messages.some((m) => m.type === "unwatch" && m.id === null));
  check("timers cleared on the way out", intervals.size === 0);
  check("the Copy button went back to the page (outside any group)",
    copyBtn.parentNode === head);

  process.exit(failures.length ? 1 : 0);
})().catch((e) => { console.log("SCRIPT ERROR", e); process.exit(1); });
NODE
status=$?
echo "(exit $status)"
exit $status
