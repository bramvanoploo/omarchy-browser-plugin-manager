// Omarchy PlugBrug - content script.
// Adds action buttons to plugin detail pages, driven entirely by live local
// state reported by the native messaging host (never by the page):
//   not installed            -> "Install"
//   installed, enabled       -> "Disable" + "Uninstall"
//   installed, not enabled   -> "Enable" + "Uninstall"
// An installed bar widget gets "Position" left of the enable/disable
// button: the host summons the desktop placement dialog for it (the same
// dialog the bar popup's Position shortcut opens).
// Installable plugins anchor these to the command panel's Copy button; a
// manual-setup (non-installable) plugin that is installed on this machine
// gets the same installed-state buttons at the right end of its tag row
// under the preview (the host validates every action against local state).
// Gated on:
//   1. the marketplace's own availability rule for this plugin (catalog.json),
//   2. a live ping to the local native messaging host.
// No host => no buttons; the site renders untouched.
// While the page is the visible tab of a focused browser window it also runs
// the bar-icon watcher beacon: a "watch" record with the host (renewed every
// 5s, "unwatch" when the tab hides or the page closes; losing window focus
// marks the record "paused" so the bar dims promptly and focus relights it)
// that lights the
// Omarchy bar widget for this plugin.

(() => {
  "use strict";

  // Host relay (incl. ping), marketplace installability mirror, catalog fetch,
  // style injector and the shared icon/ribbon line-art (CSS + setRibbon) live
  // in util.js, which the manifest loads before this script (same isolated
  // world).
  const {
    talkToHost, installable, loadCatalog, injectStyles, pingHost, setRibbon,
    HOST_STATUS_TIMEOUT_MS, HOST_ACTION_TIMEOUT_MS,
  } = window.PlugBrug;
  // Re-readable: the marketplace can swap the id param client-side; the
  // swapPluginId() path (popstate + the state poll) re-runs the pipeline
  // on a real change - pushState navigation fires no popstate, so the
  // poll is what follows in-page swaps.
  let PLUGIN_ID = new URLSearchParams(window.location.search).get("id");
  const POLL_MS = 1000;

  let hostAvailable = false;
  let mounted = false;
  // Which flavor of detail page this is: true = manual-setup page (the
  // group anchors to the tag row, buttons only while installed), false =
  // installable page (the group anchors to the Copy button).
  let passiveMount = false;

  // Page-specific rules (button geometry, tones, tooltip, position glyph);
  // the shared icon line-art and ribbon live in util.js. Styles are
  // injected as a <style> node instead of the manifest's content_css
  // pipeline: in Firefox the manifest CSS injection demonstrably does not
  // reach the page, leaving buttons unstyled.
  // Declarations mirror the marketplace's .copy-button rule and .copy-icon
  // line-art idiom exactly, using the page's own CSS tokens.
  const STYLES = `
.pi-group {
  display: inline-flex;
  align-items: center;
  gap: 7px;
}
/* Manual-setup pages: the group sits in the plugin tag row (a flex row of
   tag chips) under the preview; margin-left:auto pushes it to the right
   edge, align-self:center keeps it level with the chips (min-height 28px). */
.plugin-tags > .pi-group {
  margin-left: auto;
  align-self: center;
}
.pi-button {
  display: inline-flex;
  position: relative;
  min-height: 25px;
  padding: 0 8px !important;
  border: 1px solid var(--line-strong, #666666) !important;
  border-radius: 0 !important;
  background: transparent !important;
  align-items: center;
  gap: 3px;
  color: var(--text, #dddddd) !important;
  font-family: var(--mono, monospace);
  font-size: 11px;
  font-weight: 600;
  letter-spacing: 0.06em;
  text-transform: none;
  appearance: none !important;
  -moz-appearance: none !important;
}
.pi-button:hover {
  background: var(--panel-2, rgba(127, 127, 127, 0.12)) !important;
  color: var(--text, #dddddd) !important;
}
.pi-button:disabled {
  opacity: 0.55;
}
/* The page's ".command-panel-head > span span" rule (margin-left: 8px,
 * muted color, no uppercase) leaks into every span nested in our group.
 * Neutralize it on icon + label so both inherit the button's tone
 * (border color == text color == icon color via currentColor). */
.pi-button > span:not(.pi-tooltip) {
  margin-left: 0 !important;
  color: inherit !important;
}
.pi-button > [data-label] {
  letter-spacing: 0.06em !important;
}
.pi-button.pi-button-danger {
  color: var(--accent, #ffcead) !important;
}
/* Install action: the marketplace's own stable tone. Text and icon
 * (icons draw with currentColor). All button borders stay the base
 * .pi-button rule: var(--line-strong). */
.pi-button.pi-button-install {
  color: var(--stable, #b4c96f) !important;
}
.pi-icon {
  /* Three centered strokes ("align-center", the placement dialog's own
   * section glyph family), used as a mask (see below). */
  --pi-position: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' fill='none' stroke='%23000' stroke-width='1.9' stroke-linecap='round'%3E%3Cpath d='M4 6h16'/%3E%3Cpath d='M8 12h8'/%3E%3Cpath d='M4 18h16'/%3E%3C/svg%3E");
}
.pi-icon-enable::before {
  inset: 3px;
  border: 1px solid currentColor;
  transform: rotate(45deg);
}
.pi-icon-disable::before,
.pi-icon-disable::after {
  top: 2px;
  width: 1px;
  height: 9px;
  background: currentColor;
}
.pi-icon-disable::before {
  left: 4px;
}
.pi-icon-disable::after {
  right: 4px;
}
/* Position (bar widgets): the centered-stroke glyph, masked like the
 * update icon, so it takes the button's tone (base text color). */
.pi-icon-position {
  background: currentColor;
  -webkit-mask: var(--pi-position) center / contain no-repeat;
  mask: var(--pi-position) center / contain no-repeat;
}
/* Failure note: shown inside the button group when the host rejects an
 * action. A summoned wizard is the feedback for success, so a rejected
 * action must say so here: a silent failure reads as a dead click (e.g.
 * catalog-unreachable while this machine's DNS is broken). Inline-flex
 * item of the group, so it sits right of the buttons; the 1s state-sync
 * rebuild drops it with the group, and it auto-hides. */
.pi-action-note {
  font-family: var(--mono, monospace);
  font-size: 11px;
  letter-spacing: 0.04em;
  line-height: 1.3;
  color: var(--accent, #ffcead);
  white-space: normal;
  max-width: 320px;
}
/* Tooltip mirroring the marketplace's .control-tooltip: shown on hover/
 * focus of the button, anchored above its right edge. */
.pi-tooltip {
  position: absolute;
  z-index: 1000;
  right: 0;
  bottom: calc(100% + 8px);
  left: auto;
  width: max-content;
  max-width: min(300px, calc(100vw - 56px));
  padding: 5px 7px;
  border: 1px solid var(--line-strong, #666666);
  border-radius: 0;
  background: var(--panel-2, #1e1e24);
  color: var(--text, #dddddd);
  font-family: var(--sans, sans-serif);
  font-size: 11px;
  font-weight: 600;
  letter-spacing: 0;
  line-height: 1.3;
  text-align: left;
  text-transform: none;
  box-shadow: 0 8px 24px rgb(0 0 0 / 28%);
  opacity: 0;
  visibility: hidden;
  pointer-events: none;
}
.pi-button:hover .pi-tooltip,
.pi-button:focus .pi-tooltip {
  opacity: 1 !important;
  visibility: visible !important;
  pointer-events: auto;
}
`;

  // Icon + label + tooltip markup mirroring the marketplace Copy button
  // (13px CSS line-art icon, .control-tooltip hover box, aria-label).
  function makeButton(label, tooltip, extraClass, iconClass) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "copy-button has-control-tooltip pi-button" + (extraClass ? " " + extraClass : "");
    button.setAttribute("aria-label", tooltip);
    const icon = document.createElement("span");
    icon.className = "pi-icon " + iconClass;
    icon.setAttribute("aria-hidden", "true");
    const labelEl = document.createElement("span");
    labelEl.dataset.label = "";
    labelEl.textContent = label;
    const tip = document.createElement("span");
    tip.className = "control-tooltip pi-tooltip";
    tip.setAttribute("role", "tooltip");
    tip.setAttribute("aria-hidden", "true");
    tip.textContent = tooltip;
    button.append(icon, labelEl, tip);
    return button;
  }

  // Send the action and let the wizard on the desktop be the feedback.
  // Re-enable the button once the summon completes so that if the user cancels
  // the wizard, it can be reopened without reloading the page; when confirmed,
  // the state-sync poll rebuilds the buttons as soon as the live state changes.
  //
  // The install click never auto-clicks the site's Copy button: a cancelled
  // wizard would still have left the command on the clipboard. Copying is the
  // site's own visible button's job - an explicit action the user takes.

  // The host answers action failures with machine-readable reasons; map the
  // stable ones to human text (unknown reasons ride through verbatim).
  const ACTION_REASONS = {
    "catalog-unreachable": "Cannot reach the marketplace catalog (check this machine's network/DNS)",
    "host-not-registered": "Native host is not registered in this browser",
    "extension-error": "Native host is not registered in this browser",
    "no-response": "Native host did not answer",
    "host-error": "Native host did not answer",
    "host-timeout": "Native host did not answer in time",
    "wizard-not-available": "Desktop wizard is not available",
    "already-installed": "This plugin is already installed",
    "not-installed": "This plugin is not installed",
    "already-enabled": "This plugin is already enabled",
    "already-disabled": "This plugin is already disabled",
    "unknown-plugin-id": "Plugin is not in the marketplace catalog",
    "repo-mismatch": "Catalog repo does not match this plugin",
    "not-one-click-installable": "This plugin has no one-click install",
    "not-a-bar-widget": "This plugin has no bar icon to position",
    "invalid-plugin-id": "Invalid plugin id",
    "invalid-repo-url": "Invalid repo url",
  };

  function actionFailureText(response) {
    // wizard-not-available carries a trailing hint from the host; the key is
    // the leading machine-readable word.
    const reason = (response && response.reason) || "no-response";
    const key = reason.split(" ")[0];
    return ACTION_REASONS[key] || reason;
  }

  // One failure note per group, replaced by the next failure; a successful
  // action clears it.
  function showActionNote(button, text) {
    const group = button.closest(".pi-group");
    if (!group) return;
    const existing = group.querySelector(".pi-action-note");
    if (existing) existing.remove();
    const note = document.createElement("span");
    note.className = "pi-action-note";
    note.setAttribute("role", "status");
    note.textContent = text;
    group.append(note);
    setTimeout(() => {
      if (note.isConnected) note.remove();
    }, 8000);
  }

  function wireAction(button, plugin, type) {
    let busy = false;
    button.addEventListener("click", async (event) => {
      // Only real user clicks reach the host: the page's own scripts can
      // call button.click(), and a synthetic event must never trigger an
      // install/update on the user's behalf.
      if (!event.isTrusted) return;
      if (busy) return;
      busy = true;
      button.disabled = true;
      const action = typeof type === "function" ? type() : type;
      try {
        const response = await talkToHost({
          type: action,
          id: plugin.id,
          repo: plugin.repo,
          name: plugin.name,
        }, HOST_ACTION_TIMEOUT_MS);
        const group = button.closest(".pi-group");
        if (response && response.ok) {
          if (group) {
            const note = group.querySelector(".pi-action-note");
            if (note) note.remove();
          }
        } else {
          showActionNote(button, actionFailureText(response));
        }
      } finally {
        button.disabled = false;
        busy = false;
      }
    });
  }

  // ---- Update ribbon -----------------------------------------------------
  // An updatable card gets a diagonal UPDATE banner in its top-right corner
  // (only when the host reports updateAvailable, i.e. the plugin is behind
  // origin AND the "Update to unverified version" setting allows it: the
  // host hides unverified updates entirely when the setting is off, so the
  // extension never sees them). Clicking Update sends the action to the
  // host, which summons the desktop wizard in update mode: the wizard panel
  // is the confirmation gate (it shows the from/to versions and the
  // verification status) and the running panel covers the work. The shared
  // banner DOM (setRibbon) and its CSS live in util.js.

  // The detail page's ribbon host: the big preview image (top-right corner,
  // where the site shows "Expand image"), falling back to the Copy button.
  function detailRibbonTarget() {
    return document.querySelector("#detail-content .detail-preview")
      || document.querySelector("#detail-content [data-install-copy]");
  }

  // Size gate: the corner box is 96x96, so a preview smaller than that gets
  // no ribbon.  A ResizeObserver keeps the gate honest through responsive
  // relayout.
  const RIBBON_MIN_SIZE = 96;
  let ribbonTarget = null;
  let ribbonKind = null;
  let ribbonResizeObserver = null;

  function applyRibbonSize() {
    if (!ribbonTarget) return;
    const fits = ribbonTarget.offsetWidth >= RIBBON_MIN_SIZE
      && ribbonTarget.offsetHeight >= RIBBON_MIN_SIZE;
    setRibbon(ribbonTarget, fits ? ribbonKind : null);
  }

  function mountDetailRibbon(target, kind) {
    if (ribbonTarget && ribbonTarget !== target) setRibbon(ribbonTarget, null);
    ribbonTarget = target || null;
    ribbonKind = kind || null;
    if (ribbonResizeObserver) {
      ribbonResizeObserver.disconnect();
      ribbonResizeObserver = null;
    }
    if (!ribbonTarget) return;
    applyRibbonSize();
    if (typeof ResizeObserver === "function") {
      ribbonResizeObserver = new ResizeObserver(() => applyRibbonSize());
      ribbonResizeObserver.observe(ribbonTarget);
    }
  }

  // The installed-state buttons, shared by the installable page (anchored
  // beside the Copy button) and the manual-setup page (anchored in the tag
  // row). Label, icon and tone come from the live state; the state-sync poll
  // (1s) rebuilds the buttons when the host's answer changes, so the
  // wizard, the desktop, and the page can never drift apart.
  function installedButtons(plugin, state) {
    const buttons = [];
    const enabled = Boolean(state.enabled);
    // Bar widgets only, and only while installed (the host re-validates
    // both): opens the desktop placement dialog, the same one the bar
    // popup's Position shortcut summons. Left of the enable/disable verb.
    if (state.barWidget === true) {
      const position = makeButton("Position", "Position this plugin on the bar", "", "pi-icon-position");
      wireAction(position, plugin, "placement");
      buttons.push(position);
    }
    const verb = enabled ? "Disable" : "Enable";
    const tip = verb + " this plugin";
    const toggle = makeButton(
      verb, tip,
      enabled ? "pi-button-danger" : "pi-button-install",
      enabled ? "pi-icon-disable" : "pi-icon-enable"
    );
    wireAction(toggle, plugin, () => (enabled ? "disable" : "enable"));
    buttons.push(toggle);
    if (state.updateAvailable) {
      // Updatable (and allowed by the verification setting, see the host):
      // Update replaces Uninstall; the desktop wizard is the confirmation
      // gate (version details and verification status live in its panel).
      const update = makeButton("Update", "Update this plugin", "pi-button-danger", "pi-icon-update");
      wireAction(update, plugin, "update");
      buttons.push(update);
    } else {
      const uninstall = makeButton("Uninstall", "Uninstall this plugin", "pi-button-danger", "pi-icon-uninstall");
      wireAction(uninstall, plugin, "uninstall");
      buttons.push(uninstall);
    }
    return buttons;
  }

  function mountButtons(plugin, state) {
    // The marketplace renders a Copy button in the command panel head; we
    // group our buttons directly left of it and let it keep its own node
    // (the page's click listener survives the move).
    const copy = document.querySelector("#detail-content [data-install-copy]");
    if (!copy) return;
    const head = copy.closest(".command-panel-head") || copy.parentElement;
    if (!head || copy.closest(".pi-group")) return;

    const group = document.createElement("span");
    group.className = "pi-group";

    const buttons = [];
    if (!state.installed) {
      const install = makeButton("Install", "Install this plugin", "pi-button-install", "pi-icon-install");
      wireAction(install, plugin, "install");
      buttons.push(install);
    } else {
      buttons.push(...installedButtons(plugin, state));
    }

    head.insertBefore(group, copy);
    group.append(...buttons, copy);
    mountDetailRibbon(detailRibbonTarget(),
      state.installed && state.updateAvailable ? "update" : state.installed ? "installed" : null);
    mounted = true;
    lastState = state;
  }

  // Manual-setup (non-installable) pages: the same installed-state buttons,
  // appended to the plugin tag row under the preview (the injected CSS
  // right-aligns the group). Only mounted while the plugin is installed:
  // these pages carry no install path, so there is nothing to offer before
  // the wizard/desktop has installed it.
  function mountPassiveButtons(plugin, state) {
    const tags = document.querySelector(
      "#detail-content .plugin-detail-article > .plugin-tags");
    if (!tags || !state.installed) return;
    const group = document.createElement("span");
    group.className = "pi-group";
    group.append(...installedButtons(plugin, state));
    tags.appendChild(group);
    mountDetailRibbon(detailRibbonTarget(), state.updateAvailable ? "update" : "installed");
    mounted = true;
    passiveMount = true;
    lastState = state;
  }

  // Real-time sync: poll the host's live state every second. When it
  // diverges from the mounted buttons (wizard confirmed/cancelled, plugin
  // enabled/disabled/uninstalled on the desktop), rebuild the group. The Copy
  // button node is restored to the head first, so the page's own listener
  // survives every rebuild.
  let pollTimer = null;
  let polling = false;
  let lastState = null;
  // The state-sync visibilitychange handler, kept by reference so the
  // id-swap path can remove it instead of stacking one per navigation.
  let stateVisibility = null;

  function remountButtons(plugin, state) {
    if (passiveMount) {
      // Manual page: the group lives in the tag row (no Copy button to
      // restore). Rebuild it while installed; drop the group, the ribbon,
      // and the beacon on the uninstall transition. The poll keeps running
      // (it is what noticed), so a reinstall remounts everything.
      const group = document.querySelector(
        "#detail-content .plugin-detail-article > .plugin-tags > .pi-group");
      if (group) group.remove();
      setRibbon(detailRibbonTarget(), null);
      mounted = false;
      if (state.installed) {
        mountPassiveButtons(plugin, state);
        startBeacon(plugin);
      } else {
        stopBeacon(plugin);
      }
      return;
    }
    const group = document.querySelector(".pi-group");
    const copy = document.querySelector("#detail-content [data-install-copy]");
    if (!copy) return;
    if (group && group.parentElement) {
      group.parentElement.insertBefore(copy, group);
      group.remove();
    }
    setRibbon(detailRibbonTarget(), null);
    mounted = false;
    mountButtons(plugin, state);
  }

  async function syncOnce(plugin) {
    if (polling || document.hidden) return;
    // The id moved without a popstate (a SPA pushState navigation): follow
    // it here - this 1s poll is the only signal that path gives. Checked
    // before the stale-closure guard below, or the still-live poll of the
    // old plugin (its closure carries the old plugin object) would return
    // on plugin.id and never notice the URL moved.
    if (new URLSearchParams(window.location.search).get("id") !== PLUGIN_ID) {
      swapPluginId();
      return;
    }
    // plugin.id check: after a client-side id swap old poll/visibilitychange
    // closures may still fire; they must never mount the previous plugin
    // onto the new page.
    if (plugin.id !== PLUGIN_ID) return;
    polling = true;
    try {
      const state = await talkToHost({ type: "status", id: PLUGIN_ID }, HOST_STATUS_TIMEOUT_MS);
      if (!state || !state.ok || !lastState) return;
      if (state.installed !== lastState.installed
        || state.enabled !== lastState.enabled
        || state.updateAvailable !== lastState.updateAvailable
        || state.barWidget !== lastState.barWidget) {
        lastState = state;
        remountButtons(plugin, state);
      }
    } finally {
      polling = false;
    }
  }

  function startStateSync(plugin) {
    if (pollTimer) return;
    pollTimer = setInterval(() => syncOnce(plugin), POLL_MS);
    // Named handler: the id-swap path removes it (same constraint as the
    // beacon listeners) so per-navigation closures cannot pile up.
    stateVisibility = () => { if (!document.hidden) syncOnce(plugin); };
    document.addEventListener("visibilitychange", stateVisibility);
  }

  // Bar-icon watcher beacon: the plugin page is watched only while it is
  // the user's visible tab in a focused browser window — the bar widget
  // shows the plugin while the record is live: fresh (≤12s) and not
  // paused. "watch" re-records the page with the local host every few
  // seconds. The tab going hidden or the page unloading sends "unwatch"
  // (id-scoped) right away, so tab switches follow instantly. Losing OS
  // window focus marks the record "paused" (id-scoped on the host): the
  // widget drops it on its next poll (≤2s), so an app switch clears the
  // bar content almost immediately. No "unwatch" on blur, because Firefox
  // fires focus/blur per window on every tab switch and the quickshell
  // bar's own popup steals focus — a blur-unwatch deleted the live record
  // under an active tab; the pause is recoverable, the next focus sends a
  // live "watch" and the icon lights again.
  const BEACON_REFRESH_MS = 5000;
  let beaconTimer = null;
  let beaconActive = false;
  let beaconHandlers = null;
  // Window activation: blur/focus fire when the browser window gains or
  // loses OS focus to another application.
  let windowFocused = document.hasFocus();

  function beaconShouldBeActive() {
    return !document.hidden && windowFocused;
  }

  function sendBeacon(plugin, unwatch, paused) {
    const message = unwatch
      ? { type: "unwatch", id: plugin.id }
      : { type: "watch", id: plugin.id, repo: plugin.repo, name: plugin.name };
    if (!unwatch && paused) message.paused = true;
    talkToHost(message, HOST_STATUS_TIMEOUT_MS);
  }

  function setBeacon(plugin, active) {
    if (active === beaconActive) return;
    const wasActive = beaconActive;
    beaconActive = active;
    // Activation sends a live "watch". Deactivation (window blur) marks the
    // record paused instead of staying silent: the bar widget drops the
    // paused record on its next poll (<=2s), so switching to another
    // application clears the panel content almost immediately instead of
    // waiting out the 12s staleness. The record itself survives: the bar
    // popup's focus steal (Firefox fires blur on tab switches too) is
    // recovered by the next focus, which sends a live "watch" again.
    if (active) sendBeacon(plugin, false, false);
    else if (wasActive) sendBeacon(plugin, false, true);
  }

  function startBeacon(plugin) {
    if (beaconTimer || !plugin) return;
    windowFocused = document.hasFocus();
    const refresh = () => setBeacon(plugin, beaconShouldBeActive());
    const leave = () => {
      // Explicit tab/page departure: drop the record now (id-scoped, so a
      // late arrival can never wipe a newer tab's record) so switching
      // away from the plugin tab dims the icon immediately.
      beaconActive = false;
      sendBeacon(plugin, true);
    };
    setBeacon(plugin, beaconShouldBeActive());
    // setBeacon only sends on transitions; the bar widget treats a record
    // older than 12s as gone, so an active beacon must re-send "watch" on
    // every tick, not only when focus/visibility flip.
    beaconTimer = setInterval(() => {
      if (beaconActive) sendBeacon(plugin, false, false);
      else setBeacon(plugin, beaconShouldBeActive());
    }, BEACON_REFRESH_MS);
    const onVisibility = () => {
      if (document.hidden) leave();
      else refresh();
    };
    const onFocus = () => { windowFocused = true; refresh(); };
    const onBlur = () => { windowFocused = false; refresh(); };
    document.addEventListener("visibilitychange", onVisibility);
    window.addEventListener("focus", onFocus);
    window.addEventListener("blur", onBlur);
    window.addEventListener("pageshow", refresh);
    window.addEventListener("pagehide", leave);
    // Keep the listener references: a passive page whose plugin gets
    // uninstalled stops the beacon (stopBeacon), and listeners the
    // closures left behind would revive it on the next focus or tab switch.
    beaconHandlers = {
      onVisibility, onFocus, onBlur, onPageshow: refresh, onPagehide: leave,
    };
  }

  // Full beacon teardown (used when a passive page's plugin transitions to
  // uninstalled): stop renewing, drop the live record, and remove the
  // listeners so nothing can restart the beacon while the plugin is gone.
  function stopBeacon(plugin) {
    if (beaconHandlers) {
      document.removeEventListener("visibilitychange", beaconHandlers.onVisibility);
      window.removeEventListener("focus", beaconHandlers.onFocus);
      window.removeEventListener("blur", beaconHandlers.onBlur);
      window.removeEventListener("pageshow", beaconHandlers.onPageshow);
      window.removeEventListener("pagehide", beaconHandlers.onPagehide);
      beaconHandlers = null;
    }
    if (beaconTimer) {
      clearInterval(beaconTimer);
      beaconTimer = null;
    }
    if (beaconActive) {
      beaconActive = false;
      sendBeacon(plugin, true);
    }
  }

  async function init() {
    if (!PLUGIN_ID) return;
    injectStyles("pi-content-styles", STYLES);
    // Ping first: buttons only ever exist on machines that can act on them.
    hostAvailable = await pingHost();
    if (!hostAvailable) return;

    let plugin = null;
    try {
      const catalog = await loadCatalog();
      const pluginList = Array.isArray(catalog) ? catalog : (catalog && catalog.plugins) || [];
      plugin = pluginList.find((item) => item && item.id === PLUGIN_ID);
    } catch (_e) {
      return;
    }
    if (!plugin) return;
    if (!installable(plugin)) {
      // Not installable from the browser (no install command, built-in,
      // failed upstream check): a plugin installed on this machine is fully
      // manageable — the host validates enable/disable/update/uninstall
      // generically against local state for every installed plugin — so
      // mirror the live state here: the corner banner on the preview, the
      // installed-state action buttons in the tag row, and the bar-icon
      // beacon. Not installed: nothing to show, but keep polling so an
      // install from the wizard or the desktop mounts everything.
      const state = await talkToHost({ type: "status", id: PLUGIN_ID }, HOST_STATUS_TIMEOUT_MS);
      if (state && state.ok && !state.firstParty) {
        // Mark the page flavor and seed the sync baseline now, so the 1s
        // state poll is alive even before anything is mounted (an install
        // from the wizard or the desktop must mount the ribbon + buttons).
        passiveMount = true;
        lastState = state;
        if (state.installed) {
          startBeacon(plugin);
          // The detail section renders async: try the existing DOM first
          // (the page usually finished before this script's host ping
          // resolved), and only wait via observer until the preview and
          // the tag row are there.
          const tryMountPassive = () => {
            if (mounted || plugin.id !== PLUGIN_ID) return true;
            const preview = document.querySelector("#detail-content .detail-preview");
            const tags = document.querySelector(
              "#detail-content .plugin-detail-article > .plugin-tags");
            if (!preview || !tags) return false;
            mountPassiveButtons(plugin, lastState || state);
            return true;
          };
          if (!tryMountPassive()) {
            const detailHost = document.querySelector("#detail-content") || document.documentElement;
            const detailObserver = new MutationObserver(() => {
              if (tryMountPassive()) detailObserver.disconnect();
            });
            detailObserver.observe(detailHost, { childList: true, subtree: true });
          }
        }
        startStateSync(plugin);
      }
      return;
    }

    const state = await talkToHost({ type: "status", id: PLUGIN_ID }, HOST_STATUS_TIMEOUT_MS);
    if (!state || !state.ok || state.firstParty) return;

    // The detail section renders async after the page's own catalog fetch.
    mountButtons(plugin, state);
    if (mounted) { startStateSync(plugin); startBeacon(plugin); }
    const target = document.querySelector("#detail-content");
    if (!target || mounted) return;
    const observer = new MutationObserver(() => {
      if (mounted || plugin.id !== PLUGIN_ID) {
        observer.disconnect();
        return;
      }
      if (document.querySelector("#detail-content [data-install-copy]")) {
        mountButtons(plugin, lastState || state);
        if (mounted) { startStateSync(plugin); startBeacon(plugin); }
        observer.disconnect();
      }
    });
    observer.observe(target, { childList: true, subtree: true });
  }

  // The marketplace can swap the id query param without a document reload,
  // and the swap may come from history back/forward (popstate) or from an
  // in-page pushState navigation, which fires no popstate at all. Either
  // way the page must follow the id: otherwise the old plugin's buttons
  // stay mounted AND the beacon keeps renewing the old watch record,
  // lighting the bar icon for a plugin the user is not looking at. Drop the
  // old plugin (the unwatch is id-scoped, so a bare id is enough) and
  // re-run the mount pipeline. Called from the popstate listener and from
  // the 1s state poll (the only signal the pushState path gives).
  function swapPluginId() {
    const next = new URLSearchParams(window.location.search).get("id");
    if (next === PLUGIN_ID) return;
    if (PLUGIN_ID) stopBeacon({ id: PLUGIN_ID });
    if (pollTimer) {
      clearInterval(pollTimer);
      pollTimer = null;
    }
    if (stateVisibility) {
      document.removeEventListener("visibilitychange", stateVisibility);
      stateVisibility = null;
    }
    const group = document.querySelector(".pi-group");
    if (group) {
      // mountButtons moved the site's Copy button into the group; put it
      // back on the page (like remountButtons) before dropping ours.
      const copy = document.querySelector("#detail-content [data-install-copy]");
      if (copy && group.contains(copy)) group.parentElement.insertBefore(copy, group);
      group.remove();
    }
    setRibbon(detailRibbonTarget(), null);
    mounted = false;
    passiveMount = false;
    // Clear the baseline: it describes the OLD plugin, and the mount paths
    // mount with `lastState || state` - seeding the new page from it would
    // show the previous plugin's buttons, and mountButtons would then
    // store it as the new plugin's truth.
    lastState = null;
    PLUGIN_ID = next;
    init();
  }

  window.addEventListener("popstate", swapPluginId);

  init();
})();
