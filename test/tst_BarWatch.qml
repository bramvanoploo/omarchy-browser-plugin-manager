import QtQuick
import QtTest

import ".."

Item {
    id: root
    width: 400
    height: 300

    Component {
        id: barWatchComponent
        BarWatch {}
    }

    // Stand-in for the host's PluginBarApi facade (scalar properties only;
    // the panel's function calls are guarded and never run in these tests).
    Component {
        id: mockBar
        QtObject {
            property bool vertical: true
            property int barSize: 40
            property color foreground: "#ffffff"
            property color barForeground: "#ffffff"
            property color background: "#000000"
            property color urgent: "#ff0000"
            property string fontFamily: "monospace"
            property string position: "left"
            property bool foregroundAnimationEnabled: true
        }
    }

    TestCase {
        name: "BarWatchTests"
        when: windowShown

        function test_defaults() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            compare(barwatch.liveTabCount, 0)
            compare(barwatch.activePluginPage, false)
            compare(barwatch.focusPending, false)
            compare(barwatch.focusNonce, 0)
            compare(barwatch.watchState, null)
            compare(barwatch.captureOnOpen, false)
            compare(barwatch.statusChecked, false)
            compare(barwatch.pluginInstalled, false)
            compare(barwatch.pluginEnabled, false)
            compare(barwatch.isBarWidget, false)
            compare(barwatch.statusForId, "")
            compare(barwatch.moveSection, "")
            compare(barwatch.settingsOpen, false)
            compare(barwatch.settingsSession, "")
            compare(barwatch.seenChrome, false)
            compare(barwatch.seenFirefox, false)
            compare(barwatch.extensionPromptDismissed, false)
            compare(barwatch.defaultBrowserId, "")
            compare(barwatch.pollMinutes, 60)
            compare(barwatch.allowUnverified, false)
            compare(barwatch.notifyUpdates, true)
            compare(barwatch.settingsLoaded, false)
            compare(barwatch.settingsSaving, false)
            compare(barwatch.settingsSaveFailed, false)
            compare(barwatch.updateList.length, 0)
            compare(barwatch.updateCount, 0)
            compare(barwatch.eligibleCount, 0)
            compare(barwatch.updateChecking, false)
            compare(barwatch.updateCheckFailed, false)
            compare(barwatch.lastCheckText, "never")
            compare(barwatch.lastNotifiedKey, "")
            compare(barwatch.installedPlugins.length, 0)
            compare(barwatch.pluginsListed, false)
            compare(barwatch.pluginListGen, 0)
            compare(barwatch.runningListGen, 0)
            compare(barwatch.installedVersion, "")
            compare(barwatch.catalogEntry, null)
            compare(barwatch.catalogForId, "")
            compare(barwatch.catalogLoading, false)
            compare(barwatch.iconSection, "")
            compare(Object.keys(barwatch.pluginSections).length, 0)
            compare(barwatch.sectionsRefreshPending, false)
            compare(barwatch.managerVersion, "")
        }

        // Bar geometry mirrors (qs.Ui's Panel does not lift them like
        // BarWidget does) and the orientation-driven slot footprint they
        // produce: a left/right bar slot spans the full bar thickness in
        // width, a top/bottom bar slot in height.
        function test_barGeometryAndFootprint() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            compare(barwatch.vertical, false)
            compare(barwatch.fixedEdge, "center")

            let bar = createTemporaryObject(mockBar, root)
            verify(!!bar, "Mock bar exists")
            barwatch.bar = bar
            compare(barwatch.vertical, true)
            compare(barwatch.barSize, 40)
            compare(barwatch.implicitWidth, 40)

            bar.vertical = false
            compare(barwatch.vertical, false)
            compare(barwatch.implicitHeight, 40)
        }

        function test_writeKnobs() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            barwatch.pollMinutes = 30
            barwatch.allowUnverified = true
            barwatch.notifyUpdates = false
            barwatch.settingsOpen = true
            barwatch.statusForId = "some.plugin"
            barwatch.moveSection = "left"
            compare(barwatch.pollMinutes, 30)
            compare(barwatch.allowUnverified, true)
            compare(barwatch.notifyUpdates, false)
            compare(barwatch.settingsOpen, true)
            compare(barwatch.statusForId, "some.plugin")
            compare(barwatch.moveSection, "left")
        }

        function test_settingsObject() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            barwatch.pollMinutes = 5
            barwatch.allowUnverified = true
            barwatch.notifyUpdates = false
            let settings = barwatch.settingsObject()
            compare(settings.pollMinutes, 5)
            compare(settings.allowUnverified, true)
            compare(settings.notifyUpdates, false)
        }

        function test_updateListFilters() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            barwatch.updateList = [{ id: "a", verified: true }, { id: "b", verified: false }]
            compare(barwatch.updateCount, 2)
            compare(barwatch.eligibleCount, 1)
            compare(barwatch.verifiedUpdates().length, 1)
            compare(barwatch.unverifiedUpdates().length, 1)
            barwatch.allowUnverified = true
            compare(barwatch.eligibleCount, 2)
            compare(barwatch.eligibleUpdates().length, 2)
        }

        function test_updateSpecs() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            compare(barwatch.updateSpec({ id: "a", verified: true, remote: "deadbeef" }), "a:deadbeef")
            compare(barwatch.updateSpec({ id: "b", verified: false, remote: "cafebabe" }), "b:")
            compare(barwatch.updateSpecs([{ id: "a" }, { id: "b", verified: true, remote: "r" }]),
                    ["a:", "b:r"])
        }

        function test_withPending() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            let base = ({ k1: 1 })
            let copy = barwatch.withPending(base, "k2", true)
            compare(copy.k1, 1)
            compare(copy.k2, true)
            compare(Object.keys(base).length, 1)
        }

        function test_storeButtonLabel() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            compare(barwatch.storeButtonLabel("Firefox Add-ons", "Firefox incl. ESR"),
                    "Firefox Add-ons (Firefox)")
            compare(barwatch.storeButtonLabel("Chrome Web Store", ""),
                    "Chrome Web Store (default browser)")
        }

        function test_firstInstalledBinAndLabel() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            let families = [{ key: "chrome", label: "Chrome" },
                            { key: "brave", label: "Brave" }]
            compare(barwatch.firstInstalledBin(families, ({ brave: "brave-browser" })), "brave-browser")
            compare(barwatch.firstInstalledLabel(families, ({ brave: "brave-browser" })), "Brave")
            compare(barwatch.firstInstalledBin(families, ({})), "")
            compare(barwatch.firstInstalledLabel(families, ({})), "")
        }

        function test_parseIconSection() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            barwatch.watchState = ({ id: "foo.bar" })
            barwatch.parseIconSection("{\"bar\":{\"layout\":{\"center\":[{\"id\":\"foo.bar\"}],\"left\":[{\"id\":\"a..b\"}]}}}")
            compare(barwatch.pluginSections["foo.bar"], "center")
            compare(barwatch.iconSection, "center")
            compare(Object.keys(barwatch.pluginSections).length, 1)
        }

        function test_watchedName() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            barwatch.watchState = ({ id: "some.plugin", name: "Bri\u0007dge" })
            compare(barwatch.watchedName(), "Bridge")
        }

        function test_applyExtensionSeen() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            barwatch.applyExtensionSeen("{\"chrome\": 1, \"firefox\": 0}")
            compare(barwatch.seenChrome, true)
            compare(barwatch.seenFirefox, false)
        }

        function test_browserFamily() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            compare(barwatch.browserFamily("google-chrome"), "chromium")
            compare(barwatch.browserFamily("brave-browser"), "chromium")
            compare(barwatch.browserFamily("org.mozilla.firefox"), "firefox")
            compare(barwatch.browserFamily(""), "firefox")
        }

        function test_validPluginId() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            compare(barwatch.validPluginId("bram.plugin-name"), true)
            compare(barwatch.validPluginId("a..b"), false)
            compare(barwatch.validPluginId("Bad-Id"), false)
            compare(barwatch.validPluginId(""), false)
        }

        function test_sectionLabel() {
            let barwatch = createTemporaryObject(barWatchComponent, root)
            verify(!!barwatch, "Component exists")
            compare(barwatch.sectionLabel("left"), "Left")
            compare(barwatch.sectionLabel("centerEnd"), "Center end")
            compare(barwatch.sectionLabel("zzz"), "zzz")
        }
    }
}
