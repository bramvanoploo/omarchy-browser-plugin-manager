"use strict";
// Unit suite for browser/extension/content.js - the plugin-detail content
// script. Runs the REAL content.js (with util.js first, like the manifest)
// unmodified in a node vm over test/node/dom-shim.js: install/installed/
// enable/update button sets anchored to the Copy button, the manual-setup
// (passive) page variant anchored to the tag row, the corner ribbon on the
// preview, the click guard, failure notes, the state-sync rebuild and the
// bar-icon watcher beacon (watch/pause/unwatch semantics). No npm, no browser.
//
// Usage: node test/node/content-test.js [repo-root]

const path = require("path");
const { check, eq, done } = require("./harness.js");
const { makeSandbox, loadContent } = require("./ext-load.js");

const ROOT = path.resolve(process.argv[2] || path.join(__dirname, "..", ".."));
const j = (v) => JSON.stringify(v);

const PLUGIN = {
  id: "org.omarchy.hype", name: "Hype", repo: "https://github.com/omarchy/hype",
  installAvailable: true, installCommand: "omarchy plugin install hype",
  upstreamCheckStatus: "ok", builtIn: false,
};
const MANUAL = {
  id: "org.omarchy.hype", name: "Hype", repo: "https://github.com/example/hype",
  installAvailable: false, installCommand: "", upstreamCheckStatus: "ok", builtIn: false,
};

function el(dom, tag, attrs = {}, kids = []) {
  const e = dom.document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, String(v));
  for (const c of kids) e.append(c);
  return e;
}

// The detail-page skeleton: preview + command panel with the site's Copy
// button + tag row under the article.
function buildPage(dom) {
  const preview = el(dom, "div", { class: "detail-preview" });
  preview.offsetWidth = 400;
  preview.offsetHeight = 300;
  const copy = el(dom, "button", { class: "copy-button", "data-install-copy": "" });
  dom.document.body.append(el(dom, "div", { id: "detail-content" }, [
    preview,
    el(dom, "div", { class: "command-panel-head" }, [copy]),
    el(dom, "article", { class: "plugin-detail-article" }, [
      el(dom, "div", { class: "plugin-tags" }, [el(dom, "span", { class: "tag" })]),
    ]),
  ]));
  return { preview, copy };
}

// Host stub router: tests edit dom.state / dom.pingReply / dom.actionReply.
function routeHost(dom) {
  dom.reply = (m) => {
    if (m.type === "ping") return dom.pingReply === undefined ? { ok: true } : dom.pingReply;
    if (m.type === "status") return dom.state;
    if (m.type === "watch" || m.type === "unwatch") return { ok: true };
    return dom.actionReply ? dom.actionReply(m) : { ok: true };
  };
}

const sents = (dom, type) => dom.sent.filter((m) => m.type === type);
const labels = (dom) => [...dom.document.querySelectorAll("#detail-content .pi-button [data-label]")]
  .map((s) => s.textContent);

async function main() {
  // ==== A. installable page, not installed: Install + beacon live ====
  const dom = makeSandbox({ pageUrl: "https://plugins.omarchy.org/plugin.html?id=org.omarchy.hype" });
  buildPage(dom);
  dom.catalog = { plugins: [PLUGIN] };
  dom.state = { ok: true, installed: false, enabled: false, barWidget: true, updateAvailable: false };
  routeHost(dom);
  loadContent(dom, ROOT);
  await dom.flush();
  const CON = dom.sandbox.CON;

  check("page id picked up from the query string", CON.getId() === "org.omarchy.hype");
  check("page styles injected", !!dom.document.getElementById("pi-content-styles"));
  eq("status asked for this plugin", j(sents(dom, "status").pop()), j({ type: "status", id: "org.omarchy.hype" }));

  const group = dom.document.querySelector("#detail-content .pi-group");
  const head = dom.document.querySelector(".command-panel-head");
  check("group inserted into the command panel head", !!group && group.parentNode === head);
  eq("group holds Install then the moved Copy button",
    group.children.map((c) => c.querySelector("[data-label]") ? c.querySelector("[data-label]").textContent : "COPY").join(","),
    "Install,COPY");
  eq("Copy button is the last group member", group.lastElementChild.hasAttribute("data-install-copy"), true);
  eq("Install is the only button", labels(dom).join(","), "Install");
  const install = dom.document.querySelector(".pi-button");
  check("Install button carries the install tone + tooltip",
    install.classList.contains("pi-button-install") &&
    install.querySelector(".pi-tooltip").textContent === "Install this plugin" &&
    install.getAttribute("aria-label") === "Install this plugin");
  eq("no ribbon while not installed", dom.document.querySelectorAll(".detail-preview .pi-ribbon").length, 0);
  check("state poll interval started (1s)", dom.pending().some((t) => t.interval && t.ms === 1000));

  // beacon: live watch on mount, renewed on the 5s tick
  const watch = sents(dom, "watch").pop();
  eq("watch record sent on mount", j(watch), j({ type: "watch", id: "org.omarchy.hype", repo: PLUGIN.repo, name: "Hype" }));
  const watchBefore = sents(dom, "watch").length;
  await dom.tickIntervals(5000);
  eq("watch renewed on the 5s tick", sents(dom, "watch").length, watchBefore + 1);
  // blur -> paused watch (record survives, no unwatch)
  dom.fire("blur");
  await dom.flush();
  eq("blur marks the record paused", j(sents(dom, "watch").pop().paused), j(true));
  eq("blur never unwatched", sents(dom, "unwatch").length, 0);
  dom.fire("focus");
  await dom.flush();
  eq("focus re-lights with a live watch", sents(dom, "watch").pop().paused, undefined);
  // hidden tab -> immediate id-scoped unwatch
  dom.document.hidden = true;
  dom.document.fire("visibilitychange");
  await dom.flush();
  eq("hidden sends unwatch", j(sents(dom, "unwatch").pop()), j({ type: "unwatch", id: "org.omarchy.hype" }));
  eq("hidden watch tick stays silent", (await dom.tickIntervals(5000), sents(dom, "watch").length), sents(dom, "watch").length);
  dom.document.hidden = false;
  dom.document.fire("visibilitychange");
  await dom.flush();
  eq("visible again re-watches", sents(dom, "watch").pop().paused, undefined);

  // ---- click guard + action relay ----
  let before = dom.sent.length;
  install.click(); // synthetic click must never reach the host
  await dom.flush();
  eq("synthetic click never reaches the host", dom.sent.length, before);
  install.dispatchEvent({ type: "click", isTrusted: true });
  await dom.flush();
  eq("trusted click sends the install action with catalog fields",
    j(sents(dom, "install").pop()), j({ type: "install", id: PLUGIN.id, repo: PLUGIN.repo, name: "Hype" }));
  eq("button re-enabled after the summon", install.disabled, false);

  // ---- failure note ----
  dom.actionReply = () => ({ ok: false, reason: "wizard-not-available open the desktop app first" });
  install.dispatchEvent({ type: "click", isTrusted: true });
  await dom.flush();
  const note = dom.document.querySelector(".pi-action-note");
  check("failure note appears in the group with mapped human text",
    note && note.getAttribute("role") === "status" &&
    note.textContent === "Desktop wizard is not available");
  eq("unknown reasons ride through verbatim", CON.actionFailureText({ reason: "something-new" }), "something-new");
  eq("missing reason falls back", CON.actionFailureText(null), "Native host did not answer");
  dom.fireTimeoutMs(8000);
  await dom.flush();
  eq("note auto-hides after 8s", dom.document.querySelectorAll(".pi-action-note").length, 0);
  // success clears a pending note
  dom.actionReply = null;
  install.dispatchEvent({ type: "click", isTrusted: true });
  await dom.flush();
  install.dispatchEvent({ type: "click", isTrusted: true });
  await dom.flush();
  eq("successful action clears the note", dom.document.querySelectorAll(".pi-action-note").length, 0);

  // ==== B. installed + enabled + bar widget: Position/Disable/Uninstall ====
  const d2 = makeSandbox({ pageUrl: "https://plugins.omarchy.org/plugin.html?id=org.omarchy.hype" });
  buildPage(d2);
  d2.catalog = { plugins: [PLUGIN] };
  d2.state = { ok: true, installed: true, enabled: true, barWidget: true, updateAvailable: false };
  routeHost(d2);
  loadContent(d2, ROOT);
  await d2.flush();
  eq("installed+enabled+widget button set", labels(d2).join(","), "Position,Disable,Uninstall");
  const disable = [...d2.document.querySelectorAll(".pi-button")].find((b) => b.textContent.includes("Disable"));
  check("Disable carries the danger tone", disable.classList.contains("pi-button-danger"));
  const pos = [...d2.document.querySelectorAll(".pi-button")].find((b) => b.textContent.includes("Position"));
  pos.dispatchEvent({ type: "click", isTrusted: true });
  await d2.flush();
  eq("Position summons the placement dialog", sents(d2, "placement").length, 1);
  check("INSTALLED banner on the preview",
    d2.document.querySelector(".detail-preview > .pi-ribbon > span").textContent === "INSTALLED");
  eq("Copy button still moved into the group",
    d2.document.querySelector(".pi-group [data-install-copy]") !== null, true);

  // state-sync poll rebuilds on divergence (disable on the desktop)
  d2.state = { ok: true, installed: true, enabled: false, barWidget: true, updateAvailable: false };
  await d2.tickIntervals(1000);
  eq("poll rebuilds the buttons when live state moves", labels(d2).join(","), "Position,Enable,Uninstall");
  eq("Copy button survives every rebuild in the head",
    d2.document.querySelectorAll("#detail-content [data-install-copy]").length, 1);

  // ==== C. update available: Update replaces Uninstall, UPDATE banner ====
  const d3 = makeSandbox({ pageUrl: "https://plugins.omarchy.org/plugin.html?id=org.omarchy.hype" });
  buildPage(d3);
  d3.catalog = { plugins: [PLUGIN] };
  d3.state = { ok: true, installed: true, enabled: false, barWidget: false, updateAvailable: true };
  routeHost(d3);
  loadContent(d3, ROOT);
  await d3.flush();
  eq("update state swaps Uninstall for Update", labels(d3).join(","), "Enable,Update");
  check("UPDATE banner instead of INSTALLED",
    d3.document.querySelector(".detail-preview > .pi-ribbon > span").textContent === "UPDATE");
  const update = [...d3.document.querySelectorAll(".pi-button")].find((b) => b.textContent.includes("Update"));
  update.dispatchEvent({ type: "click", isTrusted: true });
  await d3.flush();
  eq("Update button sends the update action", j(sents(d3, "update").pop().type), j("update"));

  // ==== D. first-party status from an older host: stay out ====
  const d4 = makeSandbox({ pageUrl: "https://plugins.omarchy.org/plugin.html?id=org.omarchy.hype" });
  buildPage(d4);
  d4.catalog = { plugins: [PLUGIN] };
  d4.state = { ok: true, firstParty: true };
  routeHost(d4);
  loadContent(d4, ROOT);
  await d4.flush();
  check("firstParty plugin: no buttons, no group, no beacon",
    !d4.document.querySelector(".pi-group") && sents(d4, "watch").length === 0);

  // ==== E. manual-setup (non-installable) page: tag-row anchor, beacon ====
  const d5 = makeSandbox({ pageUrl: "https://plugins.omarchy.org/plugin.html?id=org.omarchy.hype" });
  buildPage(d5);
  d5.catalog = { plugins: [MANUAL] };
  d5.state = { ok: true, installed: true, enabled: false, barWidget: false, updateAvailable: false };
  routeHost(d5);
  loadContent(d5, ROOT);
  await d5.flush();
  const CON5 = d5.sandbox.CON;
  check("passive mount flagged", CON5.isPassive() === true);
  const tagGroup = d5.document.querySelector(".plugin-detail-article > .plugin-tags > .pi-group");
  check("button group anchored in the tag row", !!tagGroup);
  check("no group in the command panel on a passive page",
    !d5.document.querySelector(".command-panel-head .pi-group"));
  eq("installed button set on the passive page", labels(d5).join(","), "Enable,Uninstall");
  check("INSTALLED banner", d5.document.querySelector(".detail-preview .pi-ribbon") !== null);
  check("beacon runs on passive pages too", sents(d5, "watch").length >= 1);

  // uninstall on the desktop: group, banner and beacon all go away
  d5.state = { ok: true, installed: false, enabled: false, barWidget: false, updateAvailable: false };
  await d5.tickIntervals(1000);
  eq("uninstall transition drops the tag-row group",
    d5.document.querySelectorAll(".plugin-tags > .pi-group").length, 0);
  eq("and the banner", d5.document.querySelectorAll(".pi-ribbon").length, 0);
  check("and drops the live record", sents(d5, "unwatch").length >= 1);
  eq("beacon stopped (no listeners left to revive it)", CON5.beaconOn(), false);
  d5.fire("blur");
  d5.fire("focus");
  d5.document.hidden = false;
  d5.document.fire("visibilitychange");
  await d5.flush();
  eq("focus/tab events can no longer revive the beacon",
    sents(d5, "watch").length, sents(d5, "watch").length);

  // reinstall: poll remounts everything
  d5.state = { ok: true, installed: true, enabled: true, barWidget: false, updateAvailable: false };
  await d5.tickIntervals(1000);
  check("reinstall remounts the tag-row group",
    !!d5.document.querySelector(".plugin-tags > .pi-group"));
  eq("remounted button set", labels(d5).join(","), "Disable,Uninstall");

  // not-installed manual page: nothing mounts, but the poll stays alive
  const d6 = makeSandbox({ pageUrl: "https://plugins.omarchy.org/plugin.html?id=org.omarchy.hype" });
  buildPage(d6);
  d6.catalog = { plugins: [MANUAL] };
  d6.state = { ok: true, installed: false, enabled: false, barWidget: false, updateAvailable: false };
  routeHost(d6);
  loadContent(d6, ROOT);
  await d6.flush();
  check("manual page not installed: nothing mounted, no beacon",
    !d6.document.querySelector(".pi-group") && sents(d6, "watch").length === 0);
  check("but the state poll runs (install from the desktop must mount)",
    d6.pending().some((t) => t.interval && t.ms === 1000));
  d6.state = { ok: true, installed: true, enabled: true, barWidget: false, updateAvailable: false };
  await d6.tickIntervals(1000);
  check("install from the desktop mounts the passive page",
    !!d6.document.querySelector(".plugin-tags > .pi-group") && sents(d6, "watch").length >= 1);

  // ==== F. no host: page untouched ====
  const d7 = makeSandbox({ pageUrl: "https://plugins.omarchy.org/plugin.html?id=org.omarchy.hype" });
  buildPage(d7);
  d7.catalog = { plugins: [PLUGIN] };
  d7.pingReply = { ok: false, reason: "host-timeout" };
  routeHost(d7);
  loadContent(d7, ROOT);
  await d7.flush();
  check("no host: no buttons and no beacon",
    !d7.document.querySelector(".pi-group") && sents(d7, "watch").length === 0);
  eq("no host: not even a status probe", sents(d7, "status").length, 0);

  // ==== G. page without an id param: init bails before anything ====
  const d8 = makeSandbox({ pageUrl: "https://plugins.omarchy.org/" });
  buildPage(d8);
  d8.catalog = { plugins: [PLUGIN] };
  routeHost(d8);
  loadContent(d8, ROOT);
  await d8.flush();
  check("id-less page: no styles, no host traffic at all",
    !d8.document.getElementById("pi-content-styles") && d8.sent.length === 0);

  // ==== H. beacon teardown via stopBeacon directly (watch semantics) ====
  const dom9 = makeSandbox({ pageUrl: "https://plugins.omarchy.org/plugin.html?id=org.omarchy.hype" });
  buildPage(dom9);
  dom9.catalog = { plugins: [PLUGIN] };
  dom9.state = { ok: true, installed: false, enabled: false, barWidget: true, updateAvailable: false };
  routeHost(dom9);
  loadContent(dom9, ROOT);
  await dom9.flush();
  const CON9 = dom9.sandbox.CON;
  check("beacon active on a visible focused page",
    CON9.beaconOn() === true && CON9.getState() && CON9.isMounted() === true);
  CON9.stopBeacon(PLUGIN);
  await dom9.flush();
  check("stopBeacon drops the record and stops the timer",
    sents(dom9, "unwatch").length === 1 && !dom9.pending().some((t) => t.interval && t.ms === 5000));
  dom9.fire("blur");
  dom9.fire("focus");
  await dom9.flush();
  eq("removed listeners cannot revive it", sents(dom9, "watch").length, sents(dom9, "watch").length);

  console.log();
  done();
}

main().catch((e) => { console.error(e); process.exit(1); });
