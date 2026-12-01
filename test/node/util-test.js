"use strict";
// Unit suite for browser/extension/util.js - the shared content-script
// helpers (host relay, marketplace installability mirror, catalog fetch,
// style injection, corner ribbon). Runs the REAL file unmodified in a node
// vm over test/node/dom-shim.js. No npm, no browser.
//
// Usage: node test/node/util-test.js [repo-root]

const path = require("path");
const { check, eq, done } = require("./harness.js");
const { makeSandbox, loadUtil } = require("./ext-load.js");

const ROOT = path.resolve(process.argv[2] || path.join(__dirname, "..", ".."));
const j = (v) => JSON.stringify(v);

async function main() {
  const dom = makeSandbox();
  loadUtil(dom, ROOT);
  const PB = dom.sandbox.PlugBrug;

  // ---- load-time style injection ----
  const styles = dom.document.querySelectorAll("style");
  eq("util injects exactly one style node on load", styles.length, 1);
  check("style node carries pi-styles id and the ribbon css",
    styles[0].getAttribute("id") === "pi-styles" && styles[0].textContent.includes(".pi-ribbon"));
  PB.injectStyles("pi-styles", "duplicate");
  eq("injectStyles is idempotent per id", dom.document.querySelectorAll("style").length, 1);

  // ---- shared surface + timeouts ----
  check("PlugBrug exposes the shared surface",
    ["api", "talkToHost", "pingHost", "installable", "loadCatalog", "injectStyles", "setRibbon"]
      .every((k) => PB[k] !== undefined));
  eq("ping timeout", PB.HOST_PING_TIMEOUT_MS, 2500);
  eq("status timeout", PB.HOST_STATUS_TIMEOUT_MS, 4000);
  eq("action timeout", PB.HOST_ACTION_TIMEOUT_MS, 12000);

  // ---- installable(): mirror of the marketplace's install rule ----
  const P = (over = {}) => Object.assign({
    installAvailable: true, upstreamCheckStatus: "ok", builtIn: false,
    installCommand: "omarchy plugin install x", repo: "https://github.com/omarchy/x",
  }, over);
  check("plain installable plugin passes", PB.installable(P()));
  check(".git suffix and trailing slash allowed",
    PB.installable(P({ repo: "https://github.com/a/b.git" })) &&
    PB.installable(P({ repo: "https://github.com/a/b/" })));
  check("installAvailable false fails", !PB.installable(P({ installAvailable: false })));
  check("installAvailable missing fails", !PB.installable({ repo: "https://github.com/a/b" }));
  check("failed upstream check fails", !PB.installable(P({ upstreamCheckStatus: "failed" })));
  check("built-in fails", !PB.installable(P({ builtIn: true })));
  check("empty install command fails", !PB.installable(P({ installCommand: "" })));
  check("missing install command fails", !PB.installable(P({ installCommand: undefined })));
  check("non-github repo fails", !PB.installable(P({ repo: "https://gitlab.com/a/b" })));
  check("http repo fails", !PB.installable(P({ repo: "http://github.com/a/b" })));
  check("nested repo path fails", !PB.installable(P({ repo: "https://github.com/a/b/c" })));
  check("repo with query string fails", !PB.installable(P({ repo: "https://github.com/a/b?x=1" })));
  check("missing repo fails", !PB.installable(P({ repo: undefined })));
  check("null plugin fails", !PB.installable(null));

  // ---- talkToHost: request relay + answer paths ----
  let res;
  PB.talkToHost({ type: "ping", id: "x" }).then((r) => { res = r; });
  eq("request is relayed to the background worker verbatim", j(dom.sent[0]), j({ type: "ping", id: "x" }));
  await dom.flush();
  eq("synchronous answer settles the promise", j(res), j({ ok: true }));

  // unanswered request -> host-timeout exactly at its own deadline
  dom.noResponse = true;
  let timed;
  PB.talkToHost({ type: "slow" }, 1234).then((r) => { timed = r; });
  await dom.flush();
  eq("unanswered request stays pending before its deadline", timed, undefined);
  check("the deadline timer exists", dom.fireTimeoutMs(1234));
  await dom.flush();
  eq("timeout reason at the deadline", j(timed), j({ ok: false, reason: "host-timeout" }));

  // answered with nothing -> no-response
  dom.noResponse = false;
  dom.reply = () => undefined;
  let empty;
  PB.talkToHost({ type: "x" }).then((r) => { empty = r; });
  await dom.flush();
  eq("empty answer maps to no-response", j(empty), j({ ok: false, reason: "no-response" }));

  // sendMessage throws (context gone) -> extension-error
  dom.throwOnSend = true;
  let boom;
  PB.talkToHost({ type: "x" }).then((r) => { boom = r; });
  await dom.flush();
  eq("throwing sendMessage maps to extension-error", j(boom), j({ ok: false, reason: "extension-error" }));
  dom.throwOnSend = false;

  // Firefox promise-style answer (callback AND returned promise settle once)
  dom.promiseStyle = true;
  dom.reply = () => ({ ok: true, ff: 1 });
  let ff;
  PB.talkToHost({ type: "x" }).then((r) => { ff = r; });
  await dom.flush();
  eq("promise-style runtime answers settle", j(ff), j({ ok: true, ff: 1 }));
  dom.promiseStyle = false;
  dom.reply = () => ({ ok: true });

  // no runtime at all (extension context missing) -> extension-error, no crash
  const dom2 = makeSandbox();
  dom2.sandbox.browser = {};
  loadUtil(dom2, ROOT);
  let gone;
  dom2.sandbox.PlugBrug.talkToHost({ type: "x" }).then((r) => { gone = r; });
  await dom2.flush();
  eq("missing runtime maps to extension-error", j(gone), j({ ok: false, reason: "extension-error" }));

  // ---- pingHost ----
  let up;
  PB.pingHost().then((v) => { up = v; });
  await dom.flush();
  eq("pingHost true on ok reply", up, true);
  eq("pingHost sends the ping message", j(dom.sent[dom.sent.length - 1]), j({ type: "ping" }));
  dom.reply = () => ({ ok: false, reason: "host-timeout" });
  let down;
  PB.pingHost().then((v) => { down = v; });
  await dom.flush();
  eq("pingHost false on failed reply", down, false);
  dom.reply = () => ({ ok: true });

  // ---- loadCatalog ----
  dom.catalog = { plugins: [{ id: "hype" }] };
  const cat = await PB.loadCatalog();
  check("catalog resolves from fetch", cat && cat.plugins.length === 1);
  check("catalog url is derived from the page url",
    dom.fetched.length === 1 && dom.fetched[0] === "https://plugins.omarchy.org/catalog.json");
  dom.fetchFail = true;
  let threw = "";
  await PB.loadCatalog().catch((e) => { threw = String(e && e.message); });
  check("failed catalog fetch throws with the status", /catalog request failed: 404/.test(threw));
  dom.fetchFail = false;

  // ---- setRibbon: corner banner add / swap / remove ----
  const card = dom.document.createElement("article");
  PB.setRibbon(card, "update");
  eq("one banner after add", card.querySelectorAll(".pi-ribbon").length, 1);
  eq("update banner text", card.querySelector(".pi-ribbon > span").textContent, "UPDATE");
  check("update kind keeps the accent tone",
    !card.querySelector(".pi-ribbon").classList.contains("pi-ribbon--stable"));
  check("static card gets positioned and marked",
    card.style.position === "relative" && card.dataset.piRibbonPos === "1");
  PB.setRibbon(card, "installed");
  eq("kind swap reuses the same banner node", card.querySelectorAll(".pi-ribbon").length, 1);
  eq("installed banner text", card.querySelector(".pi-ribbon > span").textContent, "INSTALLED");
  check("installed kind switches to the stable tone",
    card.querySelector(".pi-ribbon").classList.contains("pi-ribbon--stable"));
  PB.setRibbon(card, "installed");
  eq("re-applying the same kind stays single", card.querySelectorAll(".pi-ribbon").length, 1);
  PB.setRibbon(card, null);
  eq("null kind removes the banner", card.querySelectorAll(".pi-ribbon").length, 0);
  check("positioning ownership is cleaned up",
    card.style.position === "" && !card.dataset.piRibbonPos);

  // a card that is already positioned: no ownership taken, none given back
  const rel = dom.document.createElement("article");
  rel.style.position = "absolute";
  PB.setRibbon(rel, "update");
  check("already-positioned card keeps its own position",
    rel.style.position === "absolute" && !rel.dataset.piRibbonPos);
  PB.setRibbon(rel, null);
  eq("removal leaves foreign positioning alone", rel.style.position, "absolute");

  // null card is a no-op (detail pages without a preview)
  PB.setRibbon(null, "update");

  console.log();
  done();
}

main().catch((e) => { console.error(e); process.exit(1); });
