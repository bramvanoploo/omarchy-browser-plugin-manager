"use strict";
// Minimal DOM / window / timer shim for the extension unit suites
// (test/node/util-test.js, catalog-test.js, content-test.js). NOT a browser:
// exactly the API surface the content scripts touch, so the real
// util.js/catalog.js/content.js run unmodified inside a node vm
// (no browser, no npm).
//
// Selectors: comma lists, descendant + child combinators, tag / #id / .class /
// [attr] / [attr="v"] / :not(...) / :scope. closest() matches only the final
// compound of a chain - enough for the single-step selectors used.
// Timers are manual: tests fire them explicitly. Date.now is a settable fake
// (dom.setNow) so the status TTL logic is testable.

// ---- selector engine ----
const selCache = new Map();

function tokenizeCompound(src) {
  const parts = [];
  let i = 0;
  while (i < src.length) {
    const c = src[i];
    if (c === "#" || c === ".") {
      let j = i + 1;
      while (j < src.length && !"#[.:".includes(src[j])) j++;
      parts.push(src.slice(i, j));
      i = j;
    } else if (c === "[") {
      let j = i + 1, q = null;
      while (j < src.length) {
        const ch = src[j];
        if (q) { if (ch === q) q = null; }
        else if (ch === '"' || ch === "'") q = ch;
        else if (ch === "]") break;
        j++;
      }
      parts.push(src.slice(i, j + 1));
      i = j + 1;
    } else if (c === ":") {
      if (src.startsWith(":not(", i)) {
        let depth = 1, j = i + 5;
        while (j < src.length && depth > 0) {
          if (src[j] === "(") depth++;
          else if (src[j] === ")") depth--;
          j++;
        }
        parts.push(src.slice(i, j));
        i = j;
      } else if (src.startsWith(":scope", i)) {
        parts.push(":scope");
        i += 6;
      } else throw new Error("unsupported pseudo: " + src.slice(i));
    } else {
      let j = i;
      while (j < src.length && !"#[.:".includes(src[j])) j++;
      if (j === i) throw new Error("bad selector token: " + src.slice(i));
      parts.push(src.slice(i, j));
      i = j;
    }
  }
  return parts;
}

// chain = alternating compound-token-arrays and "desc"/"child" combinators
function parseSelector(sel) {
  if (selCache.has(sel)) return selCache.get(sel);
  const chains = sel.split(",").map((s) => s.trim()).map((s) => {
    const chain = [];
    let buf = "", i = 0, depth = 0, q = null;
    const flushBuf = () => { if (buf) { chain.push(tokenizeCompound(buf)); buf = ""; } };
    while (i < s.length) {
      const c = s[i];
      if (q) { buf += c; if (c === q) q = null; i++; continue; }
      if (c === '"' || c === "'") { q = c; buf += c; i++; continue; }
      if (c === "(" || c === "[") depth++;
      if (c === ")" || c === "]") depth--;
      if (depth === 0 && (c === " " || c === ">")) {
        flushBuf();
        let j = i + 1;
        while (j < s.length && s[j] === " ") j++;
        let comb = "desc";
        if (s[j] === ">") { comb = "child"; j++; while (s[j] === " ") j++; }
        if (j < s.length) chain.push(comb);
        i = j;
        continue;
      }
      buf += c;
      i++;
    }
    flushBuf();
    return chain;
  });
  selCache.set(sel, chains);
  return chains;
}

function matchCompound(el, parts, scope) {
  for (const p of parts) {
    if (p === ":scope") { if (el !== scope) return false; continue; }
    if (p.startsWith(":not(")) {
      if (matchCompound(el, tokenizeCompound(p.slice(5, -1)), scope)) return false;
      continue;
    }
    if (p.startsWith("#")) { if (el.getAttribute("id") !== p.slice(1)) return false; continue; }
    if (p.startsWith(".")) { if (!el.classList.contains(p.slice(1))) return false; continue; }
    if (p.startsWith("[")) {
      const inner = p.slice(1, -1);
      const eq = inner.indexOf("=");
      if (eq < 0) { if (!el.hasAttribute(inner)) return false; continue; }
      const want = inner.slice(eq + 1).replace(/^["']|["']$/g, "");
      if (el.getAttribute(inner.slice(0, eq)) !== want) return false;
      continue;
    }
    if (el.tagName !== p.toUpperCase()) return false;
  }
  return true;
}

function matchChain(el, chain, scope) {
  let i = chain.length - 1;
  if (i < 0 || typeof chain[i] === "string") return false;
  if (!matchCompound(el, chain[i], scope)) return false;
  i--;
  let node = el.parentNode;
  while (i >= 0) {
    const comb = chain[i--];
    if (i < 0) return false;
    const part = chain[i--];
    if (comb === "child") {
      if (!node || !node.tagName || !matchCompound(node, part, scope)) return false;
      node = node.parentNode;
    } else {
      let found = false;
      while (node) {
        if (node.tagName && matchCompound(node, part, scope)) { found = true; node = node.parentNode; break; }
        node = node.parentNode;
      }
      if (!found) return false;
    }
  }
  return true;
}

function matchesAny(el, sel, scope) {
  return parseSelector(sel).some((chain) => matchChain(el, chain, scope));
}

// ---- element ----
const kebab = (k) => k.replace(/[A-Z]/g, (m) => "-" + m.toLowerCase());

class El {
  constructor(tag) {
    this.tagName = String(tag).toUpperCase();
    this.children = [];
    this.attrs = {};
    this._cls = new Set();
    this._text = "";
    this._listeners = {};
    this.parentNode = null;
    this.style = {};
    this.disabled = false;
    this.hidden = false;
    this.offsetWidth = 0;
    this.offsetHeight = 0;
  }
  get id() { return this.getAttribute("id") || ""; }
  set id(v) { this.setAttribute("id", String(v)); }
  get className() { return [...this._cls].join(" "); }
  set className(v) { this._cls = new Set(String(v).split(/\s+/).filter(Boolean)); }
  get classList() {
    const s = this._cls;
    return {
      contains: (c) => s.has(c),
      add: (c) => s.add(c),
      remove: (c) => s.delete(c),
      toggle: (c, force) => {
        const on = force === undefined ? !s.has(c) : !!force;
        if (on) s.add(c); else s.delete(c);
        return on;
      },
    };
  }
  // dataset is a pure attribute view (camelCase <-> data-kebab-case) so
  // clones, selector queries and deletes all agree on one store.
  get dataset() {
    return new Proxy({}, {
      get: (_t, k) => this.getAttribute("data-" + kebab(k)),
      set: (_t, k, v) => { this.setAttribute("data-" + kebab(k), String(v)); return true; },
      deleteProperty: (_t, k) => { this.removeAttribute("data-" + kebab(k)); return true; },
      has: (_t, k) => this.hasAttribute("data-" + kebab(k)),
    });
  }
  setAttribute(k, v) {
    this.attrs[k] = String(v);
    if (k === "class") this.className = v;
  }
  getAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attrs, k) ? this.attrs[k] : null; }
  hasAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attrs, k); }
  removeAttribute(k) { delete this.attrs[k]; }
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
  replaceWith(node) {
    if (!this.parentNode) return;
    this.parentNode.children[this.parentNode.children.indexOf(this)] = node;
    node.parentNode = this.parentNode;
    this.parentNode = null;
  }
  contains(node) { for (let n = node; n; n = n.parentNode) if (n === this) return true; return false; }
  matches(sel) { return matchesAny(this, sel, this); }
  closest(sel) {
    for (let n = this; n; n = n.parentNode) {
      if (!n.tagName) continue;
      if (matchesAny(n, sel, this)) return n;
    }
    return null;
  }
  querySelectorAll(sel) {
    const out = [];
    const walk = (el) => {
      for (const c of el.children) {
        if (matchesAny(c, sel, this)) out.push(c);
        walk(c);
      }
    };
    walk(this);
    return out;
  }
  querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
  get firstElementChild() { return this.children[0] || null; }
  get lastElementChild() { return this.children[this.children.length - 1] || null; }
  get nextElementSibling() {
    if (!this.parentNode) return null;
    const i = this.parentNode.children.indexOf(this);
    return i >= 0 ? this.parentNode.children[i + 1] || null : null;
  }
  get isConnected() {
    for (let n = this; n; n = n.parentNode) if (!n.parentNode) return n === this._root;
    return false;
  }
  cloneNode(deep) {
    const c = new El(this.tagName.toLowerCase());
    Object.assign(c.attrs, this.attrs);
    c._cls = new Set(this._cls);
    Object.assign(c.style, this.style);
    c._text = this._text;
    c.offsetWidth = this.offsetWidth;
    c.offsetHeight = this.offsetHeight;
    c._root = this._root;
    if (deep) for (const ch of this.children) c.appendChild(ch.cloneNode(true));
    return c;
  }
  addEventListener(type, fn) { (this._listeners[type] = this._listeners[type] || []).push(fn); }
  removeEventListener(type, fn) {
    const i = (this._listeners[type] || []).indexOf(fn);
    if (i >= 0) this._listeners[type].splice(i, 1);
  }
  dispatchEvent(ev) {
    for (const fn of (this._listeners[ev.type] || []).slice()) {
      fn({ type: ev.type, isTrusted: Boolean(ev.isTrusted) });
    }
  }
  click() { this.dispatchEvent({ type: "click", isTrusted: false }); }
  get textContent() {
    return this.children.length ? this.children.map((c) => c.textContent).join("") : this._text;
  }
  set textContent(v) {
    this.children.forEach((c) => { c.parentNode = null; });
    this.children = [];
    this._text = String(v);
  }
}

// ---- sandbox factory ----
function makeSandbox({ pageUrl = "https://plugins.omarchy.org/" } = {}) {
  const timers = new Map(); // id -> { fn, ms, interval }
  let nextTimer = 1;
  let nowValue = 0;

  const documentElement = new El("html");
  const head = new El("head");
  const body = new El("body");
  documentElement.append(head, body);

  const stamp = (el) => { el._root = documentElement; el.children.forEach(stamp); return el; };
  stamp(documentElement);

  const evented = () => ({
    _listeners: {},
    addEventListener(type, fn) { (this._listeners[type] = this._listeners[type] || []).push(fn); },
    removeEventListener(type, fn) {
      const i = (this._listeners[type] || []).indexOf(fn);
      if (i >= 0) this._listeners[type].splice(i, 1);
    },
    fire(type, data = {}) { (this._listeners[type] || []).slice().forEach((fn) => fn(data)); },
    count(type) { return (this._listeners[type] || []).length; },
  });

  let current = new URL(pageUrl);
  const location = {
    get href() { return current.href; },
    get pathname() { return current.pathname; },
    get search() { return current.search; },
    get hash() { return current.hash; },
  };
  const history = {
    replaceState(_s, _t, url) { current = new URL(url, current); },
    pushState(_s, _t, url) { current = new URL(url, current); },
  };

  const document = {
    hidden: false,
    readyState: "complete",
    hasFocus: () => document._focused !== false,
    documentElement,
    head,
    body,
    createElement: (t) => { const e = new El(t); e._root = documentElement; return e; },
    getElementById: (id) => {
      const walk = (el) => {
        for (const c of el.children) {
          if (c.getAttribute("id") === id) return c;
          const hit = walk(c);
          if (hit) return hit;
        }
        return null;
      };
      return documentElement.getAttribute("id") === id ? documentElement : walk(documentElement);
    },
    querySelector: (sel) => documentElement.querySelector(sel),
    querySelectorAll: (sel) => documentElement.querySelectorAll(sel),
    ...evented(),
  };

  // Host relay stub: every util talkToHost/sendMessage lands in sent[] and is
  // answered synchronously by reply(msg) (tests reassign dom.reply).
  // dom.noResponse skips the callback (request goes unanswered);
  // dom.throwOnSend simulates the extension context being gone;
  // dom.promiseStyle answers Firefox-style through the returned promise.
  const sent = [];
  const fetched = [];
  const runtime = {
    id: "plugbrug-test-ext",
    lastError: null,
    getURL: (p) => "chrome-extension://plugbrug-test-ext/" + p,
    sendMessage: (message, cb) => {
      sent.push(message);
      if (dom.throwOnSend) throw new Error("send boom");
      if (dom.promiseStyle) {
        return Promise.resolve(dom.reply(message)).then((r) => { if (cb) cb(r); return r; });
      }
      if (!dom.noResponse && cb) cb(dom.reply(message));
      return undefined;
    },
    onMessage: { addListener() {} },
  };

  const zeroDue = () => {
    for (const t of timers.values()) if (!t.interval && t.ms === 0) return true;
    return false;
  };

  const dom = {
    sent,
    fetched,
    document,
    location,
    history,
    body,
    documentElement,
    El,
    reply: () => ({ ok: true }),
    noResponse: false,
    throwOnSend: false,
    promiseStyle: false,
    fetchFail: false,
    catalog: { plugins: [] },
    setNow: (ms) => { nowValue = ms; },
    // timers (manual: tests fire them explicitly)
    setTimeout: (fn, ms) => { const id = nextTimer++; timers.set(id, { fn, ms, interval: false }); return id; },
    setInterval: (fn, ms) => { const id = nextTimer++; timers.set(id, { fn, ms, interval: true }); return id; },
    clearTimeout: (id) => { timers.delete(id); },
    clearInterval: (id) => { timers.delete(id); },
    pending: () => [...timers.entries()].map(([id, t]) => ({ id, ms: t.ms, interval: t.interval })),
    fireTimeoutMs: (ms) => {
      for (const [id, t] of timers) {
        if (!t.interval && t.ms === ms) { timers.delete(id); t.fn(); return true; }
      }
      return false;
    },
    tickIntervals: async (ms) => {
      for (const [id, t] of [...timers]) {
        if (t.interval && t.ms === ms && timers.has(id)) await t.fn();
      }
      await dom.flush();
    },
    // Drain pending realm microtasks AND run every due zero-delay one-shot
    // (incl. ones queued while draining) until quiescent. The vm realm shares
    // this agent's microtask queue; one setImmediate turn drains it to
    // quiescence (nested microtasks join the same drain), which advances even
    // long await-chains that never touch a timer.
    flush: async (maxRounds = 200) => {
      let idle = 0;
      for (let n = 0; n < maxRounds && idle < 3; n++) {
        let fired = false;
        for (const [id, t] of [...timers]) {
          if (!t.interval && t.ms === 0) { timers.delete(id); t.fn(); fired = true; }
        }
        await new Promise((r) => setImmediate(r));
        idle = fired || zeroDue() ? 0 : idle + 1;
      }
    },
  };

  const sandbox = {
    console,
    document,
    window: null,
    location,
    history,
    fetch: async (url) => {
      fetched.push(String(url));
      if (dom.fetchFail) return { ok: false, status: 404, json: async () => ({}) };
      return { ok: true, status: 200, json: async () => dom.catalog };
    },
    URL,
    URLSearchParams,
    Date: { now: () => nowValue },
    getComputedStyle: (el) => ({ position: el.style.position || "static" }),
    MutationObserver: class { observe() {} disconnect() {} takeRecords() { return []; } },
    ResizeObserver: class { observe() {} disconnect() {} },
    setTimeout: dom.setTimeout,
    setInterval: dom.setInterval,
    clearTimeout: dom.clearTimeout,
    clearInterval: dom.clearInterval,
    browser: { runtime },
  };
  Object.assign(sandbox, evented());
  sandbox.window = sandbox; // window === global, like a page world
  Object.assign(dom, sandbox); // dom.fetch, dom.browser, dom.document ... for tests
  dom.sandbox = sandbox;
  return dom;
}

module.exports = { makeSandbox, El };
