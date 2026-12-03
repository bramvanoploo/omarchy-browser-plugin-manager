import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
// Qt 6.12 (Omarchy 4.5+) declares its own QtQuick Color type that shadows
// the bare qs.Commons Color singleton, so color lookups need the alias.
import qs.Commons as Commons
import qs.Ui

// Omarchy PlugBrug bar widget (watcher mode).
//
// The icon lights up while a focused browser window has an installable
// plugin page on its active tab: the extension renews a beacon record with
// the native host every few seconds, the host writes it to
// browser-watch.json in the state dir, and this widget reads that file. A
// beacon that stops dims the icon: a tab close/pagehide unwatches (file
// gone) right away, a blurred window stamps the record "paused" (dropped on
// the next poll), and a killed browser leaves the record to staleness.
//
// Left click focuses the browser and selects the first open marketplace
// tab (plugins.omarchy.org) when one is present — the extension keeps the
// host posted with every open tab, and the click routes through a focus
// request the tab answers — and the dropdown stays closed for that click.
// Without a marketplace tab, left click opens a dropdown with the watched
// plugin's header title (the same identity line the wizard panels show)
// and buttons to manage it:
// Install, Update, Enable/Disable, Uninstall, and a Position button that
// opens the settings panel's placement step for the watched plugin (the
// bar-section grid lives there now, not inline in this popup).
// Install, Uninstall, and Update summon the wizard overlay: the beacon
// record is a display hint only, and every action is re-validated and
// confirmed there, exactly like the browser buttons. Placement is a
// plain layout change: the wizard's placement step writes the move
// command and the widget runs the official `omarchy bar move` directly.
//
// Right click opens the settings panel (same header pattern): two per-plugin
// update lists capped to three visible rows that fade at the edge when more
// rows scroll below (verified first, then unverified; each
// with a title, a count, and a compact install button that updates just that
// plugin) with a "Update N plugins now" button above them (only while updates
// are available), a plugin-update poll every 10m / 30m / 1h / 5h / daily with
// a refresh button below the lists, a toggle for updating to unverified
// latest versions (default:
// verified only), and the two browser-store links with per-family installed
// indicators. Every update, single or batch, goes through a confirmation card
// in the panel before the worker runs. The poll
// detects outdated plugins exactly like omaplug does (git HEAD behind
// origin/HEAD via fetch + merge-base); the bar icon carries an
// omaplug-identical accent pill counting the updates the verification
// setting allows to apply, in its top-right corner (hidden at 0), a poll
// that finds new outdated plugins sends a notification offering the update
// (silenceable from settings), and the settings persist to settings.json in
// the state dir.
Panel {
  id: root
  moduleName: "bramvanoploo.omarchy-browser-plugin-manager"
  ipcTarget: "bramvanoploo.omarchy-browser-plugin-manager"

  IpcHandler {
    target: "bramvanoploo.omarchy-browser-plugin-manager.bar"
    function openSettings(): void { root.toggleSettings() }
    function closeSettings(): void { root.settingsOpen = false }
    function toggleSettings(): void { root.toggleSettings() }
    function togglePopup(): void { root.toggleLeft() }
  }

  readonly property string managerId: "bramvanoploo.omarchy-browser-plugin-manager"
  readonly property string marketplaceUrl: "https://plugins.omarchy.org/"
  // qs.Ui's Panel does not lift the bar geometry the way BarWidget does;
  // mirror it from the injected bar facade so the slot adapts to top/bottom
  // and left/right bars, and declare fixedEdge so the host injects it.
  readonly property bool vertical: bar ? bar.vertical : false
  readonly property int barSize: bar ? bar.barSize : Style.bar.sizeHorizontal
  property string fixedEdge: "center"
  // Must match the beacon interval/staleness in the host and extension:
  // a live beacon renews every 5s, so 12s without a renewal means gone
  // (that is the browser-killed path). An app switch marks the record
  // "paused" right at the blur, so the dimming lands on the next poll.
  readonly property int beaconStaleMs: 12000

  readonly property string stateDir: {
    var base = Quickshell.env("XDG_STATE_HOME")
    if (!base) base = (Quickshell.env("HOME") || "/tmp") + "/.local/state"
    return base + "/omarchy/" + managerId
  }
  readonly property string watchPath: stateDir + "/browser-watch.json"
  readonly property string tabsPath: stateDir + "/browser-tabs.json"
  readonly property string focusPath: stateDir + "/browser-focus.json"

  // Presence heartbeats: every open marketplace tab (catalog or detail,
  // focused or not) renews a record in browser-tabs.json every ~2s. A
  // fresh record means a left click can jump the browser to that tab
  // instead of opening the dropdown. Records age out by ts (host prunes
  // on write; killed browsers simply stop renewing).
  readonly property int tabStaleMs: 10000
  property int liveTabCount: 0

  // True while a fresh heartbeat marks the tab the user is looking at (the
  // active tab of a focused browser window) as a plugin detail page. The
  // bar icon's left click then opens the popup panel straight away: the
  // plugin is on screen, so there is nothing to jump to.
  property bool activePluginPage: false

  // Focus jump request: written to browser-focus.json; the host stamps
  // consumedBy with the key of the visiting tab that answers, and that tab
  // asks the browser to focus its window and select itself. The popup
  // stays closed for that click. A request nobody answers is dropped by
  // the host as stale; the local timer forgets it in parallel.
  property bool focusPending: false
  property int focusNonce: 0
  readonly property int focusRequestTimeoutMs: 6000

  // Parsed beacon record ({id, repo, name, pid, ts, paused?}) or null.
  // "paused" is stamped by the host when the tab's browser window loses
  // OS focus; focus regained sends a live record again.
  property var watchState: null
  property real nowMs: 0
  readonly property bool beaconLive: watchState !== null && nowMs > 0
    && (nowMs - Number(watchState.ts) * 1000) < beaconStaleMs
    && watchState.paused !== true

  // What the popup shows. The popup freezes on the plugin captured when it
  // opens: the menu must never swap or lose its content mid-interaction
  // (the record can die while open: the beacon paused by an app switch, the
  // tab closed). Two capture windows stay open: the reload issued on open
  // (captureOnOpen: a tab switch right before opening must be picked up,
  // the 2s poll may not have run), and a popup showing the placeholder (a
  // switched-to page renews its beacon ~1s after the switch, so a fresh
  // record can fill the open popup). The icon follows beaconLive.
  readonly property bool popupLive: beaconLive || (root.opened && root.watchState !== null)
  // One capture allowed right after the popup opens (consumed by
  // applyWatch; kept on transient read hiccups so the next poll retries).
  property bool captureOnOpen: false

  // Live local state for the watched plugin, refreshed while the popup is
  // open (the wizard can change it while the dropdown sits there).
  property bool statusChecked: false
  property bool pluginInstalled: false
  property bool pluginEnabled: false
  property bool isBarWidget: false
  property string statusForId: ""
  property string moveSection: ""

  // ---- settings panel ----------------------------------------------------
  // The settings panel is a system overlay (the wizard): it opens on right
  // click independently of any watched page, renders the snapshot published
  // below, and routes every control back through the cmd file. Opening
  // never starts a check (the poll and the setting toggles refresh the
  // lists). Re-summoning while open refreshes the panel in place; the
  // wizard sends a "closed" command when it closes, which stops the
  // republish timer.
  property bool settingsOpen: false

  function toggleSettings() {
    root.openSettingsChannel()
    root.summonSettingsWizard()
  }

  // The settings-channel half of toggleSettings (session mint, truncate,
  // snapshot publish), shared with the popup's placement shortcut.
  function openSettingsChannel() {
    root.close()
    managerManifestFile.reload()
    // Fresh command session: drop the seen-seq bookkeeping, truncate
    // any log a previous (possibly crashed) session left on disk, and
    // mint a session id the wizard echoes in its "closed" command. The
    // truncate is async, so a stale "closed" can be read before it
    // lands; the session gate makes that read inert.
    root.settingsSeenCmd = ({})
    root.settingsSession = String(Date.now()) + "-"
      + String(Math.floor(Math.random() * 1e6))
    root.consumeSettingsCmd()
    root.settingsOpen = true
    root.refreshInstalledPlugins()
    root.publishSettingsSnapshot()
  }

  function toggleLeft() {
    // Before opening the manage popup: when the accompanying browser
    // extension is missing from every installed browser, or from the
    // default browser specifically, this click opens the extension setup
    // dialog instead of the popup. Declining the dialog silences it for
    // good (extensionDismissPath).
    var reason = root.extensionPromptReason()
    if (reason !== "") {
      // Same popup/settings teardown as the ungated path, so a click that
      // gets intercepted never leaves a popup open behind the dialog.
      root.settingsOpen = false
      root.close()
      root.summonExtensionPrompt(reason)
      return
    }
    root.settingsOpen = false
    root.toggle()
  }

  // Map a .desktop id onto the extension family its store serves; the
  // regex is a word match, so "brave-browser.desktop" is chromium and
  // plain "firefox.desktop" falls through (identical to the wizard's).
  function browserFamily(desktopId) {
    var s = String(desktopId || "").toLowerCase()
    return /(chrome|chromium|brave|vivaldi|opera|edge|iridium|yandex|slimjet|slimbrowser)/.test(s)
      ? "chromium" : "firefox"
  }

  function applyExtensionSeen(raw) {
    var obj = null
    try { obj = JSON.parse(String(raw || "{}")) } catch (e) { obj = null }
    if (!obj || typeof obj !== "object") obj = {}
    root.seenChrome = Number(obj.chrome || 0) > 0
    root.seenFirefox = Number(obj.firefox || 0) > 0
  }

  // "" opens the popup as always; "none" means no installed browser has
  // the extension; "missing-default" means some browser has it but the
  // default browser does not. No browser family installed at all never
  // gates (nothing to install into).
  function extensionPromptReason() {
    if (root.extensionPromptDismissed) return ""
    var chromeInstalled = root.chromeLaunchBin !== ""
    var firefoxInstalled = root.firefoxLaunchBin !== ""
    if (!chromeInstalled && !firefoxInstalled) return ""
    if ((chromeInstalled && root.seenChrome) || (firefoxInstalled && root.seenFirefox)) {
      var fam = root.browserFamily(root.defaultBrowserId)
      if (root.defaultBrowserId !== ""
        && (fam === "chromium" ? chromeInstalled : firefoxInstalled)
        && !(fam === "chromium" ? root.seenChrome : root.seenFirefox))
        return "missing-default"
      return ""
    }
    return "none"
  }

  // Summon the browser extension setup overlay (the wizard's
  // browser-prompt stage) with the gate reason and the families the
  // extension is seen in, so the dialog can name them; same summon path
  // as summonWizard. Re-read the default browser so the next click
  // reflects a change to it.
  function summonExtensionPrompt(reason) {
    var seen = []
    if (root.seenChrome) seen.push("chrome")
    if (root.seenFirefox) seen.push("firefox")
    var payload = JSON.stringify({
      source: "bar",
      mode: "browser-prompt",
      id: root.managerId,
      reason: reason,
      seenFamilies: seen
    })
    if (!(root.bar && root.bar.shell
      && typeof root.bar.shell.summon === "function"
      && root.bar.shell.summon(root.moduleName, payload) === true)) {
      Quickshell.execDetached(["omarchy-shell", "-q", "shell", "summon",
        root.moduleName, payload])
    }
    defaultBrowserProc.running = true
  }

  // Settings (persisted to settings.json in the state dir, beside the
  // beacon): update-poll interval, the unverified toggle, and the
  // update-notification toggle. Defaults: 1h, verified-only, notifications
  // on.
  readonly property string settingsPath: stateDir + "/settings.json"
  // System settings panel plumbing: the wizard overlay renders from a
  // snapshot published to settings-payload.json and writes commands back
  // through settings-cmd.json. The widget owns settings.json, the catalog
  // poll, and the detached workers; the wizard is pure presentation.
  readonly property string settingsPayloadPath: stateDir + "/settings-payload.json"
  readonly property string settingsCmdPath: stateDir + "/settings-cmd.json"
  property var settingsSeenCmd: ({})
  // Identifies the current settings-panel open session. The wizard echoes
  // it in its "closed" command; a "closed" from an older session (one left
  // on disk, read before the truncate-on-open lands) is ignored, so it can
  // never instantly re-close a freshly opened panel.
  property string settingsSession: ""

  // Left-click gating for the browser extension (see extensionPromptReason
  // below): the extension heartbeats a "seen" stamp per browser family
  // through the host into extensionSeenPath, and declining the gated dialog
  // writes extensionDismissPath so it never returns on a click (an
  // extension update or plugin reinstall clears the gate again).
  property string extensionSeenPath: stateDir + "/browser-extension-seen.json"
  property string extensionDismissPath: stateDir + "/browser-prompt-dismissed.json"
  property bool seenChrome: false
  property bool seenFirefox: false
  property bool extensionPromptDismissed: false
  // .desktop id of the default browser (e.g. "firefox.desktop"): the
  // "missing default browser" gate compares it against the family the
  // extension is seen in. Read at startup and refreshed per summon.
  property string defaultBrowserId: ""
  readonly property var pollIntervalMinutes: [10, 30, 60, 300, 1440]
  readonly property var pollIntervalLabels: ["10m", "30m", "1h", "5h", "Daily"]
  property int pollMinutes: 60
  property bool allowUnverified: false
  property bool notifyUpdates: true
  property bool settingsLoaded: false
  property bool settingsSaving: false
  property bool settingsSaveFailed: false

  function settingsObject() {
    return { pollMinutes: root.pollMinutes, allowUnverified: root.allowUnverified,
      notifyUpdates: root.notifyUpdates }
  }

  function applySettings(raw) {
    // settingsLoaded gates saving until a load was attempted: the widget
    // must never overwrite a settings file it has not read yet.
    root.settingsLoaded = true
    try {
      var d = JSON.parse(String(raw || "{}"))
      if (d && typeof d === "object") {
        if (root.pollIntervalMinutes.indexOf(Number(d.pollMinutes)) !== -1)
          root.pollMinutes = Number(d.pollMinutes)
        if (typeof d.allowUnverified === "boolean")
          root.allowUnverified = d.allowUnverified
        else
          root.allowUnverified = false
        if (typeof d.notifyUpdates === "boolean")
          root.notifyUpdates = d.notifyUpdates
      }
    } catch (e) {
      // Corrupt file: keep the current (default) values and rewrite below.
    }
    // First run (load failed) and corrupt files land here: write the
    // current values exactly once. Qt.callLater keeps this outside the
    // FileView's own load signal.
    Qt.callLater(root.saveSettings)
  }

  function saveSettings() {
    if (root.settingsSaving || !root.settingsLoaded) return
    var content = JSON.stringify(root.settingsObject(), null, 2) + "\n"
    // Identical content: FileView.setText writes nothing and no save signal
    // ever arrives, so the save-wait timer would flag a false write failure
    // (the file already holds exactly these values: nothing to persist).
    if (settingsFile.text() === content) return
    root.settingsSaving = true
    settingsFile.setText(content)
  }

  function setPollInterval(minutes) {
    if (root.pollIntervalMinutes.indexOf(Number(minutes)) === -1) return
    root.pollMinutes = Number(minutes)
    root.saveSettings()
  }

  function setAllowUnverified(on) {
    var next = on === true
    if (root.allowUnverified === next) return
    root.allowUnverified = next
    root.saveSettings()
    // The verified/unverified lists the user watches change meaning with
    // this toggle, so refresh the available updates immediately. A check
    // already running fetches the full verified-flagged set and applies it
    // under the new setting when it lands, so skipping then is correct.
    root.checkForUpdates()
  }

  function setNotifyUpdates(on) {
    var next = on === true
    if (root.notifyUpdates === next) return
    root.notifyUpdates = next
    root.saveSettings()
    // Re-enabling should offer the currently pending set again: clear the
    // dedupe key and re-poll. Turning it off needs nothing: the poll keeps
    // updating the badge and lists silently.
    root.lastNotifiedKey = ""
    root.checkForUpdates()
  }

  // ---- update poll -------------------------------------------------------
  // Every installed user (non-first-party) plugin whose git HEAD is behind
  // origin (omaplug's fetch/merge-base model, so both widgets count the same
  // set). updateList holds the outdated ones ({id, name, installed, latest,
  // remote, verified}); the bar badge shows the eligibleCount
  // size (hidden at 0) — the subset the verification setting allows to
  // update (all when unverified is on, verified-only otherwise).
  property var updateList: []
  readonly property int updateCount: root.updateList.length
  readonly property int eligibleCount: root.allowUnverified
    ? root.updateCount
    : root.updateList.filter(function (p) { return p.verified === true }).length
  property bool updateChecking: false
  property bool updateCheckFailed: false
  property string lastCheckText: "never"
  // Ids of the last notified outdated set: a poll offers the update once
  // per new set (ids join), so an unchanged repeat poll never nags.
  property string lastNotifiedKey: ""

  function eligibleUpdates() {
    return root.allowUnverified ? root.updateList
      : root.updateList.filter(function (p) { return p.verified === true })
  }

  // The settings panel shows the pending updates as two separate lists so
  // the verification state of every single update stays explicit.
  function verifiedUpdates() {
    return root.updateList.filter(function (p) { return p.verified === true })
  }

  function unverifiedUpdates() {
    return root.updateList.filter(function (p) { return p.verified !== true })
  }

  function checkForUpdates() {
    if (updateCheckProc.running) return
    root.updateChecking = true
    root.publishSettingsSnapshot()
    updateCheckProc.running = true
  }

  // Catalog details for the Manage rows (id -> {author, description,
  // repo}): rides every successful check envelope (see the check command)
  // and keeps surviving failed checks, so offline the rows keep the detail
  // from the last reachable catalog.
  property var catalogDetails: ({})

  function applyCheckResult(res) {
    root.updateChecking = false
    if (res && res.ok === true && Array.isArray(res.plugins)) {
      root.updateList = res.plugins
      root.updateCheckFailed = false
      if (res.details && typeof res.details === "object") {
        root.catalogDetails = res.details
      }
      // The rows' updatable/version decoration comes from the updateList
      // just replaced (and the catalog detail rides the same envelope): a
      // successful check always rebuilds the installed rows, so the Manage
      // tab's highlight badges follow the new list instead of the read
      // that happened to precede the first check.
      root.refreshInstalledPlugins()
      // Locale-aware clock: the shell's own language setting picks the
      // format (digits and 12/24 h follow it), matching the formatLocale
      // used everywhere else in the shell. Narrow spaces (12h locales join
      // the dayPeriod with U+202F) are normalized to plain spaces: the
      // shell's mono font lacks them, and the glyph fallback tallens the
      // settings header's subtitle line a few px the moment a check lands.
      root.lastCheckText = new Date().toLocaleTimeString(
        I18n.formatLocale, { hour: "2-digit", minute: "2-digit" })
        .replace(/[\u202f\u2009\u00a0]/g, " ")
      // Offer the update when a check finds a new eligible set: the
      // notification is how this widget "offers" anything (the button lives
      // in the settings panel). Unverified updates are not counted while
      // "Update to unverified versions" is disabled; they stay visible in
      // the panel and tooltip, and the badge/notification count only the
      // eligible ones.
      var eligible = root.eligibleUpdates()
      var ids = eligible.map(function (p) { return String(p.id) }).sort().join(",")
      if (ids !== root.lastNotifiedKey) {
        root.lastNotifiedKey = ids
        // The dedupe key tracks the set even while notifications are off,
        // so re-enabling offers only a set that changed in the meantime
        // (setNotifyUpdates clears the key to re-offer the current one).
        if (ids !== "" && root.notifyUpdates) {
          var n = eligible.length
          root.notify("Plugin updates available",
            n + " plugin" + (n === 1 ? " update is" : " updates are") + " available."
            + " Right-click the bar icon to update.")
        }
      }
    } else {
      // A failed catalog fetch keeps the last known list (offline must not
      // blank the badge); the panel explains the failed check.
      root.updateCheckFailed = true
    }
    root.publishSettingsSnapshot()
  }

  // The browser-extension store pages. The panel shows each family's
  // supported-browser list (the list order doubles as launch priority);
  // installed names are highlighted in accent, and each store button
  // opens its page in the first installed browser of that family.
  readonly property string chromeStoreUrl: "https://chromewebstore.google.com/detail/nalcgjmbglkcmohokidcmogcbpmhkdjf"
  readonly property string firefoxStoreUrl: "https://addons.mozilla.org/firefox/addon/omarchy-browser-plugin-manager/"
  readonly property var chromeBrowsers: [
    { key: "chrome", label: "Chrome", bins: ["google-chrome", "google-chrome-stable"] },
    { key: "chromium", label: "Chromium", bins: ["chromium", "chromium-browser"] },
    { key: "brave", label: "Brave", bins: ["brave-browser", "brave"] },
    { key: "edge", label: "Edge", bins: ["microsoft-edge", "edge"] },
    { key: "vivaldi", label: "Vivaldi", bins: ["vivaldi-stable", "vivaldi"] },
    { key: "opera", label: "Opera", bins: ["opera"] }
  ]
  readonly property var firefoxBrowsers: [
    { key: "firefox", label: "Firefox incl. ESR", bins: ["firefox", "firefox-esr"] },
    { key: "waterfox", label: "Waterfox", bins: ["waterfox"] },
    { key: "librewolf", label: "LibreWolf", bins: ["librewolf"] },
    { key: "tor", label: "Tor Browser", bins: ["torbrowser-launcher", "torbrowser"] },
    { key: "icecat", label: "IceCat", bins: ["icecat"] },
    { key: "zen", label: "Zen", bins: ["zen-browser", "zen"] }
  ]
  // Launcher binary per browser key, from the PATH probe ("" = not installed).
  property var chromeInstalledBins: ({})
  property var firefoxInstalledBins: ({})

  // Probe script: one line per browser "family key bin" (bin "-" when not
  // on PATH). Keys and bins are fixed literals from the lists above, so the
  // interpolation into the script is safe.
  function browserProbeScript() {
    var lines = []
    var groups = [["chrome", root.chromeBrowsers], ["firefox", root.firefoxBrowsers]]
    groups.forEach(function (g) {
      g[1].forEach(function (b) {
        lines.push('hit=""; for b in ' + b.bins.join(" ")
          + '; do command -v "$b" >/dev/null 2>&1 && { hit="$b"; break; }; done;'
          + " echo " + g[0] + " " + b.key + ' "${hit:--}"')
      })
    })
    return lines.join("; ")
  }

  function applyProbeOutput(text) {
    var chrome = {}
    var firefox = {}
    String(text || "").split("\n").forEach(function (line) {
      var parts = String(line).trim().split(" ")
      if (parts.length !== 3) return
      var bin = parts[2] === "-" ? "" : parts[2]
      if (parts[0] === "chrome") chrome[parts[1]] = bin
      else if (parts[0] === "firefox") firefox[parts[1]] = bin
    })
    root.chromeInstalledBins = chrome
    root.firefoxInstalledBins = firefox
  }

  function firstInstalledBin(families, installed) {
    for (var i = 0; i < families.length; i++)
      if (installed[families[i].key]) return String(installed[families[i].key])
    return ""
  }

  // Display name of the browser a store button launches, for the button
  // label; "" means the family is not installed, so xdg-open opens the
  // system default browser.
  function firstInstalledLabel(families, installed) {
    for (var i = 0; i < families.length; i++)
      if (installed[families[i].key]) return String(families[i].label)
    return ""
  }

  function storeButtonLabel(base, launchLabel) {
    // The list label "Firefox incl. ESR" is only the ESR clarification, which
    // the list line above already carries; the button keeps the short name.
    var short = String(launchLabel || "").split(" incl.")[0]
    return base + " (" + (short !== "" ? short : "default browser") + ")"
  }

  // Support list as rich text: installed names get the accent color. The
  // hex form is required because styled text carries no Color objects.
  function supportHtml(families, installed) {
    // Strip the leading #, drop the alpha pair of the 8-digit form, and
    // only accept a proper 6-digit hex; an unresolvable singleton (early
    // theme init) falls back to neutral gray instead of a malformed `color:#`.
    var s = String(Commons.Color.accent)
    if (s.charAt(0) === "#") s = s.substring(1)
    if (s.length === 8) s = s.substring(2)
    var hex = /^[0-9a-fA-F]{6}$/.test(s) ? "#" + s : "#8c8c8c"
    return families.map(function (b) {
      var label = String(b.label)
      if (installed[b.key])
        return '<span style="color:' + hex + '">' + label + "</span>"
      return label
    }).join(", ")
  }

  readonly property string chromeSupportHtml: supportHtml(chromeBrowsers, chromeInstalledBins)
  readonly property string firefoxSupportHtml: supportHtml(firefoxBrowsers, firefoxInstalledBins)
  readonly property string chromeLaunchBin: firstInstalledBin(chromeBrowsers, chromeInstalledBins)
  readonly property string firefoxLaunchBin: firstInstalledBin(firefoxBrowsers, firefoxInstalledBins)
  readonly property string chromeLaunchLabel: firstInstalledLabel(chromeBrowsers, chromeInstalledBins)
  readonly property string firefoxLaunchLabel: firstInstalledLabel(firefoxBrowsers, firefoxInstalledBins)

  // Launcher names this widget may ever exec: every bin from the browser
  // family tables above. A settings command can only pick from this list,
  // never an arbitrary argv[0].
  function allowedBrowserBins() {
    var bins = []
    var groups = root.chromeBrowsers.concat(root.firefoxBrowsers)
    for (var i = 0; i < groups.length; i++)
      bins = bins.concat(groups[i].bins)
    return bins
  }

  // Same id grammar the native host and the workers enforce: an id can
  // never traverse a path or masquerade as a CLI flag.
  function validPluginId(s) {
    if (typeof s !== "string" && typeof s !== "number") return false
    var str = String(s)
    return /^[a-z0-9][a-z0-9.-]{0,127}$/.test(str) && str.indexOf("..") === -1
  }

  function openStore(url, bin) {
    // Commands arrive through the settings-cmd file, so re-validate before
    // launching anything: only https store pages, and only launcher names
    // from the browser tables (xdg-open when the family has no bin).
    var u = String(url || "")
    var b = String(bin || "")
    if (!/^https:\/\//.test(u)) return
    if (b !== "" && allowedBrowserBins().indexOf(b) === -1) return
    // The store page must open in its own family, so the browser found by
    // the probe is launched directly; xdg-open is only the fallback when
    // the family is not installed at all.
    var target = b !== "" ? [b, u] : ["xdg-open", u]
    Quickshell.execDetached(target)
  }

  // Batch update runs as a detached bash worker (bin/omarchy-plugin-update-worker,
  // the wizard's per-plugin update pattern): a git pull takes time, and
  // updating the manager itself reloads the shell and destroys this widget
  // mid-run. Specs ride in as argv as "id:expected_sha" (sha empty for
  // unverified): no shell interpolation of plugin ids. A verified spec pins
  // the update to the catalog's verificationCommit through the shared
  // updater (bin/omarchy-plugin-update apply): it re-fetches and
  // fast-forwards to exactly that commit, and fails closed if upstream
  // advanced past it after the poll, so confirming a "Verified plugin
  // update" can never load an unreviewed commit. Unverified specs (and
  // verified rows whose poll fetch had no sha) go through the plain CLI,
  // which loads the current branch tip under the user's explicit
  // unverified choice. The worker swallows the rescanPlugins each CLI call
  // fires and issues one real rescan after the whole batch, so the bar
  // reloads once.
  //
  // Worker spec format: "id:remote_sha". The sha is the
  // commit the poll fetched and matched against the catalog's
  // verificationCommit; the worker pins verified updates to it and ignores
  // it for unverified ones (entries never carry a sha the poll did not see).
  // Verified rows carry the pin the confirmation showed ("id:sha"). An
  // unverified update is an explicit opt-in that follows the live tip, so
  // its spec stays bare ("id:") and the worker takes the plain CLI update
  // path (SECURITY.md rule 7).
  function updateSpec(p) {
    return String(p.id) + ":" +
      (p.verified === true && p.remote ? String(p.remote) : "")
  }

  // Worker specs for a whole list (the batch button).
  function updateSpecs(list) {
    return (list || []).map(updateSpec)
  }

  // Uninstall runs as a detached bash worker (bin/omarchy-plugin-uninstall-worker):
  // the official CLI uninstall (omarchy plugin remove --yes) per plugin id,
  // with the CLI's own id validation, then one rescan so the bar drops
  // uninstalled icons. The CLI unloads an enabled plugin from the shell
  // itself; a symlinked plugin (dev clone) is only unlinked, never followed.
  // Detached like the update worker, so uninstalling this manager itself
  // still finishes and notifies after the shell reload destroys the widget.
  // Runs the detached uninstall worker for the given plugin ids (the
  // per-row uninstall buttons pass a single one, after confirmation).
  function startUninstall(ids) {
    ids = (ids || []).map(String).filter(function (s) { return s !== "" })
    if (ids.length === 0) return
    var argv = ["bash", root.pluginDir + "/bin/omarchy-plugin-uninstall-worker",
      ids.length === 1 ? ids[0] : ids.length + " plugins"]
    Quickshell.execDetached(argv.concat(ids))
    // Closing the popups is harmless: uninstalling this manager unloads the
    // widget, and the detached worker outlives that with its notification.
    root.settingsOpen = false
    root.close()
  }

  // Is this id a built-in (first-party) plugin in the installed-plugin rows?
  // Its Uninstall button is already hidden; this answers for the command
  // path, where a row the panel has not re-read yet must not start an
  // uninstall that the CLI can only refuse. Unknown ids answer false, so
  // the worker (and the CLI) still get to judge them.
  function rowIsFirstParty(id) {
    var rows = root.installedPlugins || []
    for (var i = 0; i < rows.length; i++) {
      if (rows[i] && String(rows[i].id) === String(id))
        return rows[i].firstParty === true
    }
    return false
  }

  // Runs the detached worker for the given specs: the batch button passes
  // every eligible spec, the per-row install buttons a single one.
  function startUpdate(specs) {
    specs = (specs || []).map(String)
    if (specs.length === 0) return
    var label = specs.length === 1
      ? String(specs[0]).split(":")[0] : specs.length + " plugins"
    var argv = ["bash", root.pluginDir + "/bin/omarchy-plugin-update-worker", label]
    Quickshell.execDetached(argv.concat(specs))
    // Closing the popups is harmless: the shell reloads when the manager
    // itself is among the updated plugins, and the detached worker
    // outlives that reload with its summary notification.
    root.settingsOpen = false
    root.close()
  }

  // ---- system settings panel (wizard overlay) ----------------------------
  // Snapshot the wizard renders: settings, check state, and the two update
  // lists (names/versions only: plain-text rendering on the wizard side
  // keeps remote strings inert). Published on open and while the panel is
  // open (FileView skips identical content, so the wizard repaints only on
  // real changes).
  function settingsSnapshotRows(list) {
    return (list || []).map(function (p) {
      return {
        id: String(p.id), name: String(p.name || p.id),
        from: String(p.installed || ""), to: String(p.latest || ""),
        // The exact commit this row was fetched at: the wizard's update
        // confirmation pins it (see applySettingsCmd "run_update"), so a
        // re-poll can never swap the commit behind an open confirmation.
        to_sha: String(p.remote || ""),
        verified: p.verified === true
      }
    })
  }

  // Full installed-plugin view for the settings panel's Manage tab: one row
  // per entry of `omarchy plugin list --json` (every installed plugin,
  // whether or not it is outdated), decorated with what the panel needs:
  // installed/latest version, updatable (present in the eligible update set
  // under the current verification setting), verified, bar-widget kind, the
  // bar section its icon currently sits in, its live enable state, and the
  // catalog detail (author, description, repository). Sorted by name so the panel
  // list is alphabetical. A failed or malformed read keeps the last good
  // list: same rule as the popup status read, a transient error must never
  // render as an empty plugin set.
  property var installedPlugins: []
  property bool pluginsListed: false
  // A list read requested while one is already running sets this instead of
  // being dropped: the in-flight read may have started before the request
  // (stale data), so a second read must follow once it lands.
  property bool pluginListRerun: false
  // Read generations: every read launch takes the next number, and the
  // in-flight read's number is remembered. A toggle CLI's exit records the
  // generation its truth-read must reach (any later start sees the changed
  // on-disk state): only a read launched AFTER the exit may retire the
  // pending-toggle row override. A read that STARTED before the exit but
  // LANDS after it carries pre-toggle truth, and retiring the override on
  // such a landing is what made the switch flash back before the truth
  // re-read landed (intended -> stale -> intended).
  property int pluginListGen: 0
  property int runningListGen: 0
  property int pendingToggleSettleGen: 0

  function refreshInstalledPlugins() {
    if (pluginListAllProc.running) {
      root.pluginListRerun = true
      return
    }
    root.startPluginListRead()
  }

  function startPluginListRead() {
    root.pluginListGen += 1
    root.runningListGen = root.pluginListGen
    pluginListAllProc.running = true
  }

  Process {
    id: pluginListAllProc
    command: ["omarchy", "plugin", "list", "--json"]
    stdout: StdioCollector {
      id: pluginListAllOut
      waitForEnd: true
    }
    onExited: function (exitCode) {
      if (exitCode !== 0) {
        if (root.pluginListRerun) {
          root.pluginListRerun = false
          root.startPluginListRead()
        }
        return
      }
      // The generation this landing read was launched under, for the
      // pending-toggle retirement test below.
      var landedGen = root.runningListGen
      var plugins = null
      try {
        var parsed = JSON.parse(String(pluginListAllOut.text || "[]"))
        if (Array.isArray(parsed)) plugins = parsed
      } catch (e) { plugins = null }
      if (plugins === null) {
        if (root.pluginListRerun) {
          root.pluginListRerun = false
          root.startPluginListRead()
        }
        return
      }
      // Update decoration comes from the live poll: eligibleUpdates decides
      // the Update buttons exactly like run_update re-derives them, and the
      // raw updateList supplies verified + the installed -> latest versions.
      var upd = root.updateList
      var all = ({})
      for (var u = 0; u < upd.length; u++)
        all[String(upd[u].id)] = upd[u]
      var eligible = ({})
      var el = root.eligibleUpdates()
      for (var k = 0; k < el.length; k++)
        eligible[String(el[k].id)] = true
      var rows = []
      for (var j = 0; j < plugins.length; j++) {
        var item = plugins[j]
        if (!item || !root.validPluginId(item.id)) continue
        var id = String(item.id)
        var up = all[id]
        var det = root.catalogDetails[id]
        // A toggle whose CLI has not landed yet (or whose truth-read has not
        // run yet) keeps its requested state in the published rows: the
        // panel repaints from this list every 400ms, and without the
        // override the switch would flash back to the pre-toggle truth
        // while the CLI + list re-read are still in flight.
        var pending = root.pendingToggle[id]
        var pendingHit = pending !== undefined
        var ver = (det && det.version) ? String(det.version) : (up ? String(up.installed || "") : String(item.version || ""))
        var stars = (det && det.stars !== undefined && det.stars !== null) ? Number(det.stars) : 0
        var hearts = (det && det.hearts !== undefined && det.hearts !== null) ? Number(det.hearts) : 0
        rows.push({
          id: id,
          name: String(item.name || id),
          installed: ver,
          version: ver,
          latest: up ? String(up.latest || "") : "",
          // Commit the candidate was fetched at (same pin as the update
          // lists above; empty when the poll saw no sha).
          to_sha: up ? String(up.remote || "") : "",
          verified: up ? up.verified === true : false,
          // updatable = actionable under the current verification setting
          // (what run_update acts on); updateAvailable = an update exists
          // at all, so the panel can badge/highlight even an unverified
          // row the opt-in toggle currently refuses to apply.
          updatable: eligible[id] === true,
          updateAvailable: up !== undefined,
          isBarWidget: Array.isArray(item.kinds) && item.kinds.indexOf("bar-widget") !== -1,
          // Built-in (first-party) plugins ship inside Omarchy itself: the
          // official CLI only ever uninstalls entries under
          // ~/.config/omarchy/plugins, so `omarchy plugin remove` refuses
          // them and they can only be disabled. The panel hides their
          // Uninstall button from this flag (same rule as the popup's
          // pluginInstalled gate).
          firstParty: item.firstParty === true,
          // The manifest kinds themselves (the CLI list carries them): the
          // panel decides which rows can be summoned (panel/overlay/menu
          // kinds get the Manage row's Open button, services never do).
          kinds: Array.isArray(item.kinds) ? item.kinds.map(String) : [],
          section: root.pluginSections[id] || "",
          // Live enable state (the Manage row's toggle reflects and drives
          // it) plus the catalog detail the row renders: author, one
          // description, https-or-nothing repository url.
          enabled: pendingHit ? pending.enable === true : item.enabled !== false,
          author: det && det.author ? String(det.author) : "",
          desc: det && det.description ? String(det.description) : "",
          description: det && det.description ? String(det.description) : "",
          repo: det && det.repo ? String(det.repo) : "",
          stars: stars,
          hearts: hearts,
          rankLabel: det && det.rankLabel ? String(det.rankLabel) : ""
        })
      }
      rows.sort(function (a, b) {
        var na = a.name.toLowerCase()
        var nb = b.name.toLowerCase()
        if (na !== nb) return na < nb ? -1 : 1
        return a.id < b.id ? -1 : (a.id > b.id ? 1 : 0)
      })
      root.installedPlugins = rows
      root.pluginsListed = true
      // A toggle's CLI already exited before this read RAN, so the list
      // carries the real enable state: the override that kept the switch
      // from flashing back retires from here on (a failed toggle reverts
      // to reality through the rows we just built). The generation test
      // is what makes that safe: a read that started before the CLI exit
      // can still land after it and carries pre-toggle truth, and
      // retiring on such a landing is the flash-back this replaces.
      if (root.pendingToggleSettled && landedGen >= root.pendingToggleSettleGen) {
        root.pendingToggle = ({})
        root.pendingToggleSettled = false
      }
      if (root.settingsOpen) root.publishSettingsSnapshot()
      // A re-read requested while this read was in flight (e.g. the toggle
      // CLI exited mid-read): run one more so post-CLI truth lands.
      if (root.pluginListRerun) {
        root.pluginListRerun = false
        root.startPluginListRead()
      }
    }
  }

  function settingsSnapshot() {
    return {
      managerVersion: String(root.managerVersion || ""),
      pollMinutes: Number(root.pollMinutes),
      pollValues: root.pollIntervalMinutes,
      pollLabels: root.pollIntervalLabels,
      allowUnverified: root.allowUnverified === true,
      notifyUpdates: root.notifyUpdates === true,
      lastCheckText: String(root.lastCheckText || "never"),
      updateChecking: root.updateChecking === true,
      updateCheckFailed: root.updateCheckFailed === true,
      settingsSaveFailed: root.settingsSaveFailed === true,
      verified: settingsSnapshotRows(root.verifiedUpdates()),
      unverified: settingsSnapshotRows(root.unverifiedUpdates()),
      chromeLabel: root.storeButtonLabel("Chrome Web Store", root.chromeLaunchLabel),
      firefoxLabel: root.storeButtonLabel("Firefox Add-ons", root.firefoxLaunchLabel),
      chromeUrl: root.chromeStoreUrl,
      firefoxUrl: root.firefoxStoreUrl,
      chromeBin: String(root.chromeLaunchBin || ""),
      firefoxBin: String(root.firefoxLaunchBin || ""),
      // Supported-browser highlight lines: built locally from hardcoded
      // family labels (installed ones wrapped in an accent span), so the
      // RichText never carries remote markup.
      chromeSupport: root.chromeSupportHtml,
      firefoxSupport: root.firefoxSupportHtml,
      // Manage tab data: the installed-plugin rows (see pluginListAllProc).
      plugins: root.installedPlugins,
      pluginsListed: root.pluginsListed === true
    }
  }

  // Publishing rides a Process (same pattern as the wizard's command
  // writer): FileView writes are unreliable in this environment (external
  // deletes desync its in-memory text, and non-atomic setText silently
  // no-ops), which showed up as the overlay never learning that a clicked
  // value landed. The snapshot rides in as a process argument — a stdin-
  // fed `cat > file` hangs because Quickshell never closes the stdin pipe,
  // so the process never finishes and every later publish is stuck behind
  // it — and `head -c` with a bound above the real byte count ends the
  // stream at printf's EOF. The flush chain serializes back-to-back
  // publishes.
  Process {
    id: settingsPayloadWriteProc
    command: ["sh", "-c",
      'umask 077 && mkdir -p "${1%/*}" && target="$1" && shift && tmp="${target}.tmp.$$" && { printf %s "$@" > "$tmp" && mv -f "$tmp" "$target"; } || { rm -f "$tmp"; exit 1; }',
      "sh", root.settingsPayloadPath]
    // Quickshell Process exit notification: overridable onExited handler
    // (onFinished: is not a signal; assigning it fails the component load).
    onExited: function (exitCode) {
      if (exitCode !== 0) {
        // Failed write: un-record the started text so the next scheduled
        // republish retries the identical payload; re-flushing straight
        // from here would busy-loop on a persistent failure.
        root.settingsPayloadStarted = "\u0000"
        return
      }
      root.flushSettingsPayload()
    }
  }
  property string settingsPayloadWriteText: ""
  property string settingsPayloadStarted: "\u0000"

  function flushSettingsPayload() {
    if (settingsPayloadWriteProc.running) return
    if (root.settingsPayloadWriteText === root.settingsPayloadStarted) return
    root.settingsPayloadStarted = root.settingsPayloadWriteText
    var text = root.settingsPayloadWriteText
    var cmd = [
      "sh", "-c",
      'umask 077 && mkdir -p "${1%/*}" && target="$1" && shift && tmp="${target}.tmp.$$" && { printf %s "$@" > "$tmp" && mv -f "$tmp" "$target"; } || { rm -f "$tmp"; exit 1; }',
      "sh", root.settingsPayloadPath
    ]
    // Chunk under Linux's 128 KiB MAX_ARG_STRLEN (32768 UTF-16 units <= 96 KiB UTF-8)
    // so large installed plugin lists never get truncated.
    var chunkSize = 32768
    if (text.length === 0) {
      cmd.push("")
    } else {
      for (var i = 0; i < text.length; i += chunkSize)
        cmd.push(text.slice(i, i + chunkSize))
    }
    settingsPayloadWriteProc.command = cmd
    settingsPayloadWriteProc.running = true
  }

  function publishSettingsSnapshot() {
    root.settingsPayloadWriteText = JSON.stringify(root.settingsSnapshot()) + "\n"
    root.flushSettingsPayload()
  }

  function summonSettingsWizard(extra) {
    var payload = {
      source: "bar", mode: "settings", snapshot: root.settingsSnapshot(),
      session: root.settingsSession
    }
    // Optional extras (the popup's placement shortcut): the wizard walks
    // straight from settings into that plugin's placement step.
    if (extra && typeof extra === "object") {
      for (var k in extra) payload[k] = extra[k]
    }
    var json = JSON.stringify(payload)
    var summoned = false
    if (root.bar && root.bar.shell && typeof root.bar.shell.summon === "function")
      summoned = root.bar.shell.summon(root.moduleName, json) === true
    if (!summoned)
      Quickshell.execDetached(["omarchy-shell", "-q", "shell", "summon", root.moduleName, json])
  }

  // Placement shortcut from the watch popup: same settings channel as a
  // right click (so returning from placement lands on the live settings
  // panel), but the summon payload tells the wizard to open the
  // placement step for the watched plugin immediately - the same
  // in-panel Position button the Manage tab's rows offer.
  function summonPlacementForWatch() {
    root.openSettingsChannel()
    var w = root.watchState
    root.summonSettingsWizard({
      stage: "placement",
      id: String(w ? (w.id || "") : ""),
      repo: String(w ? (w.repo || "") : ""),
      name: String(w ? (w.name || w.id || "") : ""),
      version: root.installedVersion,
      section: root.iconSection
    })
  }

  // Commands from the settings overlay: the file is an append log (one
  // JSON object per line, see the wizard's writeSettingsCmd). Every line
  // with an unseen seq is dispatched; commands carry the session id the
  // wizard received with its summon payload, and a command from any other
  // session (the log the bar's truncate removes lazily, a panel that
  // closed, a previous session's clicks) is ignored, so stale lines can
  // never replay settings writes. run_update re-derives the worker specs
  // from the live eligible list by id, so a stale panel can never update
  // a plugin the current poll no longer offers, and it refuses a row whose
  // pinned commit no longer matches the live candidate, so a re-poll can
  // never swap the commit behind an open confirmation.
  function dispatchSettingsCmd(raw) {
    var lines = String(raw || "").split("\n")
    var handled = false
    for (var i = 0; i < lines.length; i++) {
      var cmd = null
      try { cmd = JSON.parse(String(lines[i] || "")) } catch (e) { continue }
      if (!cmd || typeof cmd !== "object") continue
      var seq = String(cmd.seq || "")
      if (seq === "" || root.settingsSeenCmd[seq] === true) continue
      var session = String(cmd.session || "")
      // The overlay announces itself while it is open (on summon and with
      // every snapshot poll). The open flag can drift from the overlay's
      // real state (a re-summon after a shell reload, any summon that did
      // not route through toggleSettings), and while it is stale every
      // control in the panel is inert: the widget republishes the
      // pre-click snapshot and the overlay repaints back to it. The
      // announcement re-adopts the overlay's session and opens the widget
      // side, so the channel self-heals within a poll cycle.
      if (String(cmd.action || "") === "panel_open") {
        root.settingsSeenCmd[seq] = true
        if (session !== root.settingsSession) {
          root.settingsSession = session
          root.settingsOpen = true
          root.refreshInstalledPlugins()
          root.publishSettingsSnapshot()
        } else
          root.settingsOpen = true
        handled = true
        continue
      }
      if (!root.settingsOpen) continue
      if (session !== root.settingsSession) continue
      root.settingsSeenCmd[seq] = true
      root.applySettingsCmd(cmd)
      handled = true
    }
    if (handled) root.consumeSettingsCmd()
  }

  function applySettingsCmd(cmd) {
    var action = String(cmd.action || "")
    if (action === "closed") {
      // Strict session match: a "closed" carrying no (or an older) session
      // id predates this panel opening and must never close it.
      if (String(cmd.session || "") !== root.settingsSession) return
      root.settingsOpen = false
    } else if (action === "set_allow_unverified") {
      root.setAllowUnverified(cmd.on === true)
    } else if (action === "set_notify_updates") {
      root.setNotifyUpdates(cmd.on === true)
    } else if (action === "set_poll_interval") {
      root.setPollInterval(cmd.minutes)
    } else if (action === "refresh") {
      root.checkForUpdates()
    } else if (action === "open_store") {
      root.openStore(String(cmd.url || ""), String(cmd.bin || ""))
    } else if (action === "run_update") {
      // The wizard pins every confirmed row to the exact commit it showed
      // ("id:sha" from the snapshot it rendered). A candidate whose commit
      // moved while the confirmation was open is refused, never silently
      // swapped: the user confirmed one commit, so only that one may run
      // (the worker fast-forwards to exactly the sha it is given).
      var pinned = {}
      var ids = (cmd.specs || []).map(String).filter(function (s) {
        return s !== ""
      }).map(function (s) {
        var i = s.indexOf(":")
        var id = i === -1 ? s : s.slice(0, i)
        pinned[id] = i === -1 ? "" : s.slice(i + 1)
        return id
      })
      // Older command (ids only, no pin): same resolution, nothing to refuse.
      if (ids.length === 0) ids = (cmd.ids || []).map(String)
      var eligible = root.eligibleUpdates()
      var specsToRun = []
      var refused = []
      var moved = []
      var verificationChanged = []
      ids.forEach(function (pid) {
        var cur
        eligible.forEach(function (p) {
          if (String(p.id) === pid) cur = p
        })
        if (!cur) {
          refused.push(pid)
          return
        }
        var hasPinEntry = Object.prototype.hasOwnProperty.call(pinned, pid)
        if (hasPinEntry) {
          // A confirmed row's verification status must still match what the
          // user confirmed: if a verified commit lost verified status (even
          // with allowUnverified on) or an unverified row became verified,
          // require a fresh confirmation instead of silently switching paths.
          var wasVerified = pinned[pid] !== ""
          var isVerified = cur.verified === true
          if (wasVerified !== isVerified) {
            verificationChanged.push(pid)
            return
          }
        }
        // Verified rows arrive as "id:sha": the wizard pins the exact
        // commit it showed, so a candidate that moved while the
        // confirmation was open is refused. An empty pin is deliberate,
        // not a bypass — unverified rows opt in to the live tip, and the
        // legacy ids-only command has no entry in `pinned` at all.
        if (pinned[pid] && pinned[pid] !== String(cur.remote || "")) {
          moved.push(pid)
          return
        }
        // Preserve the confirmed SHA from the command rather than
        // regenerating from `cur`, so a pinned confirmation can never be
        // downgraded to an unpinned update.
        specsToRun.push(hasPinEntry ? (pid + ":" + pinned[pid]) : root.updateSpec(cur))
      })
      if (verificationChanged.length > 0)
        root.notify("Update not applied",
          verificationChanged.join(", ") + ": verification status changed"
          + " while that confirmation was open. Re-open the update list to"
          + " review and confirm the update.")
      if (moved.length > 0)
        root.notify("Update not applied",
          moved.join(", ") + ": upstream published a newer commit while"
          + " that confirmation was open. Re-open the update list to review"
          + " the new candidate before applying it.")
      // A row the verification opt-in currently refuses (an unverified
      // update with the setting off) can still reach the panel's lists and
      // its per-row Update button: say so instead of swallowing the click.
      if (refused.length > 0 && specsToRun.length === 0)
        root.notify("Update not applied",
          refused.join(", ") + ": unverified update, and "
          + "\"Update to unverified versions\" is off. Enable it in the "
          + "plugBrug settings tab to apply it.")
      if (specsToRun.length > 0) root.startUpdate(specsToRun)
    } else if (action === "run_uninstall") {
      // Re-check the id grammar before handing argv to the worker (the
      // worker validates again, and the CLI uninstall only ever acts on
      // plugins under ~/.config/omarchy/plugins, so a forged id can at
      // most name a missing one).
      var wanted = (cmd.ids || []).map(String).filter(function (s) {
        return root.validPluginId(s)
      })
      // Built-in (first-party) plugins cannot be uninstalled: they are part
      // of the Omarchy install and the CLI refuses them. Say so instead of
      // letting the worker run an action that cannot succeed, and still
      // uninstall the rest of the batch.
      var builtIn = wanted.filter(root.rowIsFirstParty)
      if (builtIn.length > 0)
        root.notify("Cannot uninstall built-in plugin",
          builtIn.join(", ") + " ships with Omarchy, so it cannot be"
          + " uninstalled. Turn it off with the switch on its row.")
      var rest = wanted.filter(function (s) { return !root.rowIsFirstParty(s) })
      if (rest.length > 0) root.startUninstall(rest)
    } else if (action === "move_icon") {
      // Manage-tab move: same validation and CLI chain as the popup's move
      // row; the panel stays open and the republished snapshot carries the
      // plugin's new section (shellFile.reload rebuilds pluginSections).
      root.movePluginIcon(String(cmd.id || ""), String(cmd.section || ""))
    } else if (action === "run_toggle") {
      // Manage-tab enable/disable: id grammar re-checked before the CLI
      // (same guard as the popup's toggle); the panel flipped the switch
      // optimistically, and the list re-read after the CLI lands the true
      // state, so a failed toggle reverts to reality.
      root.toggleInstalledPlugin(String(cmd.id || ""), cmd.enable === true,
        String(cmd.name || ""))
    } else if (action === "open_url") {
      // Manage-row repository and marketplace pages: only https targets
      // ever reach xdg-open (the repository urls are catalog rows that
      // passed an https filter, and the marketplace page is built here
      // from the id, url-encoded).
      var u = String(cmd.url || "")
      if (/^https:\/\//.test(u))
        Quickshell.execDetached(["xdg-open", u])
    } else if (action === "summon_plugin") {
      // Manage-row Open button: summon the plugin's own panel/overlay
      // through the shell CLI (the same argv pattern the shell's own
      // plugins use, e.g. background's image-picker summon). execDetached
      // keeps argv literal - no shell interpolation of the plugin id -
      // and the id is re-validated here before anything is launched. The
      // CLI inherits OMARCHY_PATH/WAYLAND_DISPLAY from the shell's own
      // environment.
      var pid = String(cmd.id || "")
      if (!root.validPluginId(pid)) return
      Quickshell.execDetached(["omarchy-shell", "shell", "summon", pid])
    }
  }

  // Truncate the command log (consumed after dispatch, and on open, so a
  // previous session's never-dispatched commands never replay). The rm
  // rides a Process: FileView.setText("") silently skips when its
  // in-memory text already matches, which in this environment (external
  // writes invisible) it nearly always does after the wizard's first
  // write, so the truncate would never land. The consume flag chains a
  // consume requested while a rm is still running.
  property bool settingsCmdConsumePending: false

  function consumeSettingsCmd() {
    // Flag only when a rm is already in flight: that flag's whole job is to
    // chain a consume that arrives mid-run, and setting it unconditionally
    // made every consume rerun the (idempotent) rm a second time.
    if (settingsCmdConsumeProc.running)
      root.settingsCmdConsumePending = true
    else
      settingsCmdConsumeProc.running = true
  }

  Process {
    id: settingsCmdConsumeProc
    command: ["sh", "-c", 'rm -f "$1"', "sh", root.settingsCmdPath]
    onExited: function (exitCode) {
      if (root.settingsCmdConsumePending) {
        root.settingsCmdConsumePending = false
        settingsCmdConsumeProc.running = true
      }
    }
  }

  // Command channel: neither FileView's file watch (no external-write
  // events in this environment) nor FileRead's promise (never settles
  // here) can deliver the commands, so the file is cat'ed by a Process
  // on a poll. The poll runs always: while the panel is open every 500ms,
  // and while the widget thinks it is closed at a slower cadence, so a
  // panel that opens without routing through toggleSettings (a re-summon
  // after a shell reload) is heard by its self-announcements and the
  // channel self-heals. Commands are deduped by seq, so re-reading the
  // same file is inert.
  Process {
    id: settingsCmdReadProc
    command: ["cat", root.settingsCmdPath]
    // StdioCollector.streamFinished is a promise-style signal that, like
    // FileRead, never settles in this environment, so it silently drops
    // every batch and the buttons look dead. The collected stdout is
    // readable on the StdioCollector itself, so dispatch on onExited,
    // which the consume (rm) process shows is delivered reliably.
    stdout: StdioCollector {
      id: settingsCmdReadOut
      waitForEnd: true
    }
    onExited: function (_code) {
      root.dispatchSettingsCmd(String(settingsCmdReadOut.text || ""))
    }
  }

  Timer {
    interval: root.settingsOpen ? 500 : 1800
    running: true
    repeat: true
    triggeredOnStart: true
    // Self-heal: assigning running = true is a no-op on a Process that is
    // still running, so one run that wedges (a cat killed by a config
    // reload mid-stream, stdout never reported finished) stops the loop
    // forever and every later command piles up in the file unconsumed,
    // which is what makes the settings buttons look dead. A healthy cat
    // of a small file finishes in milliseconds, so if it is still running
    // a full interval after it was started it is wedged: kill it, and the
    // next tick starts a fresh one.
    onTriggered: {
      if (settingsCmdReadProc.running)
        settingsCmdReadProc.signal(9)
      else
        settingsCmdReadProc.running = true
    }
  }

  // Republish while the settings panel is open: list, check-state, and
  // setting changes land in the overlay within 400ms (FileView writes
  // identical content as a no-op, so this is cheap when idle).
  Timer {
    interval: 400
    running: root.settingsOpen
    triggeredOnStart: false
    onTriggered: root.publishSettingsSnapshot()
  }

  // Installed plugin version, from the local plugin manifest (displayed in
  // the panel header next to the title).
  property string installedVersion: ""

  readonly property string pluginsDir: {
    var base = Quickshell.env("XDG_CONFIG_HOME") || ((Quickshell.env("HOME") || "/tmp") + "/.config")
    return base + "/omarchy/plugins"
  }
  readonly property string installedManifestPath: {
    var s = root.statusForId
    // statusForId is set from the shape-checked beacon id; belt: no traversal.
    return s && s.indexOf("..") === -1 ? root.pluginsDir + "/" + s + "/manifest.json" : ""
  }

  // Update-button gate: an entry for this plugin in the shared poll
  // (updateList) — the git-ancestry behind-set the badge, the settings
  // lists, and the extension all act on. The old gate compared catalog and
  // manifest version numbers, which disagrees with all of them whenever a
  // version number lags real commits (a fix shipped without a bump shows no
  // button although the badge counts the plugin, and vice versa: a bumped
  // version already fetched is "newer" on paper yet up to date on disk).
  // Only entries the verification setting allows qualify: verified-only
  // unless "Update to unverified versions" is on, exactly the badge count
  // and the batch button's set. A poll that has not run yet offers nothing
  // (offline never invents an update).
  readonly property bool hasUpdate: {
    if (!root.pluginInstalled) return false
    var s = root.statusForId
    var l = root.updateList
    if (s === "" || !Array.isArray(l)) return false
    for (var i = 0; i < l.length; i++) {
      var p = l[i]
      if (p && String(p.id) === s &&
          (root.allowUnverified || p.verified === true))
        return true
    }
    return false
  }

  // Version of the watched plugin: prefers local installed version, falls back
  // to catalog version, displayed in the panel header next to the title.
  readonly property string watchedVersion: {
    if (root.watchState && root.watchState.id === root.managerId && root.managerVersion)
      return String(root.managerVersion)
    if (root.installedVersion) return String(root.installedVersion)
    var e = root.catalogEntry
    if (e && e.version) return String(e.version)
    return ""
  }

  // Version displayed in the panel header next to the title:
  // when popupLive is true (watching a plugin page), uses the watched plugin's version;
  // when popupLive is false (no page open), displays the manager's own version.
  readonly property string headerVersion: {
    if (root.popupLive) return root.watchedVersion
    return String(root.managerVersion || "")
  }

  // Marketplace catalog entry for the watched plugin (display only: the
  // preview thumbnail, description, author, version). Fetched while the
  // popup is open, cached per plugin id. catalogLoading marks the fetch in
  // flight: the thumbnail box shows its 16:9 loading placeholder while true,
  // so the panel height is reserved and never jumps when the image lands.
  property var catalogEntry: null
  property string catalogForId: ""
  property bool catalogLoading: false

  readonly property string catalogThumb: {
    var e = root.catalogEntry
    var t = e ? String(e.previewThumbnail || "") : ""
    // Only same-site relative asset paths are ever loaded as images.
    return /^assets\/[A-Za-z0-9._\/-]+$/.test(t) ? t : ""
  }
  // Marketplace card proportion (same as plugins.omarchy.org: every card
  // thumb is a 16:9 box with object-fit: cover), not the entry's native
  // size: 320x720 portrait thumbnails must not tower over the popup.
  readonly property real catalogThumbRatio: 9 / 16
  // Native thumbnail proportion (h/w) from the catalog entry: the cover
  // crop needs it to size the image so a portrait thumb shows its TOP
  // (the box clips the overflow at the bottom) and a landscape thumb
  // stays vertically centered.
  readonly property real catalogThumbNative: {
    var e = root.catalogEntry
    var w = e ? Number(e.previewThumbnailWidth) || 0 : 0
    var h = e ? Number(e.previewThumbnailHeight) || 0 : 0
    return w > 0 && h > 0 ? h / w : root.catalogThumbRatio
  }
  readonly property string catalogBlurb: {
    var e = root.catalogEntry
    return e && e.id === root.catalogForId ? String(e.description || "") : ""
  }
  readonly property string catalogMeta: {
    var e = root.catalogEntry
    if (!e || e.id !== root.catalogForId) return ""
    var bits = []
    if (e.author) bits.push("by " + String(e.author))
    if (e.version) bits.push("v" + String(e.version))
    if (String(e.verificationStatus || "") === "verified") bits.push("verified")
    return bits.join("  \u00b7  ")
  }

  // Sections of the omarchy bar layout (one of Util.barSections) that hold
  // plugin icons: pluginSections maps plugin id -> section for every layout
  // entry, and iconSection is the watched plugin's entry in it, "" when
  // unknown. Bar layout entries carry the plugin id; omarchy bar move writes
  // the same file we read. The full map feeds the settings panel's Manage
  // tab (every installed plugin's current section, not just the watched one).
  property string iconSection: ""
  property var pluginSections: ({})
  // Set when a reload must be followed by a row rebuild (move-icon): the
  // rows read pluginSections, so the rebuild may only run once parseIcon-
  // Section has landed (FileView.reload is async).
  property bool sectionsRefreshPending: false
  function parseIconSection(raw) {
    var map = ({})
    // Scan every section the shell knows, not just the classic trio:
    // omarchy bar move can place icons in any of them.
    var order = (typeof Util !== "undefined" && Array.isArray(Util.barSections))
      ? Util.barSections : ["left", "centerBegin", "center", "centerEnd", "right", "tray"]
    try {
      var d = JSON.parse(raw)
      var lay = d && d.bar && d.bar.layout ? d.bar.layout : {}
      for (var i = 0; i < order.length; i++) {
        var arr = lay[order[i]]
        if (!Array.isArray(arr)) continue
        for (var j = 0; j < arr.length; j++) {
          if (!arr[j]) continue
          // Grammar-checked: built-in layout items carry non-plugin ids, and
          // a foreign id must never key the map (the panel looks plugins up
          // by validated ids only). First section wins if an id repeats.
          var pid = String(arr[j].id || "")
          if (root.validPluginId(pid) && map[pid] === undefined)
            map[pid] = order[i]
        }
      }
    } catch (e) {
      map = ({})
    }
    root.pluginSections = map
    var id = root.watchState ? String(root.watchState.id) : ""
    root.iconSection = id ? (map[id] || "") : ""
    // A move's rebuild waits for this map: refreshInstalledPlugins called
    // straight after shellFile.reload() would rebuild rows from the PRE-move
    // sections (the reload lands later). The 400ms snapshot republish then
    // carries the corrected rows to the open Manage tab.
    if (root.sectionsRefreshPending) {
      root.sectionsRefreshPending = false
      root.refreshInstalledPlugins()
    }
  }

  function applyWatch(raw, fileGone) {
    // Freeze the popup on the plugin captured at open time (see popupLive).
    // A popup that currently shows the placeholder is never frozen: filling
    // in content loses nothing, and the switched-to page's first beacon
    // renewal lands ~1s after the switch, while the popup is already open.
    if (root.opened && root.watchState !== null && !root.captureOnOpen) return
    var s = String(raw || "").trim()
    var obj = null
    if (s) {
      try { obj = JSON.parse(s) } catch (e) { obj = null }
    }
    // Shape-checked: the file is host-written, but a corrupt/foreign file
    // must never render as a plugin identity.
    var accepted = obj && typeof obj === "object"
      && /^[a-z0-9][a-z0-9.-]{0,127}$/.test(String(obj.id || ""))
      && String(obj.id || "").indexOf("..") === -1
      && /^https:\/\/github\.com\/[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+(\.git)?\/?$/.test(String(obj.repo || ""))
      && typeof obj.ts === "number" && isFinite(obj.ts)
    var newId = accepted ? String(obj.id) : ""
    var oldId = root.watchState ? String(root.watchState.id) : ""
    // A failed/partial read (the file is renamed-replaced while we reload,
    // which Qt's file watching reports as gone) is transient: keep the last
    // record and let ts staleness end it. A file that is really gone
    // (FileNotFound) is an intentional unwatch: the extension ended the
    // beacon (tab hidden, page closed), so the placeholder must show right
    // away, not survive 12s on the kept record.
    if (root.watchState !== null && !accepted && !fileGone) {
      if (root.opened) return // hiccup during an open capture: stay frozen, next poll retries
      root.nowMs = Date.now()
      return
    }
    root.captureOnOpen = false
    root.watchState = accepted ? obj : null
    root.nowMs = Date.now()
    // Status and catalog are per watched plugin: re-check them when the
    // beacon switches plugin, not on every 5s renewal.
    if (newId !== oldId) {
      root.statusChecked = false
      root.pluginInstalled = false
      root.pluginEnabled = false
      root.isBarWidget = false
      root.statusForId = ""
      root.installedVersion = ""
      root.catalogEntry = null
      root.catalogForId = ""
      root.iconSection = ""
      shellFile.reload()
      if (root.opened && newId !== "") {
        // The popup stayed open across a tab switch: re-read the new plugin.
        Qt.callLater(root.refreshStatus)
        Qt.callLater(root.refreshCatalog)
      }
    }
  }

  // Presence records: count the tabs with a fresh heartbeat. Shape-checked
  // (the file is host-written, a corrupt/foreign file must not light the
  // click path).
  function applyTabs(raw) {
    var count = 0
    var activePage = false
    var s = String(raw || "").trim()
    if (s) {
      var obj = null
      try { obj = JSON.parse(s) } catch (e) { obj = null }
      var tabs = obj && Array.isArray(obj.tabs) ? obj.tabs : []
      var nowSec = Date.now() / 1000
      for (var i = 0; i < tabs.length; ++i) {
        var t = tabs[i]
        if (t && typeof t === "object" && typeof t.key === "string" && t.key !== ""
          && typeof t.url === "string" && t.url.indexOf("https://plugins.omarchy.org/") === 0
          && Number(t.ts) > 0 && !isNaN(Number(t.ts))
          && (nowSec - Number(t.ts)) * 1000 < root.tabStaleMs
          && (Number(t.ts) - nowSec) * 1000 < root.tabStaleMs) {
          count++
          // The heartbeat flags the tab the user is looking at (active tab
          // of a focused window); on a plugin detail page that is the
          // left-click-opens-the-panel case.
          if (t.active === true
            && t.url.indexOf("https://plugins.omarchy.org/plugin.html") === 0)
            activePage = true
        }
      }
    }
    root.liveTabCount = count
    root.activePluginPage = activePage
  }

  // Ask the browser to raise the first live marketplace tab: write the
  // focus request; the next visit heartbeat from any tab answers it (the
  // host stamps consumedBy) and that tab focuses its window and selects
  // itself. This click never opens the dropdown.
  function requestFocusTab() {
    root.focusNonce += 1
    root.focusPending = true
    focusFile.setText(JSON.stringify({ ts: Date.now(), nonce: root.focusNonce, consumedBy: "" }))
    focusTimer.restart()
  }

  function clearFocusRequest() {
    focusTimer.stop()
    if (root.focusPending) {
      root.focusPending = false
      if (focusFile.text() !== "")
        focusFile.setText("") // atomicWrites: empty content removes the file
    }
  }

  function refreshStatus() {
    if (!root.opened || !root.watchState) return
    root.statusForId = String(root.watchState.id)
    listProc.running = true
  }

  // Marketplace metadata for the watched plugin (preview image, blurb).
  function refreshCatalog() {
    if (!root.opened || !root.watchState) return
    var id = String(root.watchState.id)
    if (root.catalogForId === id) return
    root.catalogForId = id
    root.catalogEntry = null
    root.catalogLoading = true
    catalogProc.running = true
  }

  function openMarketplace() {
    Quickshell.execDetached(["xdg-open", root.marketplaceUrl])
    root.close()
  }

  // Install / Uninstall / Update go through the wizard (the project's
  // consent gate: it re-validates catalog, repo manifest, and live state
  // before acting). Summon this plugin's own overlay with the beacon's
  // id/repo/name as a hint.
  function summonWizard(mode) {
    if (!root.watchState) return
    var w = root.watchState
    var payload = JSON.stringify({
      source: "bar", mode: mode,
      id: String(w.id), repo: String(w.repo), name: String(w.name || w.id)
    })
    var summoned = false
    if (root.bar && root.bar.shell && typeof root.bar.shell.summon === "function")
      summoned = root.bar.shell.summon(root.moduleName, payload) === true
    if (!summoned)
      Quickshell.execDetached(["omarchy-shell", "-q", "shell", "summon", root.moduleName, payload])
    root.close()
  }

  // Bar-section placement is layout config, not an install: no wizard gate,
  // the official CLI command runs directly.
  // Bar sections accepted by the move chain (the settings panel's Manage
  // tab placement step and the move_icon command): the shell's own section
  // list (Util.barSections). omarchy bar move accepts each.
  readonly property var barMoveSections: {
    return (typeof Util !== "undefined" && Array.isArray(Util.barSections))
      ? Util.barSections
      : ["left", "centerBegin", "center", "centerEnd", "right", "tray"]
  }
  function sectionLabel(section) {
    if (section === "left") return "Left"
    if (section === "centerBegin") return "Center begin"
    if (section === "center") return "Center"
    if (section === "centerEnd") return "Center end"
    if (section === "right") return "Right"
    if (section === "tray") return "Tray"
    return String(section)
  }

  // Moves one plugin's bar icon: the watch popup passes the beacon's id,
  // the settings panel's Manage tab passes any installed plugin's id through
  // the move_icon command. The id grammar is re-validated here (command
  // input, like every other settings-cmd handler), and the section must be
  // one the shell's own move CLI accepts.
  property string moveNotifyName: ""
  function movePluginIcon(id, section) {
    if (!root.validPluginId(id)) return
    if (root.barMoveSections.indexOf(section) === -1) return
    root.moveSection = section
    // Notification name: the installed list's label for the id, falling
    // back to the watched plugin's beacon name, then the id itself.
    var name = ""
    var list = root.installedPlugins
    var enabledRow = false
    for (var i = 0; i < list.length; i++) {
      if (list[i] && String(list[i].id) === String(id)) {
        name = String(list[i].name || "")
        enabledRow = list[i].enabled === true
        break
      }
    }
    if (name === "" && root.watchState && String(root.watchState.id) === String(id))
      name = root.watchedName()
    root.moveNotifyName = name !== "" ? name : String(id)
    moveProc.command = [
      "bash", "-c",
      // The enable fallback only re-places an icon for a plugin that is
      // already enabled: a failed move/put must never silently ENABLE a
      // disabled plugin (SECURITY rule: placement is layout, not consent
      // to activate). "$3" is the pre-resolved enabled flag.
      'omarchy bar move "$1" --section "$2" 2>/dev/null || omarchy bar put "$1" --section "$2" 2>/dev/null || { [ "$3" = 1 ] && omarchy plugin enable "$1" --section "$2"; }',
      "bpm-move",
      String(id),
      String(section),
      enabledRow ? "1" : "0"
    ]
    moveProc.running = true
  }

  // Enable / Disable is plugin state, not an install: the browser page's own
  // buttons route through the host, which validates the toggle against live
  // state and the catalog and then summons the wizard - the host never runs
  // a mutating CLI command itself. This popup's toggle is different: the
  // click here is the desktop-side request, so it runs the official CLI
  // straight away. The popup stays open and the status row refreshes.
  function setEnabledForWatch(activate) {
    if (!root.watchState || !/^[a-z0-9][a-z0-9.-]{0,127}$/.test(root.watchState.id || "")) return
    enabledProc.command = [
      // No "--" terminator: `omarchy plugin enable|disable` takes a plain
      // positional id (the grammar guard above already pins the argv), and
      // a literal "--" is taken AS the plugin name - the toggle then
      // "succeeds" against a plugin called -- and the real plugin keeps
      // its state, which is what made switches snap back.
      "omarchy", "plugin", activate ? "enable" : "disable", String(root.watchState.id)
    ]
    enabledProc.running = true
  }

  // Enable / disable for the settings panel's Manage rows: the identical
  // official-CLI chain as the popup's toggle (grammar guard, plain
  // positional id), one at a time. The row's name rides the command for the
  // wording (watchedName() would name the wrong plugin here). When the CLI
  // exits, the installed list re-reads and the panel republishes, so the
  // row's optimistic flip resolves to the real state either way.
  // Copy an id-keyed pending map with one key set/overridden. Assigning the
  // new object is what notifies the row bindings that read these maps;
  // mutating the old one in place would not trigger any binding.
  function withPending(map, id, value) {
    var copy = ({})
    for (var k in map) copy[k] = map[k]
    copy[String(id)] = value
    return copy
  }

  function startSettingsToggle(info) {
    root.pendingToggle = root.withPending(root.pendingToggle, info.id,
      { enable: info.enable === true })
    root.pendingToggleSettled = false
    settingsToggleInfo = info
    settingsToggleProc.command = ["omarchy", "plugin",
      info.enable ? "enable" : "disable", info.id]
    settingsToggleProc.running = true
  }

  function toggleInstalledPlugin(id, enable, name) {
    if (!root.validPluginId(id)) return
    var info = {
      id: String(id),
      enable: enable === true,
      name: name !== "" ? String(name) : String(id)
    }
    if (settingsToggleProc.running) {
      var q = root.settingsToggleQueue.slice()
      var replaced = false
      for (var i = 0; i < q.length; i++) {
        if (q[i].id === info.id) {
          q[i] = info
          replaced = true
          break
        }
      }
      if (!replaced) q.push(info)
      root.settingsToggleQueue = q
      root.pendingToggle = root.withPending(root.pendingToggle, info.id,
        { enable: info.enable === true })
      root.pendingToggleSettled = false
      return
    }
    // The panel repaints from published rows every 400ms, long before the
    // CLI + list re-read land: hold the requested state in the rows until
    // a post-CLI read reports the truth (see installedPlugins rows).
    root.startSettingsToggle(info)
  }

  property var settingsToggleQueue: []
  property var settingsToggleInfo: ({})
  // In-flight panel enable/disable: id -> {enable} for every click whose
  // CLI has not been truth-read yet (one runs, further clicks queue; a
  // single slot made a second queued click drop the FIRST row's override,
  // flashing its switch back mid-flight), and the flag that the CLI
  // exited (the next list read is the truth and retires the overrides).
  property var pendingToggle: ({})
  property bool pendingToggleSettled: false

  Process {
    id: settingsToggleProc
    stdout: StdioCollector {
      id: settingsToggleOut
      waitForEnd: true
    }
    stderr: StdioCollector {
      id: settingsToggleErr
      waitForEnd: true
    }
    onExited: function (exitCode) {
      var info = root.settingsToggleInfo
      var base = info.enable === true ? "enable" : "disable"
      if (exitCode === 0) {
        root.notify("Plugin " + base + "d", info.name + " " + base + "d.")
      } else {
        var out = (String(settingsToggleOut.text || "")
          + "\n" + String(settingsToggleErr.text || "")).trim()
        root.notify("Plugin " + base + " failed",
          info.name + ": omarchy plugin " + base + " exited with code "
          + exitCode + (out ? ": " + out : ""))
      }
      if (root.settingsToggleQueue.length > 0) {
        var q = root.settingsToggleQueue.slice()
        var next = q.shift()
        root.settingsToggleQueue = q
        root.startSettingsToggle(next)
        return
      }
      // The truth for the panel (republished through the list re-read) and
      // the popup, if this plugin happens to be the watched one. The CLI
      // has already changed the on-disk state, so the NEXT read to start
      // lands the real enable flag - and only such a read may retire the
      // row override (a read that started before this exit may still land
      // after it with pre-toggle truth: see the list-read generations).
      root.pendingToggleSettleGen = root.pluginListGen + 1
      root.pendingToggleSettled = true
      root.refreshInstalledPlugins()
      if (root.watchState && String(root.watchState.id) === String(info.id)) {
        root.statusChecked = false
        Qt.callLater(root.refreshStatus)
      }
    }
  }

  function notify(title, body) {
    var cmd = Quickshell.env("OMARCHY_PATH")
      ? Quickshell.env("OMARCHY_PATH") + "/bin/omarchy-notification-send"
      : "omarchy-notification-send"
    Quickshell.execDetached([
      cmd,
      "--app-name", "omarchy-browser-plugin-manager",
      "--expire-time", "8000",
      String(title || ""),
      String(body || "")
    ])
  }

  function watchedName() {
    if (!root.watchState) return ""
    return String(root.watchState.name || root.watchState.id).replace(/[\x00-\x1f\x7f]/g, "")
  }

  // The host rewrites the beacon atomically (temp file + rename), which
  // drops Qt's inode-based file watch after the first change. So the beacon
  // is polled on the staleness timer below instead of watched: a 2s reload
  // of a tiny file is cheap and never goes stale.
  FileView {
    id: watchFile
    path: root.watchPath
    printErrors: false
    onLoaded: root.applyWatch(text())
    onLoadFailed: function (error) {
      // FileNotFound means the host deliberately removed the record
      // (unwatch); any other failure is a transient read hiccup.
      root.applyWatch("", error === FileViewError.FileNotFound)
    }
  }

  // Presence records (visited marketplace tabs). Like the beacon, the host
  // rewrites atomically, so this is polled on the 2s timer, not watched.
  FileView {
    id: tabFile
    path: root.tabsPath
    printErrors: false
    onLoaded: root.applyTabs(text())
    onLoadFailed: function (_error) {
      root.applyTabs("")
    }
  }

  // Focus jump request round-trip: we write it, the host stamps consumedBy
  // when a visiting tab answers, and our polls see that and remove the
  // file. The host removes an unanswered request as stale (FileNotFound
  // here), which also ends the request locally.
  FileView {
    id: focusFile
    path: root.focusPath
    printErrors: false
    atomicWrites: true
    onLoaded: {
      if (!root.focusPending) return
      var obj = null
      try { obj = JSON.parse(String(text() || "{}")) } catch (e) { obj = null }
      if (obj && typeof obj === "object" && String(obj.consumedBy || "") !== "")
        root.clearFocusRequest()
    }
    onLoadFailed: function (error) {
      if (root.focusPending && error === FileViewError.FileNotFound)
        root.clearFocusRequest()
    }
  }

  // Extension presence: the host stamps per-family "seen" timestamps as
  // the extension reports itself (seen frame) or visits a marketplace
  // page (visit frame, which covers extensions predating the seen
  // frame); uninstalling the plugin clears the stamps so a reinstall
  // re-offers the extension. The dismiss marker is one-way: written when
  // the gated dialog is declined, and it makes toggleLeft stop gating.
  FileView {
    id: extensionSeenFile
    path: root.extensionSeenPath
    printErrors: false
    onLoaded: root.applyExtensionSeen(text())
    onLoadFailed: function (_error) { root.applyExtensionSeen("") }
  }
  FileView {
    id: extensionDismissFile
    path: root.extensionDismissPath
    printErrors: false
    onLoaded: root.extensionPromptDismissed = String(text() || "").trim() !== ""
    onLoadFailed: function (_error) { root.extensionPromptDismissed = false }
  }

  // Default browser lookup for extensionPromptReason. xdg-settings can
  // answer with Omarchy's "omarchy-browser.desktop" launcher wrapper,
  // which names no browser family, so that value (or an empty one) is
  // resolved through omarchy-cmd-default-browser - the same reader the
  // launcher itself uses; xdg-mime stays as last fallback.
  Process {
    id: defaultBrowserProc
    command: ["bash", "-c",
      "b=$(xdg-settings get default-web-browser 2>/dev/null || true);"
      + " if [ -z \"$b\" ] || [ \"$b\" = omarchy-browser.desktop ]"
      + " && [ -x \"${OMARCHY_PATH:-/usr/share/omarchy}/bin/omarchy-cmd-default-browser\" ]; then"
      + " d=$(\"${OMARCHY_PATH:-/usr/share/omarchy}/bin/omarchy-cmd-default-browser\" 2>/dev/null || true);"
      + " [ -n \"$d\" ] && b=$d; fi;"
      + " [ -n \"$b\" ] || b=$(xdg-mime query default x-scheme-handler/https 2>/dev/null || true);"
      + " printf %s \"$b\""]
    stdout: StdioCollector {
      id: defaultBrowserProcOut
      waitForEnd: true
    }
    onExited: function (exitCode) {
      root.defaultBrowserId = exitCode === 0
        ? String(defaultBrowserProcOut.text || "").trim() : ""
    }
  }

  // Local manifest of the watched plugin (installed version shown in the
  // panel header). Path follows statusForId, so it reloads per plugin.
  FileView {
    id: manifestFile
    path: root.installedManifestPath
    printErrors: false
    onLoaded: {
      try {
        var m = JSON.parse(text())
        root.installedVersion = String(m.version || "")
      } catch (e) {
        root.installedVersion = ""
      }
    }
    onLoadFailed: root.installedVersion = ""
  }

  // Bar layout config: which section (left/center/right) the watched
  // plugin's icon currently sits in. Read when the popup opens and after a
  // move, so the move buttons can disable the active section.
  FileView {
    id: shellFile
    path: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") || "/tmp") + "/.config")
      + "/omarchy/shell.json"
    printErrors: false
    onLoaded: root.parseIconSection(text())
    onLoadFailed: root.iconSection = ""
  }

  // Persisted settings file. Atomic writes, no watching (we are the only
  // writer): a change signal right after our own setText would reload and
  // feed the write cycle. A failed write is surfaced in the settings panel
  // (settingsSaveFailed) and retried by the next user action; the save-wait
  // timer below releases the saving flag if no signal ever arrives.
  FileView {
    id: settingsFile
    path: root.settingsPath
    atomicWrites: true
    printErrors: false
    onLoaded: root.applySettings(text())
    onLoadFailed: root.applySettings("")
    onSaved: {
      root.settingsSaving = false
      root.settingsSaveFailed = false
    }
    onSaveFailed: {
      root.settingsSaving = false
      root.settingsSaveFailed = true
    }
  }

  Timer {
    interval: 3000
    running: root.settingsSaving
    onTriggered: {
      // Release the saving flag so the next user action can retry the write.
      root.settingsSaving = false
      root.settingsSaveFailed = true
    }
  }

  // This plugin's own manifest: the settings header shows the manager
  // version in the same pill the plugin popup uses for the watched plugin.
  readonly property string pluginDir: {
    var u = String(Qt.resolvedUrl("."))
    return u.startsWith("file://") ? decodeURIComponent(u.slice(7)).replace(/\/$/, "") : u.replace(/\/$/, "")
  }
  property string managerVersion: ""
  FileView {
    id: managerManifestFile
    path: root.pluginDir + "/manifest.json"
    printErrors: false
    onLoaded: {
      try {
        var m = JSON.parse(text())
        root.managerVersion = String(m && m.version ? m.version : "")
      } catch (e) {
        root.managerVersion = ""
      }
    }
    onLoadFailed: root.managerVersion = ""
  }

  // Update poll: detection lives in the shared detector (bin/omarchy-plugin-update
  // check — the same implementation behind the native host's update cache),
  // so the badge, the wizard, and the extension agree on the exact same
  // set: an installed user plugin is outdated when its git HEAD is a strict
  // ancestor of origin's freshly fetched HEAD (version numbers in
  // manifest/catalog can lag behind real commits, e.g. a fix shipped
  // without a version bump). Dev symlinks, non-git dirs, detached HEADs,
  // and dirty working trees are skipped (omaplug shows those as
  // LOCAL_CHANGES, never as an UPDATE), a failed fetch counts as "not an
  // update" (offline never invents one). The detector emits the behind set
  // as JSON ({ok, plugins: [{id, name, installed, latest, remote,
  // verified}]}); the catalog (15 MB, far over the kernel's per-arg limit)
  // rides in on its stdin and only decorates entries with the latest
  // version and the verified flag. Verification is pinned to the catalog's
  // verificationCommit: an entry is verified only when the fetched remote
  // tip IS that exact commit — if upstream advanced after the catalog
  // observation, the new tip was never reviewed and the update is demoted
  // to unverified. Each entry's remote (the fetched tip sha) is the commit
  // a verified update pins to in the worker (apply re-verifies it).
  Process {
    id: updateCheckProc
    command: ["bash", root.pluginDir + "/bin/omarchy-plugin-update", "check"]
    stdout: StdioCollector {
      id: updateCheckOut
      waitForEnd: true
    }
    onExited: function (exitCode) {
      if (exitCode === 0) {
        var res = null
        try { res = JSON.parse(String(updateCheckOut.text || "")) } catch (e) { res = null }
        root.applyCheckResult(res)
      } else if (root.updateChecking) {
        root.updateChecking = false
        root.updateCheckFailed = true
        root.publishSettingsSnapshot()
      }
    }
  }

  // Self-heal: a check script hanging (curl or git stalling past its timeout)
  // must not keep updateChecking permanently stuck true.
  Timer {
    interval: 45000
    running: root.updateChecking
    onTriggered: {
      if (root.updateChecking) {
        root.updateChecking = false
        root.updateCheckFailed = true
        if (updateCheckProc.running) updateCheckProc.signal(9)
        root.publishSettingsSnapshot()
      }
    }
  }

  // Browser install probe: every supported browser's launcher names are
  // checked on PATH, one "family key bin" line per browser, feeding the
  // accent highlighting in the panel's browser lists and the store
  // buttons' launch targets.
  Process {
    id: browserCheckProc
    command: ["bash", "-c", root.browserProbeScript()]
    stdout: StdioCollector {
      id: browserCheckOut
      waitForEnd: true
    }
    onExited: function (_code) {
      root.applyProbeOutput(String(browserCheckOut.text || ""))
    }
  }

  // Browser installs and the default browser can change at any time (a
  // browser installed after shell start, the default switched in the
  // system settings). The left-click extension gate reads both, so they
  // are re-probed periodically instead of running on boot-time data
  // until the next shell restart.
  Timer {
    id: browserRefreshTimer
    interval: 60000
    repeat: true
    running: true
    onTriggered: {
      browserCheckProc.running = true
      defaultBrowserProc.running = true
    }
  }

  // The update poll: fires at boot and on the chosen interval. The interval
  // binding makes an interval change take effect on the next run.
  Timer {
    interval: root.pollMinutes * 60000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.checkForUpdates()
  }

  Component.onCompleted: {
    // The beacon host creates the state dir lazily; the settings file needs
    // it at widget start (its write goes through a shell, mkdir first).
    // umask 077: the dir holds presence/updates state, owner-only from the
    // moment it exists, whatever the shell's umask is.
    Quickshell.execDetached(["sh", "-c", 'umask 077 && mkdir -p "$1"', "sh", root.stateDir])
    managerManifestFile.reload()
    settingsFile.reload()
    browserCheckProc.running = true
    defaultBrowserProc.running = true
    extensionSeenFile.reload()
    extensionDismissFile.reload()
    Qt.callLater(root.checkForUpdates)
  }

  // Re-evaluates beaconLive as the 5s beacon renews and time passes, so
  // the icon lights within seconds of a tab opening and dims when it dies.
  Timer {
    interval: 2000
    repeat: true
    running: true
    onTriggered: {
      root.nowMs = Date.now()
      watchFile.reload()
      tabFile.reload()
      if (root.focusPending) focusFile.reload()
      // Extension gating state: picked up within a couple of seconds of
      // the extension (re)installing or the dialog being declined.
      extensionSeenFile.reload()
      extensionDismissFile.reload()
    }
  }

  // Backstop for a focus request nobody answers (all tabs just closed):
  // forget it so the next click behaves normally again. The host drops the
  // file itself as stale around the same time.
  Timer {
    id: focusTimer
    interval: root.focusRequestTimeoutMs
    onTriggered: root.clearFocusRequest()
  }

  onOpenedChanged: {
    if (root.opened) {
      // The two popups are mutually exclusive (also enforced in the toggle
      // handlers); this covers the panel controller's own open paths.
      root.settingsOpen = false
      root.nowMs = Date.now()
      // Capture the current beacon record for this opening (the async
      // reload lands while opened is already true; applyWatch honors this
      // flag exactly once so the capture is not frozen away).
      root.captureOnOpen = true
      managerManifestFile.reload()
      watchFile.reload()
      shellFile.reload()
      Qt.callLater(root.refreshStatus)
      Qt.callLater(root.refreshCatalog)
    }
  }

  // Local plugin list, read like the host's status: the dropdown shows and
  // enables buttons from live state, never from the page.
  Process {
    id: listProc
    command: ["omarchy", "plugin", "list", "--json"]
    stdout: StdioCollector {
      id: listProcOut
      waitForEnd: true
    }
    onExited: function (exitCode) {
      if (exitCode !== 0) {
        root.statusChecked = false
        return
      }
      var entry = null
      var parsed = false
      try {
        var plugins = JSON.parse(String(listProcOut.text || "[]"))
        if (Array.isArray(plugins)) {
          parsed = true
          entry = plugins.filter(function (item) {
            return item && String(item.id) === root.statusForId
          })[0] || null
        }
      } catch (e) {
        parsed = false
      }
      // A malformed read must never render as "not installed": leave the
      // buttons unconfirmed (and re-read on the next open) instead.
      if (parsed) {
        root.pluginInstalled = !!entry && entry.firstParty !== true
        root.pluginEnabled = !!entry && entry.enabled === true
        root.isBarWidget = !!entry && Array.isArray(entry.kinds) && entry.kinds.indexOf("bar-widget") !== -1
        root.statusChecked = true
      }
    }
  }

  // Marketplace catalog, same fetch the wizard validates against; used here
  // for display only (preview thumbnail, description, author, version).
  Process {
    id: catalogProc
    command: ["curl", "-fsSL", "--compressed", "--proto", "=https", "--max-time", "15", "--max-filesize", "67108864", "--", "https://plugins.omarchy.org/catalog.json"]
    stdout: StdioCollector {
      id: catalogProcOut
      waitForEnd: true
    }
    onExited: function (exitCode) {
      if (exitCode !== 0) {
        root.catalogEntry = null
        root.catalogLoading = false
        return
      }
      var entry = null
      try {
        var catalog = JSON.parse(String(catalogProcOut.text || "{}"))
        // The catalog root is an object ({generatedAt, plugins: [...]});
        // a bare top-level array is accepted too, like the wizard.
        var items = Array.isArray(catalog) ? catalog
          : (catalog && Array.isArray(catalog.plugins) ? catalog.plugins : [])
        entry = items.filter(function (item) {
          return item && String(item.id) === root.catalogForId
        })[0] || null
      } catch (e) {
        entry = null
      }
      root.catalogEntry = entry
      if (entry && (String(entry.kind || "").indexOf("Bar widget") !== -1 || entry.category === "Bar widgets" || entry.category === "Widgets")) {
        root.isBarWidget = true
      }
      root.catalogLoading = false
    }
  }

  Process {
    id: moveProc
    stdout: StdioCollector {
      id: moveProcOut
      waitForEnd: true
    }
    stderr: StdioCollector {
      id: moveProcErr
      waitForEnd: true
    }
    onExited: function (exitCode) {
      var name = root.moveNotifyName !== "" ? root.moveNotifyName : root.watchedName()
      var out = (String(moveProcOut.text || "") + "\n" + String(moveProcErr.text || "")).trim()
      shellFile.reload() // reflect the new section in the move buttons
      // Rebuild the Manage-tab rows from the RELOADED section map (the
      // wizard's local patch is overwritten by the next snapshot republish,
      // so the truth must land in installedPlugins; on a failed move this
      // restores the old section the same way). refreshInstalledPlugins()
      // must not run here: the reload is async and the rows would capture
      // the pre-move sections — parseIconSection consumes this flag.
      root.sectionsRefreshPending = true
      if (exitCode === 0) {
        root.notify("Bar icon moved", name + "'s icon now sits in the " + root.sectionLabel(root.moveSection) + " section.")
      } else {
        root.notify("Bar icon move failed",
                    name + ": could not move icon to " + root.sectionLabel(root.moveSection)
                    + (out ? ": " + out : ""))
      }
    }
  }

  Process {
    id: enabledProc
    stdout: StdioCollector {
      id: enabledProcOut
      waitForEnd: true
    }
    stderr: StdioCollector {
      id: enabledProcErr
      waitForEnd: true
    }
    onExited: function (exitCode) {
      var name = root.watchedName()
      var verb = String(enabledProc.command[2] || "")
      var out = (String(enabledProcOut.text || "") + "\n" + String(enabledProcErr.text || "")).trim()
      if (exitCode === 0) {
        root.notify("Plugin " + verb + "d", name + " " + verb + "d.")
      } else {
        root.notify("Plugin " + verb + " failed",
                    name + ": omarchy plugin " + verb + " exited with code " + exitCode
                    + (out ? ": " + out : ""))
      }
      // Re-read the live state so the popup's buttons follow the change.
      root.statusChecked = false
      Qt.callLater(root.refreshStatus)
    }
  }

  // Extensions glyph (Nerd Font "cod-extensions", U+EAE6): the puzzle
  // piece, universal browser-extension symbol. BarIconButton draws it at
  // the bar's optical canvas size with its default colors: dim normally,
  // active (accent) color while a beacon is live ("lit up").
  // NOTE: write the glyph as a literal character: QML \u escapes consume
  // exactly 4 hex digits, so \uXXXXX would draw U+XXXX plus a stray digit.
  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: ""
    active: root.beaconLive
    // The inherited default is the bar's urgent (red) role; this widget's
    // "lit up" state is an accent highlight, matching the accent update pill
    // and the panel's accent styling, so follow the theme accent.
    activeColor: Commons.Color.accent
    // Static hint pointing at the settings entry points (right click on the
    // icon, or the Settings button in the left-click popup). Update counts
    // stay visible through the accent badge above.
    tooltipText: "PlugBrug (right click for settings)"

    onPressed: function (code) {
      // Left: with a live marketplace tab, jump the browser to it (focus
      // the window, select the tab) and do NOT open the dropdown — except
      // when the tab the user is looking at already is a plugin page: the
      // plugin is on screen, so the click shows the plugin popup. Without
      // a live tab, the plugin popup. Right: the settings panel (mutually
      // exclusive, both route through the toggle helpers).
      if (code === Qt.LeftButton) {
        if (root.liveTabCount > 0 && !root.activePluginPage) {
          root.requestFocusTab()
          return
        }
        root.toggleLeft()
      } else if (code === Qt.RightButton) root.toggleSettings()
    }

    // Update counter badge: pixel-identical to omaplug's pending-update
    // indicator — accent pill anchored to the icon's top-right corner with a
    // bar-background border, bold caption*0.85 text in the theme background
    // tone (dark on the light accent; flips with the theme), "9+" cap,
    // hidden at 0. It counts the updates the verification setting actually
    // allows to apply (eligibleCount) in the accent tone; when outdated
    // plugins exist but the verified-only setting holds every one of them
    // back, the pill stays visible in the muted tone showing the held-back
    // count, so the number does not silently disappear (ARCHITECTURE.md).
    Rectangle {
      id: updateBadge
      visible: root.updateCount > 0
      anchors.top: parent.top
      anchors.right: parent.right
      z: 10
      readonly property int shown: root.eligibleCount > 0 ? root.eligibleCount : root.updateCount
      readonly property string countText: updateBadge.shown > 9 ? "9+" : String(updateBadge.shown)
      implicitWidth: Math.max(Style.space(14), updateBadgeText.implicitWidth + Style.space(6))
      implicitHeight: Style.space(14)
      radius: height / 2
      color: root.eligibleCount > 0 ? Commons.Color.accent : Commons.Color.muted
      border.width: 1
      border.color: root.bar ? root.bar.background : "transparent"

      Text {
        id: updateBadgeText
        anchors.centerIn: parent
        text: updateBadge.countText
        color: Commons.Color.background
        font.family: root.bar ? root.bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.caption * 0.85
        font.bold: true
      }
    }
  }

  // Resolve the slot footprint from this root's own vertical/barSize
  // mirrors (above), the same formula qs.Ui's WidgetButton uses for its
  // fixed -1 sentinels: the slot spans the full bar thickness on the
  // axis across the bar.
  implicitWidth: root.vertical ? root.barSize : button.implicitWidth
  implicitHeight: root.vertical ? button.implicitHeight : root.barSize

  component BWButton: BorderSurface {
    id: bwButton
    property string label: ""
    property string tooltipText: ""
    property bool primary: false
    property bool danger: false
    property bool spin: false
    readonly property color tone: danger
      ? (root.bar ? root.bar.urgent : Commons.Color.urgent)
      : Commons.Color.accent
    readonly property bool hot: bwMouse.containsMouse
    signal clickedBw

    // Implicit sizing, not explicit width/height: the popup's instances sit
    // in a GridLayout with Layout.fillWidth, and explicit size bindings fight
    // the layout's negotiation (PiButton in Wizard.qml does the same).
    implicitWidth: bwLabel.implicitWidth + Style.space(28)
    implicitHeight: Style.space(30)
    radius: Style.cornerRadius
    color: !enabled ? "transparent"
      : primary || danger
        ? (hot ? Util.alpha(tone, 0.2) : Util.alpha(tone, 0.12))
        : (hot ? Util.alpha(Commons.Color.foreground, 0.12) : Util.alpha(Commons.Color.foreground, 0.05))
    borderSpec: Border.flat(enabled
      ? (primary || danger ? tone : Util.alpha(Commons.Color.foreground, 0.3))
      : Util.alpha(Commons.Color.foreground, 0.2),
      1)

    Text {
      id: bwLabel
      anchors.centerIn: parent
      text: bwButton.label
      color: bwButton.enabled
        ? (bwButton.primary || bwButton.danger ? bwButton.tone : Commons.Color.foreground)
        : Util.alpha(Commons.Color.foreground, 0.35)
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
      font.bold: bwButton.primary || bwButton.danger
      transformOrigin: Item.Center

      // NumberAnimation (GUI-thread timer driven) rather than
      // RotationAnimator: the shell's composited windows do not advance
      // render-thread animators, and this is the same mechanism the
      // thumbnail shimmer uses successfully. Loops 0->360 for as long as
      // the check runs (the button is disabled), so the icon keeps
      // turning full circles until the check completes.
      NumberAnimation on rotation {
        from: 0
        to: 360
        duration: 900
        loops: Animation.Infinite
        // shortcut: under reduce-motion the spin is off and the running
        // state reads from the dimmed/disabled button only.
        running: bwButton.spin && !Style.reduceMotion
        // Stopping mid-loop leaves the last animated angle on the label;
        // reset so the icon sits upright again once the check finishes.
        onRunningChanged: if (!running) bwLabel.rotation = 0
      }
    }
    MouseArea {
      id: bwMouse
      anchors.fill: parent
      hoverEnabled: true
      // Stay enabled while the button is disabled so the tooltip (e.g.
      // "Checking for updates ...") still follows the pointer; the click
      // is gated on the button's own enabled state instead.
      cursorShape: bwButton.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
      onClicked: if (bwButton.enabled) bwButton.clickedBw()
    }
    PanelToolTip {
      visible: bwMouse.containsMouse && bwButton.tooltipText !== ""
      text: bwButton.tooltipText
    }
  }

  // Plain text on purpose: lines here carry remote marketplace metadata
  // (catalog blurb, author, versions, plugin names). AutoText would
  // interpret markup in it, so a remote <img src=...> tag would fetch
  // from the network while the panel is merely open.
  component BWLine: Text {
    width: popupColumn.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    color: Util.alpha(Commons.Color.foreground, 0.75)
    font.family: Style.font.family
    font.pixelSize: Style.font.caption
  }

  PopupCard {
    id: popup
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    padding: Style.space(24)
    // 456 = the original 380 widened 20%. The thumbnail box below sizes
    // itself from popupColumn.width, so it follows the wider panel.
    contentWidth: popup.fittedContentWidth(Style.space(456))
    contentHeight: popup.fittedContentHeight(popupColumn.implicitHeight - Math.round(Style.space(24) * 0.2), Style.space(560))

    Column {
      id: popupColumn
      anchors.top: parent ? parent.top : undefined
      anchors.topMargin: -Math.round(Style.space(24) * 0.2)
      width: parent ? parent.width : 0
      spacing: Style.space(14)

      // Header block (the wizard/OmaGuake panel header pattern): extensions
      // glyph (accent Text, no background, no border) + plugin name +
      // version pill + muted status/id subtitle, with equal margins above
      // and below (20% less than the left margin) and a divider spanning
      // the full card width underneath.
      Item {
        id: bwHeaderBlock
        width: popupColumn.width
        implicitHeight: bwHeaderRow.implicitHeight + Math.round(Style.space(24) * 0.8)
        height: implicitHeight

      Row {
        id: bwHeaderRow
        width: parent.width
        spacing: Style.space(14)

        Text {
          id: bwHeaderIcon
          text: ""
          font.family: Style.font.family
          font.pixelSize: Math.max(Style.font.heading,
            Math.round(bwHeaderTextCol.implicitHeight))
          color: Commons.Color.accent
          anchors.verticalCenter: parent.verticalCenter
        }

        Column {
          id: bwHeaderTextCol
          anchors.verticalCenter: parent.verticalCenter
          width: Math.max(Style.space(80), bwHeaderRow.width - bwHeaderIcon.implicitWidth - Style.space(14))
          spacing: Style.space(2)

          Row {
            width: parent.width
            spacing: Style.space(8)

            Text {
              textFormat: Text.PlainText
              text: root.popupLive ? root.watchedName() : "PlugBrug"
              font.family: Style.font.family
              font.pixelSize: Style.font.title
              font.bold: true
              color: Commons.Color.foreground
              elide: Text.ElideRight
              width: Math.min(implicitWidth, Math.max(Style.space(40), parent.width - (root.headerVersion !== "" ? bwHeaderVersionPill.width + Style.space(8) : 0)))
              anchors.verticalCenter: parent.verticalCenter
            }

            Rectangle {
              id: bwHeaderVersionPill
              visible: root.headerVersion !== ""
              anchors.verticalCenter: parent.verticalCenter
              height: Style.space(18)
              width: bwHeaderVersionText.implicitWidth + Style.space(12)
              radius: Style.cornerRadius > 0 ? 4 : 0
              color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.15)
              border.color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.4)
              border.width: 1

              Text {
                id: bwHeaderVersionText
                anchors.centerIn: parent
                text: "v" + String(root.headerVersion)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                font.bold: true
                color: Commons.Color.accent
              }
            }
          }

          Text {
            textFormat: Text.PlainText
            text: root.popupLive
              ? (root.statusChecked
                 ? ((root.pluginInstalled
                     ? (root.pluginEnabled ? "Installed \u00b7 enabled" : "Installed \u00b7 disabled")
                     : "Not installed")
                    + "  \u00b7  " + String(root.watchState ? root.watchState.id : ""))
                 : "Checking installed state\u2026")
              : "No plugin page is open in the browser"
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            // root.dim equivalent: muted on caption-sized text is marginal
            // (~4.2:1); darker foreground sits above the 4.5:1 floor.
            color: Qt.darker(Commons.Color.foreground, 1.45)
          }
        }
      }

        // Divider spanning the full card width, under the header.
        Rectangle {
          anchors.bottom: parent.bottom
          x: -Style.space(24)
          width: popup.width
          height: 1
          color: Qt.rgba(Commons.Color.foreground.r, Commons.Color.foreground.g,
            Commons.Color.foreground.b, 0.18)
        }
      }

      // Preview thumbnail from the marketplace catalog, card proportions.
      // The box is shown from the moment the panel opens on a live plugin
      // (loading placeholder) and keeps its height until the image has
      // landed: the panel never jumps mid-read.
      Rectangle {
        id: thumbBox
        visible: root.popupLive && (root.catalogThumb !== "" || root.catalogLoading)
        width: popupColumn.width
        // Proportional height at the full panel width, capped at the
        // marketplace card's 16:9: wide-short thumbs (e.g. 499x48 banners)
        // get their own short box; taller images (e.g. 320x720) cap here
        // and overflow, hidden by clip. While the catalog entry is not in
        // yet, catalogThumbNative is the cap itself, so the placeholder
        // reserves exactly the 16:9 box most cards end up having.
        height: visible
          ? Math.round((width - 2) * Math.min(root.catalogThumbNative, root.catalogThumbRatio)) + 2
          : 0
        radius: Style.cornerRadius
        color: Util.alpha(Commons.Color.foreground, 0.05)
        border.color: Util.alpha(Commons.Color.foreground, 0.15)
        border.width: 1
        clip: true

        Image {
          id: thumbImage
          // Full-width, proportional (h/w from the catalog entry), anchored
          // at the TOP: only images that exceed the capped box height
          // overflow, and the box's clip hides the BOTTOM overflow, so the
          // top of the image always stays visible. No side cropping.
          x: 1
          y: 1
          width: parent.width - 2
          height: Math.max(parent.height - 2, width * root.catalogThumbNative)
          source: root.catalogThumb !== "" ? root.marketplaceUrl + root.catalogThumb : ""
          sourceSize.width: width * 2
          fillMode: Image.Stretch
          asynchronous: true
          cache: true
          smooth: true
        }

        // Loading placeholder: a soft highlight band sweeping over the box
        // while the catalog entry is being fetched and the thumbnail image
        // is still decoding; it disappears the moment the image is Ready.
        Rectangle {
          id: thumbShimmer
          anchors.fill: parent
          radius: Style.cornerRadius
          color: "transparent"
          clip: true
          visible: thumbBox.visible
            && (root.catalogLoading
                || root.catalogThumb === ""
                || thumbImage.status === Image.Loading)

          Rectangle {
            id: shimmerBand
            width: Math.round(thumbBox.width * 0.45)
            height: parent.height
            gradient: Gradient {
              orientation: Gradient.Horizontal
              GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, 0) }
              GradientStop { position: 0.5; color: Util.alpha(Commons.Color.foreground, 0.07) }
              GradientStop { position: 1.0; color: Qt.rgba(1, 1, 1, 0) }
            }
            SequentialAnimation on x {
              running: thumbShimmer.visible && !Style.reduceMotion
              loops: Animation.Infinite
              NumberAnimation {
                from: -shimmerBand.width
                to: thumbBox.width
                duration: 1100
                easing: Easing.InOutQuad
              }
              PauseAnimation { duration: 350 }
            }
          }
        }
      }

      // Catalog blurb + author/version line.
      BWLine {
        visible: root.popupLive && root.catalogBlurb !== ""
        text: root.catalogBlurb
      }
      BWLine {
        visible: root.popupLive && root.catalogMeta !== ""
        text: root.catalogMeta
        font.pixelSize: Style.font.caption
        color: Qt.darker(Commons.Color.foreground, 1.45)
      }

      BWLine {
        visible: !root.popupLive
        text: "Open an installable plugin page on plugins.omarchy.org and the "
          + "icon lights up; click it here to install, uninstall, update, or "
          + "move that plugin's bar icon."
      }

      // Divider spanning the full card width, above the bottom action buttons.
      Item {
        id: bwActionDivider
        width: popupColumn.width
        implicitHeight: 1
        height: implicitHeight

        Rectangle {
          x: -Style.space(24)
          width: popup.width
          height: 1
          color: Qt.rgba(Commons.Color.foreground.r, Commons.Color.foreground.g,
            Commons.Color.foreground.b, 0.18)
        }
      }

      Row {
        visible: !root.popupLive
        anchors.right: parent.right
        spacing: Style.spacing.controlGap

        BWButton {
          label: "Open plugins.omarchy.org"
          onClickedBw: root.openMarketplace()
        }
        BWButton {
          // Cog prefix: FontAwesome "cog" (U+F013), same icon set and code
          // range as the sectionIcon glyphs, so it falls back to the same
          // fonts; 4 hex digits keeps the \u escape safe. The two nbsp
          // characters (U+00A0) are the gap between glyph and word: wider
          // than one space and never collapsed by text layout.
          label: "\uF013\u00A0\u00A0Settings"
          // Same route as the bar icon's right click: it closes this
          // left-click popup (root.close inside) and summons the settings
          // wizard overlay.
          onClickedBw: root.toggleSettings()
        }
      }

      // Manage buttons: from live local state only, enabled once the list
      // read landed, so the dropdown can never offer a stale action set.
      // Every visible button sits on one row: the column count follows the
      // action set (Install alone; Enable/Disable + Uninstall; Position +
      // Disable + Uninstall; +1 when an update is offered). Uninstall is an
      // icon-only trash button at its natural width, the text buttons share
      // the rest of the row.
      GridLayout {
        visible: root.popupLive
        width: popupColumn.width
        columns: {
          if (!root.statusChecked) return 1
          if (!root.pluginInstalled) return 1
          var n = 2
          if (root.hasUpdate) n += 1
          if (root.pluginEnabled && (root.isBarWidget || root.iconSection !== "")) n += 1
          return n
        }
        columnSpacing: Style.spacing.controlGap

        BWButton {
          visible: root.statusChecked && !root.pluginInstalled
          enabled: root.statusChecked
          primary: true
          label: "Install"
          Layout.fillWidth: true
          Layout.preferredHeight: Style.space(30)
          onClickedBw: root.summonWizard("install")
        }
        BWButton {
          visible: root.statusChecked && root.pluginInstalled && root.hasUpdate
          enabled: root.statusChecked
          label: "Update"
          Layout.fillWidth: true
          Layout.preferredHeight: Style.space(30)
          onClickedBw: root.summonWizard("update")
        }
        BWButton {
          // Placement shortcut, replacing the old inline section-icon row:
          // sits left of Enable/Disable and opens the settings panel's
          // placement step for this plugin (same as a Manage row's
          // Position button). Cog-style glyph prefix as on the Settings
          // button: FontAwesome "align-center" (U+F037), the position
          // glyph the settings panel uses; two nbsp as the gap.
          visible: root.popupLive && root.statusChecked && root.pluginInstalled
            && root.pluginEnabled && (root.isBarWidget || root.iconSection !== "")
          enabled: root.statusChecked
          label: "\uF037\u00A0\u00A0Position"
          Layout.fillWidth: true
          Layout.preferredHeight: Style.space(30)
          onClickedBw: root.summonPlacementForWatch()
        }
        BWButton {
          visible: root.statusChecked && root.pluginInstalled && !root.pluginEnabled
          enabled: root.statusChecked
          primary: true
          label: "Enable"
          Layout.fillWidth: true
          Layout.preferredHeight: Style.space(30)
          onClickedBw: root.setEnabledForWatch(true)
        }
        BWButton {
          visible: root.statusChecked && root.pluginInstalled && root.pluginEnabled
          enabled: root.statusChecked
          label: "Disable"
          Layout.fillWidth: true
          Layout.preferredHeight: Style.space(30)
          onClickedBw: root.setEnabledForWatch(false)
        }
        BWButton {
          visible: root.statusChecked && root.pluginInstalled
          enabled: root.statusChecked
          danger: true
          // Icon-only trash button (FontAwesome "trash", U+F1F8) with the
          // word in a hover tooltip: keeps the row to one line even with
          // Position + Disable beside it.
          label: "\uF1F8"
          tooltipText: "Uninstall"
          Layout.fillWidth: false
          Layout.preferredWidth: Style.space(42)
          Layout.preferredHeight: Style.space(30)
          onClickedBw: root.summonWizard("uninstall")
        }
      }
    }
  }

}
