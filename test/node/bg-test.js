"use strict";
// Unit suite for browser/extension/background.js - the MV3 service worker's
// native-messaging relay and the tab-presence heartbeat. Runs the REAL file
// unmodified in a node vm with a controllable chrome.* stub (fake native
// port with auto-replies, manual timers). Covers: single-port FIFO reuse,
// query vs action timeouts, port drop + reconnect on timeout/disconnect,
// invalid host responses, idle disconnect, the trusted onMessage relay
// end-to-end, the presence loop (visit keys, active-window marking,
// unvisit on close/navigation, activate-jump semantics, single-flight) and
// the boot "seen" report. (The security gate itself is covered by
// test/extension-guards.sh; no checks are duplicated here.)
//
// Usage: node test/node/bg-test.js [repo-root]

const fs = require("fs");
const path = require("path");
const vm = require("vm");
const { check, eq, done } = require("./harness.js");

const ROOT = path.resolve(process.argv[2] || path.join(__dirname, "..", ".."));
const j = (v) => JSON.stringify(v);

// One isolated service-worker context with a fake native port and manual
// timers. Knobs: state.connectFail, state.postFail, state.noReply,
// state.reply(msg), state.tabsQuery, state.windowsAll, state.activeQuery.
function loadBg(opts = {}) {
  const state = {
    tabsQuery: [], windowsAll: [], activeQuery: [],
    reply: () => ({ ok: true }), noReply: false, connectFail: false, postFail: false,
  };
  const timers = new Map();
  let nextTimer = 1;
  const ports = [];
  const calls = { windowUpdates: [], tabUpdates: [] };
  const listeners = { relay: null, onCreated: [], onRemoved: [], onUpdated: [], startup: [] };

  function makePort() {
    const port = {
      posted: [], disconnected: false,
      postMessage(m) {
        port.posted.push(m);
        if (state.postFail) throw new Error("port gone");
        if (!state.noReply) queueMicrotask(() => port._msg.forEach((fn) => fn(state.reply(m))));
      },
      disconnect() { port.disconnected = true; },
      _msg: [], _disc: [],
      onMessage: { addListener(f) { port._msg.push(f); } },
      onDisconnect: { addListener(f) { port._disc.push(f); } },
    };
    ports.push(port);
    return port;
  }

  const runtime = {
    id: "plugbrug-ext-id",
    lastError: null,
    onMessage: { addListener(f) { listeners.relay = f; } },
    onStartup: { addListener(f) { listeners.startup.push(f); } },
    connectNative: () => {
      if (state.connectFail) throw new Error("no host registered");
      return makePort();
    },
  };
  if (opts.firefox) {
    runtime.getBrowserInfo = () => Promise.resolve({ name: "Firefox" });
  } else {
    runtime.getBrowserInfo = () => Promise.reject(new Error("not firefox"));
  }
  const chromeStub = {
    runtime,
    tabs: {
      onCreated: { addListener(f) { listeners.onCreated.push(f); } },
      onRemoved: { addListener(f) { listeners.onRemoved.push(f); } },
      onUpdated: { addListener(f) { listeners.onUpdated.push(f); } },
      query: (q = {}) => {
        if (state.queryFail) return Promise.reject(new Error("nope"));
        // activateTab asks for the window's active tab; presence sync asks for all
        const src = q && q.active === true ? state.activeQuery : state.tabsQuery;
        return Promise.resolve(src.filter((t) => !q || q.windowId === undefined || t.windowId === q.windowId));
      },
      update: (id, props) => { calls.tabUpdates.push([id, props]); return Promise.resolve(); },
    },
    windows: {
      getAll: () => Promise.resolve(state.windowsAll),
      update: (id, props) => { calls.windowUpdates.push([id, props]); return Promise.resolve(); },
    },
  };

  const sandbox = {
    chrome: chromeStub, URL, console,
    setTimeout: (fn, ms) => { const id = nextTimer++; timers.set(id, { fn, ms, interval: false }); return id; },
    setInterval: (fn, ms) => { const id = nextTimer++; timers.set(id, { fn, ms, interval: true }); return id; },
    clearTimeout: (id) => { timers.delete(id); },
    clearInterval: (id) => { timers.delete(id); },
    Date, Math,
  };
  if (opts.firefox) sandbox.browser = chromeStub;
  const ctx = vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(path.join(ROOT, "browser/extension/background.js"), "utf8"),
    ctx, { filename: "background.js" });

  const api = {
    state, ports, calls, listeners, ctx,
    ev: (expr) => vm.runInContext(expr, ctx),
    pending: () => [...timers.entries()].map(([id, t]) => ({ id, ms: t.ms, interval: t.interval })),
    fireTimeoutMs: (ms) => {
      for (const [id, t] of timers) if (!t.interval && t.ms === ms) { timers.delete(id); t.fn(); return true; }
      return false;
    },
    fireInterval: async (ms) => {
      for (const [id, t] of [...timers]) if (t.interval && t.ms === ms && timers.has(id)) await t.fn();
      await api.flush();
    },
    flush: async (maxRounds = 200) => {
      let idle = 0;
      for (let n = 0; n < maxRounds && idle < 3; n++) {
        let fired = false;
        for (const [id, t] of [...timers]) {
          if (!t.interval && t.ms === 0) { timers.delete(id); t.fn(); fired = true; }
        }
        await new Promise((r) => setImmediate(r));
        idle = fired ? 0 : idle + 1;
      }
    },
    // all payloads ever posted to any port
    allPosted: () => ports.flatMap((p) => p.posted),
  };
  return api;
}

async function main() {
  // ================= relay: port lifecycle, queue, timeouts =================
  const bg = loadBg();
  await bg.flush();

  // worker boot: presence loop found no marketplace tabs, but the
  // install-evidence report opened the one and only port
  eq("boot opened exactly one port", bg.ports.length, 1);
  check("boot reports install evidence with resolved source",
    j(bg.allPosted().find((m) => m.type === "seen")) === j({ type: "seen", source: "chrome" }));
  check("idle disconnect scheduled after the boot task drained",
    bg.pending().some((t) => !t.interval && t.ms === 15000));

  // idle timer fires: the live port is closed; next request opens a fresh one
  bg.fireTimeoutMs(15000);
  eq("idle disconnect closed the port", bg.ports[0].disconnected, true);

  // single port reuse, FIFO order, per-type timeout budgets
  bg.state.noReply = true; // suppress auto-answers: drive replies by hand
  let resA; bg.ev("talkToHost({ type: 'ping' })").then((r) => { resA = r; });
  let resB; bg.ev("talkToHost({ type: 'install', id: 'x' })").then((r) => { resB = r; });
  await bg.flush();
  eq("still exactly one port (reopened on demand)", bg.ports.length, 2);
  eq("only the first queued task was posted", bg.ports[1].posted.map((m) => m.type).join(","), "ping");
  check("query timeout armed for ping", bg.pending().some((t) => t.ms === 4000));
  // answer the ping by hand: the install then goes out on the same port
  bg.ports[1]._msg.forEach((f) => f({ ok: true }));
  await bg.flush();
  eq("first answer settles the first task", j(resA), j({ ok: true }));
  eq("second task now posted on the same port", bg.ports[1].posted[1].type, "install");
  check("action timeout armed for install", bg.pending().some((t) => t.ms === 12000));

  // timeout on an unanswered action: resolve + kill the port, next call reconnects
  bg.fireTimeoutMs(12000);
  await bg.flush();
  eq("unanswered action times out", j(resB), j({ ok: false, reason: "host-timeout" }));
  eq("timed-out port was dropped", bg.ports[1].disconnected, true);
  bg.state.noReply = false;
  let resC; bg.ev("talkToHost({ type: 'ping' })").then((r) => { resC = r; });
  await bg.flush();
  eq("a fresh port serves the next request", bg.ports.length, 3);
  eq("and answers normally", j(resC), j({ ok: true }));

  // non-object host answer -> invalid-host-response
  bg.state.reply = () => "garbage";
  let resD; bg.ev("talkToHost({ type: 'ping' })").then((r) => { resD = r; });
  await bg.flush();
  eq("non-object answer mapped", j(resD), j({ ok: false, reason: "invalid-host-response" }));
  bg.state.reply = () => ({ ok: true });

  // port disconnects mid-request: pending task fails fast with the reason
  bg.state.noReply = true;
  let resE; bg.ev("talkToHost({ type: 'status', id: 'x' })").then((r) => { resE = r; });
  await bg.flush();
  const livePort = bg.ports[bg.ports.length - 1];
  livePort._disc.forEach((f) => f());
  await bg.flush();
  eq("disconnect resolves the pending task", j(resE), j({ ok: false, reason: "host-not-registered" }));
  bg.state.noReply = false;

  // host not registered at all: connectNative throws, queue drains with the reason
  bg.state.connectFail = true;
  let resF; bg.ev("talkToHost({ type: 'ping' })").then((r) => { resF = r; });
  await bg.flush();
  eq("connect failure resolves without opening a port", j(resF), j({ ok: false, reason: "host-not-registered" }));
  eq("no extra port created", bg.ports.length, 3);
  bg.state.connectFail = false;

  // postMessage throws (native port dead): same fail-fast path
  bg.state.postFail = true;
  let resG; bg.ev("talkToHost({ type: 'ping' })").then((r) => { resG = r; });
  await bg.flush();
  eq("post failure resolves with host-not-registered", j(resG), j({ ok: false, reason: "host-not-registered" }));
  bg.state.postFail = false;

  // end-to-end through the trusted onMessage relay (trust rules in guards)
  let relayed;
  const open = bg.listeners.relay(
    { type: "status", id: "org.omarchy.hype" },
    { id: "plugbrug-ext-id", url: "https://plugins.omarchy.org/plugin.html?id=x" },
    (r) => { relayed = r; });
  await bg.flush();
  eq("relay keeps the channel open", open, true);
  eq("relayed answer arrives at the sender", j(relayed), j({ ok: true }));

  // ================= presence: heartbeat, keys, activation =================
  const bg2 = loadBg();
  await bg2.flush();
  const T = "https://plugins.omarchy.org";
  bg2.state.tabsQuery = [{ id: 5, url: `${T}/plugin.html?id=a`, windowId: 1, active: true }];
  bg2.state.windowsAll = [{ id: 1, focused: true }];
  bg2.listeners.onUpdated[0](5, { url: `${T}/plugin.html?id=a` }, { id: 5, url: `${T}/plugin.html?id=a` });
  await bg2.flush();
  const visits = bg2.allPosted().filter((m) => m.type === "visit");
  eq("marketplace tab beat sent", visits.length, 1);
  check("beat carries a random key, url, source and active mark",
    typeof visits[0].key === "string" && visits[0].key.length >= 8 &&
    visits[0].source === "chrome" && visits[0].active === true &&
    visits[0].url === `${T}/plugin.html?id=a`);
  check("presence interval armed (2s)", bg2.pending().some((t) => t.interval && t.ms === 2000));

  // a beat while the window is not focused marks the tab inactive
  bg2.state.windowsAll = [{ id: 1, focused: false }];
  await bg2.fireInterval(2000);
  const visits2 = bg2.allPosted().filter((m) => m.type === "visit");
  eq("second beat reused the same key", visits2[1].key, visits2[0].key);
  eq("unfocused window -> inactive beat", visits2[1].active, false);

  // host asks for activation: window focused, tab raised only when the
  // window does not already show a marketplace tab
  bg2.state.reply = (m) => (m.type === "visit" ? { ok: true, activate: true } : { ok: true });
  bg2.state.windowsAll = [{ id: 1, focused: true }];
  bg2.state.activeQuery = [{ id: 9, windowId: 1, url: "https://example.com/" }];
  await bg2.fireInterval(2000);
  check("activate jumps: window focused then tab raised",
    j(bg2.calls.windowUpdates[0]) === j([1, { focused: true }]) &&
    j(bg2.calls.tabUpdates[0]) === j([5, { active: true }]));
  // window already shows a marketplace tab: focus only, never switch tabs
  bg2.state.activeQuery = [{ id: 9, windowId: 1, url: `${T}/catalog` }];
  await bg2.fireInterval(2000);
  eq("already-marketplace window keeps its active tab", bg2.calls.tabUpdates.length, 1);

  // closed tab -> id-scoped unvisit with the retired key, key bookkeeping cleared
  bg2.state.reply = () => ({ ok: true });
  bg2.state.tabsQuery = [];
  bg2.listeners.onRemoved[0](5);
  await bg2.flush();
  const unvisits = bg2.allPosted().filter((m) => m.type === "unvisit");
  eq("closed tab retired with its key", j(unvisits[0]), j({ type: "unvisit", key: visits[0].key }));
  eq("key bookkeeping emptied", bg2.ev("presenceKeys.size"), 0);

  // completed navigation in a tracked tab: old key unvisited, fresh key minted
  const bg3 = loadBg();
  await bg3.flush();
  bg3.state.tabsQuery = [{ id: 7, url: `${T}/plugin.html?id=a`, windowId: 2, active: true }];
  bg3.state.windowsAll = [{ id: 2, focused: true }];
  bg3.listeners.onUpdated[0](7, { url: `${T}/plugin.html?id=a` }, {});
  await bg3.flush();
  const vA = bg3.allPosted().filter((m) => m.type === "visit")[0];
  bg3.state.tabsQuery = [{ id: 7, url: `${T}/plugin.html?id=b`, windowId: 2, active: true }];
  bg3.listeners.onUpdated[0](7, { status: "complete" }, { id: 7, url: `${T}/plugin.html?id=b` });
  await bg3.flush();
  const u = bg3.allPosted().filter((m) => m.type === "unvisit");
  const vB = bg3.allPosted().filter((m) => m.type === "visit");
  eq("old document's key retired", j(u[0]), j({ type: "unvisit", key: vA.key }));
  eq("new document gets a fresh key", vB[vB.length - 1].key !== vA.key, true);
  eq("still one key tracked", bg3.ev("presenceKeys.size"), 1);

  // single-flight: a sync that is stuck waiting on a slow host must not
  // stack a second round of beats behind it
  const bg4 = loadBg();
  await bg4.flush();
  bg4.state.tabsQuery = [{ id: 3, url: `${T}/`, windowId: 1, active: true }];
  bg4.state.windowsAll = [{ id: 1, focused: true }];
  bg4.state.noReply = true;
  bg4.listeners.onUpdated[0](3, { url: `${T}/` }, {});
  await bg4.flush();
  const beats = bg4.allPosted().filter((m) => m.type === "visit").length;
  bg4.ev("runPresenceSync()");
  await bg4.flush();
  eq("overlapping sync never stacks beats", bg4.allPosted().filter((m) => m.type === "visit").length, beats);
  bg4.state.noReply = false;
  bg4.fireTimeoutMs(4000); // release the stuck beat (host-timeout -> retry next tick)
  await bg4.flush();
  await bg4.fireInterval(2000);
  check("beats resume after the host hiccup",
    bg4.allPosted().filter((m) => m.type === "visit").length > beats);

  // Firefox source detection feeds the beats
  const bg5 = loadBg({ firefox: true });
  await bg5.flush();
  bg5.state.tabsQuery = [{ id: 1, url: `${T}/catalog`, windowId: 1, active: false }];
  bg5.listeners.onUpdated[0](1, { url: `${T}/catalog` }, {});
  await bg5.flush();
  const fv = bg5.allPosted().filter((m) => m.type === "visit").pop();
  eq("firefox beat", fv.source, "firefox");
  eq("inactive tab beat", fv.active, false);

  console.log();
  done();
}

main().catch((e) => { console.error(e); process.exit(1); });
