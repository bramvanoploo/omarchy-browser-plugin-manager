"use strict";
// Loader for the extension unit suites: runs the REAL util.js/catalog.js/
// content.js unmodified in a node vm over the dom-shim. For the two page
// scripts it appends one exposure line before the closing IIFE, publishing
// the closure internals as globalThis.CAT / globalThis.CON. If an internal
// function is renamed upstream the exposure line throws at load - that is
// the drift alarm; fix the list to match.

const fs = require("fs");
const vm = require("vm");
const { makeSandbox } = require("./dom-shim.js");

function context(dom) {
  if (!dom._contextified) {
    vm.createContext(dom.sandbox);
    dom._contextified = true;
  }
}

function run(dom, file) {
  context(dom);
  new vm.Script(fs.readFileSync(file, "utf8"), { filename: file }).runInContext(dom.sandbox);
}

function runExposed(dom, file, globalName, names, getters) {
  const src = fs.readFileSync(file, "utf8");
  const tail = "\n})();";
  const end = src.lastIndexOf(tail);
  if (end < 0) throw new Error(`unexpected end of ${file}`);
  const extra = getters && getters.length ? ", " + getters.join(", ") : "";
  const exposure = `\n  globalThis.${globalName} = { ${names.join(", ")}${extra} };\n`;
  context(dom);
  new vm.Script(src.slice(0, end) + exposure + src.slice(end), { filename: file })
    .runInContext(dom.sandbox);
}

function loadUtil(dom, root) {
  run(dom, `${root}/browser/extension/util.js`);
}

// Loads catalog.js; its init() runs on load (awaits pingHost) like on a page.
function loadCatalog(dom, root) {
  loadUtil(dom, root);
  runExposed(dom, `${root}/browser/extension/catalog.js`, "CAT", [
    "init", "scan", "scheduleScan", "syncRendered", "syncOnce", "refreshStatuses",
    "isInstalled", "wireCardAction", "cardFor", "updateStatusFor", "passiveRibbonKind",
    "passiveSpanFor", "passiveCardControl", "makeCardButton", "pluginIsInstalled",
    "pluginEnabled", "currentSource", "installedCounts", "installedCardVisible",
    "applyInstalledFilter", "syncInstalledUrl", "harvestOtherSource",
    "setInstalledFilter", "syncFilterFromUrl", "ensureInstalledButton",
    "ensureInstalledSubfilters",
  ], [
    "getFilter: () => installedFilter",
    "getSub: () => installedSub",
    "getStatuses: () => statuses",
    "getLegacy: () => legacyStatuses",
    "getPluginsById: () => pluginsById",
  ]);
}

// Loads content.js; its init() runs on load (awaits pingHost) like on a page.
function loadContent(dom, root) {
  loadUtil(dom, root);
  runExposed(dom, `${root}/browser/extension/content.js`, "CON", [
    "makeButton", "actionFailureText", "showActionNote", "wireAction",
    "detailRibbonTarget", "applyRibbonSize", "mountDetailRibbon",
    "installedButtons", "mountButtons", "mountPassiveButtons", "remountButtons",
    "syncOnce", "startStateSync", "beaconShouldBeActive", "sendBeacon",
    "setBeacon", "startBeacon", "stopBeacon", "swapPluginId",
  ], [
    "getId: () => PLUGIN_ID",
    "isMounted: () => mounted",
    "isPassive: () => passiveMount",
    "getState: () => lastState",
    "beaconOn: () => beaconActive",
  ]);
}

module.exports = { makeSandbox, loadUtil, loadCatalog, loadContent, run };
