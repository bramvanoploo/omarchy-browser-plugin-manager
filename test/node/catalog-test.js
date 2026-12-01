"use strict";
// Unit suite for browser/extension/catalog.js - the catalog (index) content
// script. Runs the REAL catalog.js (with util.js first, like the manifest)
// unmodified in a node vm over test/node/dom-shim.js: card decoration from
// live host state, batch vs legacy status paths with TTL, the passive
// (non-installable) card handling, the corner ribbons, the click guard, the
// Installed source view (button, subfilters, counts, URL sync, cloned
// cross-source stash) and the no-host no-op. No npm, no browser.
//
// Usage: node test/node/catalog-test.js [repo-root]

const path = require("path");
const { check, eq, done } = require("./harness.js");
const { makeSandbox, loadCatalog } = require("./ext-load.js");

const ROOT = path.resolve(process.argv[2] || path.join(__dirname, "..", ".."));
const j = (v) => JSON.stringify(v);

const PLUGINS = {
  plugins: [
    { id: "hype", name: "Hype", repo: "https://github.com/omarchy/hype",
      installAvailable: true, installCommand: "omarchy plugin install hype",
      upstreamCheckStatus: "ok", builtIn: false },
    { id: "woonerf", name: "Woonerf", repo: "https://github.com/omarchy/woonerf",
      installAvailable: false, installCommand: "", upstreamCheckStatus: "ok", builtIn: true },
    { id: "ghost", name: "Ghost", repo: "https://github.com/example/ghost",
      installAvailable: false, installCommand: "", upstreamCheckStatus: "ok", builtIn: false },
  ],
};

function el(dom, tag, attrs = {}, kids = []) {
  const e = dom.document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, String(v));
  for (const c of kids) e.append(c);
  return e;
}

function spanText(dom, cls, text) {
  const s = dom.document.createElement("span");
  s.className = cls;
  s.textContent = text;
  return s;
}

// The marketplace grid skeleton the script anchors to: community installable
// card (Copy button), built-in card and non-installable card (Manual span).
function buildPage(dom) {
  const hypeCard = el(dom, "article", { "data-card-plugin": "hype" }, [
    el(dom, "span", { class: "plugin-card-actions" }, [
      el(dom, "button", { class: "card-install", "data-copy-command": "", "data-plugin-id": "hype" }),
    ]),
  ]);
  const builtinCard = el(dom, "article", { "data-card-plugin": "woonerf" }, [
    el(dom, "span", { class: "plugin-card-actions" }, [spanText(dom, "card-install unavailable", "Manual")]),
  ]);
  const manualCard = el(dom, "article", { "data-card-plugin": "ghost" }, [
    el(dom, "span", { class: "plugin-card-actions" }, [spanText(dom, "card-install unavailable", "Manual")]),
  ]);
  dom.document.body.append(el(dom, "div", {}, [
    el(dom, "div", { id: "source-filters" }, [
      el(dom, "button", { class: "source-button", "data-source": "community" }),
      el(dom, "button", { class: "source-button", "data-source": "builtin" }),
    ]),
    el(dom, "div", { id: "category-filters" }, [
      el(dom, "button", { class: "category-button", "data-cat": "ui" }),
    ]),
    el(dom, "div", { id: "plugin-grid" }, [hypeCard, builtinCard, manualCard]),
    el(dom, "span", { id: "catalog-view-toggle" }),
  ]));
  // browse-all toggle hidden: every card is already in the DOM (the real
  // site ships this button; clickBrowseAll must then leave it alone).
  dom.document.getElementById("catalog-view-toggle").hidden = true;
}

// Host stub router: tests edit dom.statusAll / dom.statusFor / dom.actionReply
// / dom.pingReply between the checks.
function routeHost(dom) {
  dom.reply = (m) => {
    if (m.type === "ping") return dom.pingReply === undefined ? { ok: true } : dom.pingReply;
    if (m.type === "status_all") return dom.statusAll;
    if (m.type === "status") return dom.statusFor ? dom.statusFor(m.id) : { ok: false, reason: "no-status" };
    if (m.type === "watch" || m.type === "unwatch") return { ok: true };
    return dom.actionReply ? dom.actionReply(m) : { ok: true };
  };
}

const BATCH = {
  ok: true,
  plugins: [
    { id: "hype", installed: true, enabled: true, updateAvailable: false },
    { id: "woonerf", installed: true, enabled: false, builtIn: true },
  ],
};

const sents = (dom, type) => dom.sent.filter((m) => m.type === type);

async function main() {
  // ==== A. batch snapshot path: decorate cards from status_all ====
  const dom = makeSandbox();
  buildPage(dom);
  dom.catalog = PLUGINS;
  dom.statusAll = JSON.parse(JSON.stringify(BATCH));
  routeHost(dom);
  loadCatalog(dom, ROOT);
  await dom.flush();
  const CAT = dom.sandbox.CAT;

  check("host pinged before anything is touched", sents(dom, "ping").length === 1);
  check("styles injected after a successful ping",
    !!dom.document.getElementById("pi-catalog-styles"));

  const hypeCard = dom.document.querySelector("article[data-card-plugin=hype]");
  check("installed installable card gets the INSTALLED banner",
    hypeCard.querySelectorAll(":scope > .pi-ribbon").length === 1 &&
    hypeCard.querySelector(".pi-ribbon > span").textContent === "INSTALLED");
  const uninstall = dom.document.querySelector("button[data-pi-state=uninstall]");
  check("installed card gets a labelled Uninstall button",
    uninstall && uninstall.querySelector(".pi-card-label").textContent === "Uninstall" &&
    uninstall.classList.contains("pi-card-uninstall") && uninstall.classList.contains("pi-labelled"));
  eq("the page copy button is replaced (removed)", dom.document.querySelectorAll("[data-copy-command]").length, 0);
  check("uninstall button wired to the plugin id",
    uninstall && uninstall.dataset.pluginId === "hype");

  const builtinCard = dom.document.querySelector("article[data-card-plugin=woonerf]");
  check("built-in installed card gets NO control and NO banner (marketplace rule)",
    builtinCard.querySelector("span.card-install.unavailable") &&
    builtinCard.querySelectorAll(".pi-ribbon").length === 0);
  const ghostCard = dom.document.querySelector("article[data-card-plugin=ghost]");
  check("not-installed non-installable card stays a plain Manual span",
    ghostCard.querySelector("span.card-install.unavailable") &&
    ghostCard.querySelectorAll(".pi-ribbon").length === 0);

  const srcBtn = dom.document.querySelector("button[data-pi-installed-source]");
  check("Installed source button appended to the source list", !!srcBtn);
  eq("source button count badge counts installed + built-in", srcBtn.lastElementChild.textContent, "2");

  // ==== B. card action click guard + host messaging ====
  const sentBefore = dom.sent.length;
  uninstall.click(); // synthetic (page-callable) click: must never reach the host
  await dom.flush();
  eq("synthetic click never reaches the host", dom.sent.length, sentBefore);
  uninstall.dispatchEvent({ type: "click", isTrusted: true });
  await dom.flush();
  eq("trusted click sends the uninstall action with catalog fields",
    j(sents(dom, "uninstall").pop()),
    j({ type: "uninstall", id: "hype", repo: "https://github.com/omarchy/hype", name: "Hype" }));
  eq("button re-enabled after the summon", uninstall.disabled, false);

  dom.actionReply = () => ({ ok: false, reason: "not-installed" });
  uninstall.dispatchEvent({ type: "click", isTrusted: true });
  await dom.flush();
  eq("failed action shows the host reason in the tooltip",
    uninstall.querySelector(".control-tooltip").textContent, "not-installed");
  dom.fireTimeoutMs(5000);
  await dom.flush();
  eq("the reason reverts to the tooltip original after 5s",
    uninstall.querySelector(".control-tooltip").textContent, "Uninstall directly");
  dom.actionReply = null;

  // ==== C. makeCardButton states (label/icon/tone per live state) ====
  const plugin = CAT.getPluginsById().get("hype");
  const bInstall = CAT.makeCardButton(plugin, false, null);
  eq("install state piState", bInstall.dataset.piState, "install");
  check("install button is icon-only stable tone",
    bInstall.classList.contains("pi-card-install") && !bInstall.classList.contains("pi-labelled") &&
    !bInstall.querySelector(".pi-card-label") &&
    bInstall.querySelector(".control-tooltip").textContent === "Install directly");
  const bUn = CAT.makeCardButton(plugin, true, null);
  eq("uninstall state piState", bUn.dataset.piState, "uninstall");
  check("uninstall button carries the Uninstall label",
    bUn.querySelector(".pi-card-label").textContent === "Uninstall" &&
    bUn.classList.contains("pi-card-uninstall"));
  const bUp = CAT.makeCardButton(plugin, true, { updateAvailable: true });
  eq("update state piState", bUp.dataset.piState, "update");
  check("update button swaps the label and icon",
    bUp.querySelector(".pi-card-label").textContent === "Update" &&
    bUp.classList.contains("pi-card-update") &&
    bUp.querySelector(".pi-icon").classList.contains("pi-icon-update"));

  // ==== D. legacy host (no status_all): per-plugin status + TTL ====
  const d2 = makeSandbox();
  buildPage(d2);
  d2.catalog = PLUGINS;
  d2.statusAll = { ok: false, reason: "unknown-type" };
  d2.statusFor = (id) => (id === "ghost" || id === "hype") ? { ok: true, installed: true, enabled: true } : { ok: true, installed: false };
  routeHost(d2);
  d2.setNow(1000);
  loadCatalog(d2, ROOT);
  await d2.flush();
  const CAT2 = d2.sandbox.CAT;

  check("batch failure drops to statuses=null", CAT2.getStatuses() === null);
  check("legacy path decorates the installable card from a per-plugin status",
    !!d2.document.querySelector("button[data-pi-state=uninstall][data-plugin-id=hype]"));
  eq("legacy probe asked for hype once", sents(d2, "status").filter((m) => m.id === "hype").length, 1);
  await CAT2.isInstalled("hype");
  eq("cached legacy answer reused inside the TTL", sents(d2, "status").filter((m) => m.id === "hype").length, 1);
  d2.setNow(12000); // 11s older than STATUS_TTL_MS (10s)
  await CAT2.isInstalled("hype");
  eq("expired legacy entry re-probes", sents(d2, "status").filter((m) => m.id === "hype").length, 2);

  const ghost2 = d2.document.querySelector("article[data-card-plugin=ghost]");
  check("legacy-installed non-installable card: Manual span replaced by Uninstall",
    !ghost2.querySelector("span.card-install.unavailable") &&
    !!ghost2.querySelector("button[data-pi-state=uninstall]"));
  check("and it gets the passive INSTALLED banner",
    ghost2.querySelector(".pi-ribbon > span") && ghost2.querySelector(".pi-ribbon > span").textContent === "INSTALLED");
  eq("passiveRibbonKind skips built-ins", j(await CAT2.passiveRibbonKind(PLUGINS.plugins[1])), "null");
  const b = await d2.document.querySelector("article[data-card-plugin=ghost] button[data-pi-state=uninstall]");
  b.dispatchEvent({ type: "click", isTrusted: true });
  await d2.flush();
  eq("passive replacement button sends uninstall for the right id",
    j(sents(d2, "uninstall").pop().id), j("ghost"));

  // ==== E. live-sync pass swaps mounted buttons on divergence ====
  dom.statusAll = { ok: true, plugins: [
    { id: "hype", installed: false, enabled: false },
    { id: "woonerf", installed: true, enabled: false, builtIn: true },
  ] };
  await CAT.syncOnce();
  await dom.flush();
  check("uninstall button flips back to install once the host says gone",
    !!dom.document.querySelector("button[data-pi-state=install][data-plugin-id=hype]"));
  eq("banner removed with the state flip", dom.document.querySelectorAll("article[data-card-plugin=hype] .pi-ribbon").length, 0);
  dom.statusAll = JSON.parse(JSON.stringify(BATCH));
  await CAT.syncOnce();
  await dom.flush();
  check("and flips back to Uninstall when it reappears",
    !!dom.document.querySelector("button[data-pi-state=uninstall][data-plugin-id=hype]"));

  // ==== F. Installed source view: button, counts, subfilters, stash, URL ====
  // (setInstalledFilter advances on sandbox zero-delay ticks: drive it with
  // flush(), never await, or the manual clock deadlocks on its nextTick.)
  CAT.setInstalledFilter(true);
  await dom.flush();
  eq("view is on", CAT.getFilter(), true);
  eq("URL mirrors the view", dom.location.search, "?source=installed");
  check("source button marked active", srcBtn.classList.contains("active") && srcBtn.getAttribute("aria-pressed") === "true");
  eq("subfilters rendered", dom.document.querySelectorAll("#category-filters button[data-pi-subfilter]").length, 3);
  eq("subfilter All count", dom.document.querySelector('button[data-pi-subfilter="all"]').lastElementChild.textContent, "2");
  eq("subfilter Enabled count", dom.document.querySelector('button[data-pi-subfilter="enabled"]').lastElementChild.textContent, "1");
  eq("subfilter Disabled count", dom.document.querySelector('button[data-pi-subfilter="disabled"]').lastElementChild.textContent, "1");
  check("site category chip hidden while Installed is active",
    dom.document.querySelector("#category-filters .category-button[data-cat]").classList.contains("pi-filter-hidden"));
  eq("other source's installed cards cloned into the grid", dom.document.querySelectorAll("#plugin-grid [data-pi-stash]").length, 2);
  check("clones carry no dead buttons (listeners die with clones)",
    dom.document.querySelectorAll("[data-pi-stash] button.pi-card-button").length === 0);
  check("clone of the removed-button card got the Manual placeholder back",
    !!dom.document.querySelector('[data-pi-stash][data-card-plugin="hype"] span.card-install'));

  // active state is single-select: the site's own buttons lose their mark
  const communityBtn = dom.document.querySelector('#source-filters button[data-source="community"]');
  communityBtn.classList.add("active");
  CAT.ensureInstalledButton();
  check("site source button loses active mark while Installed owns it",
    !communityBtn.classList.contains("active") && communityBtn.getAttribute("aria-pressed") === "false");

  // subfilter switch hides the mismatching cards (originals AND clones)
  dom.document.querySelector('button[data-pi-subfilter="disabled"]').click();
  await dom.flush();
  eq("Disabled sub: enabled hype hidden in both copies",
    dom.document.querySelectorAll('article[data-card-plugin="hype"].pi-filter-hidden').length, 2);
  eq("Disabled sub: disabled built-in woonerf visible in both copies",
    dom.document.querySelectorAll('article[data-card-plugin="woonerf"]:not(.pi-filter-hidden)').length, 2);
  dom.document.querySelector('button[data-pi-subfilter="all"]').click();
  await dom.flush();
  eq("All sub: installed cards visible again",
    dom.document.querySelectorAll('article[data-card-plugin="hype"]:not(.pi-filter-hidden)').length, 2);
  check("not-installed ghost stays hidden in the Installed view",
    dom.document.querySelector("article[data-card-plugin=ghost]").classList.contains("pi-filter-hidden"));

  CAT.setInstalledFilter(false);
  await dom.flush();
  eq("URL cleared on exit", dom.location.search, "");
  eq("subfilters removed on exit", dom.document.querySelectorAll("button[data-pi-subfilter]").length, 0);
  eq("cloned stash cards removed from the grid", dom.document.querySelectorAll("[data-pi-stash]").length, 0);
  check("category chip visible again",
    !dom.document.querySelector("#category-filters .category-button[data-cat]").classList.contains("pi-filter-hidden"));
  check("ghost unhidden after leaving the Installed view",
    !dom.document.querySelector("article[data-card-plugin=ghost]").classList.contains("pi-filter-hidden"));

  // re-activating reuses the cached harvest (cheap second entry)
  CAT.setInstalledFilter(true);
  await dom.flush();
  eq("cached stash re-appended on second entry", dom.document.querySelectorAll("#plugin-grid [data-pi-stash]").length, 2);
  CAT.setInstalledFilter(false);
  await dom.flush();

  // ==== G. URL-driven entry/exit (shared/reloaded/back navigations) ====
  dom.history.replaceState(null, "", "/?source=installed");
  CAT.syncFilterFromUrl();
  await dom.flush();
  eq("source=installed URL turns the view on", CAT.getFilter(), true);
  dom.history.replaceState(null, "", "/?source=builtin");
  CAT.syncFilterFromUrl();
  await dom.flush();
  eq("site source rewrite turns the view off", CAT.getFilter(), false);
  eq("the site source is remembered", CAT.currentSource(), "builtin");
  dom.history.replaceState(null, "", "/");
  CAT.syncFilterFromUrl();
  await dom.flush();
  eq("parameter-less URL leaves the view off", CAT.getFilter(), false);

  // ensureInstalledButton is idempotent (site re-renders call scan often)
  CAT.ensureInstalledButton();
  CAT.ensureInstalledButton();
  eq("exactly one Installed source button", dom.document.querySelectorAll("button[data-pi-installed-source]").length, 1);

  // ==== H. no host: everything stays untouched ====
  const d3 = makeSandbox();
  buildPage(d3);
  d3.catalog = PLUGINS;
  d3.pingReply = { ok: false, reason: "host-timeout" };
  routeHost(d3);
  loadCatalog(d3, ROOT);
  await d3.flush();
  check("no host: no style injection", !d3.document.getElementById("pi-catalog-styles"));
  check("no host: no installed source button",
    !d3.document.querySelector("button[data-pi-installed-source]"));
  check("no host: no card decoration", !d3.document.querySelector("button[data-pi-state]"));

  // ==== I. catalog fetch failure: no decoration, retry-safe ====
  const d4 = makeSandbox();
  buildPage(d4);
  d4.catalog = PLUGINS;
  d4.statusAll = JSON.parse(JSON.stringify(BATCH));
  routeHost(d4);
  d4.fetchFail = true;
  loadCatalog(d4, ROOT);
  await d4.flush();
  const CAT4 = d4.sandbox.CAT;
  eq("failed catalog fetch leaves pluginsById null (retryable)", CAT4.getPluginsById(), null);
  check("unmapped cards get no buttons", !d4.document.querySelector("button[data-pi-state]"));
  check("unmapped cards get no ribbons", d4.document.querySelectorAll(".pi-ribbon").length === 0);

  console.log();
  done();
}

main().catch((e) => { console.error(e); process.exit(1); });
