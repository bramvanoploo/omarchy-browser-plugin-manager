import QtQuick
import QtTest

import ".."

Item {
    id: root
    width: 1024
    height: 768

    Component {
        id: wizardComponent
        Wizard {}
    }

    TestCase {
        name: "WizardTests"
        when: windowShown

        function test_defaults() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            compare(wizard.stage, "review")
            compare(wizard.mode, "install")
            compare(wizard.runningAction, "install")
            compare(wizard.runningName, "")
            compare(wizard.runningCaption, 0)
            compare(wizard.activePluginOpId, "")
            compare(wizard.pluginActionStatus, "")
            compare(wizard.pluginId, "")
            compare(wizard.pluginRepo, "")
            compare(wizard.pluginName, "")
            compare(wizard.pluginVersion, "")
            compare(wizard.installedVersion, "")
            compare(wizard.defaultBrowserId, "")
            compare(wizard.defaultBrowserLoaded, false)
            compare(wizard.opened, false)
            compare(wizard.isBarWidget, false)
            compare(wizard.defaultSection, "centerEnd")
            compare(wizard.enabledSection, "")
            compare(wizard.enableTries, 0)
            compare(wizard.finalCheck, false)
            compare(wizard.allowUnverified, false)
            compare(wizard.catalogLoaded, false)
            compare(wizard.manifestLoaded, false)
            compare(wizard.catalogEntry, null)
            compare(wizard.pluginManifest, null)
            compare(wizard.catalogError, "")
            compare(wizard.manifestError, "")
            compare(wizard.listLoaded, false)
            compare(wizard.listError, "")
            compare(wizard.placementFromSettings, false)
            compare(wizard.placementPreviousSection, "")
            compare(wizard.placementFromBrowser, false)
            compare(wizard.settingsTab, "updates")
            compare(wizard.manageFilter, "")
            compare(wizard.manageStateFilter, "")
            compare(wizard.manageHideBuiltIn, false)
            compare(wizard.themeSuccessColor, "#cfd7c5")
            compare(wizard.themeWarningColor, "#d79921")
        }

        function test_writeState() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            wizard.stage = "running"
            wizard.mode = "update"
            wizard.pluginId = "some.plugin"
            wizard.pluginName = "Some Plugin"
            wizard.defaultBrowserId = "org.mozilla.firefox"
            wizard.settingsTab = "settings"
            wizard.manageStateFilter = "enabled"
            wizard.manageHideBuiltIn = true
            compare(wizard.stage, "running")
            compare(wizard.mode, "update")
            compare(wizard.pluginId, "some.plugin")
            compare(wizard.pluginName, "Some Plugin")
            compare(wizard.defaultBrowserId, "org.mozilla.firefox")
            compare(wizard.settingsTab, "settings")
            compare(wizard.manageStateFilter, "enabled")
            compare(wizard.manageHideBuiltIn, true)
        }

        function test_filterAlias() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            wizard.pluginFilterQuery = "omarchy"
            compare(wizard.manageFilter, "omarchy")
            wizard.manageFilter = "themes"
            compare(wizard.pluginFilterQuery, "themes")
        }

        function test_validPluginId() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            compare(wizard.validPluginId("bram.plugin-name"), true)
            compare(wizard.validPluginId("a..b"), false)
            compare(wizard.validPluginId("Bad-Id"), false)
            compare(wizard.validPluginId(""), false)
        }

        function test_browserFamily() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            compare(wizard.browserFamily("google-chrome"), "chromium")
            compare(wizard.browserFamily("brave-browser"), "chromium")
            compare(wizard.browserFamily("org.mozilla.firefox"), "firefox")
            compare(wizard.browserFamily(""), "firefox")
        }

        function test_ownerRepo() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            compare(wizard.ownerRepo("https://github.com/omarchy/omarcut"), "omarchy/omarcut")
            compare(wizard.ownerRepo("https://github.com/omarchy/omarcut.git"), "omarchy/omarcut")
            compare(wizard.ownerRepo("https://example.com/a/b"), "")
            compare(wizard.ownerRepo("https://github.com/../x"), "")
        }

        function test_sameRepo() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            compare(wizard.sameRepo("https://github.com/a/b.git", "https://github.com/a/b/"), true)
            compare(wizard.sameRepo("https://github.com/a/b", "https://github.com/a/c"), false)
            compare(wizard.sameRepo("", ""), false)
        }

        function test_shortSha() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            compare(wizard.shortSha("0123456789abcdef0123456789abcdef01234567"), "0123456")
            compare(wizard.shortSha("deadbeef"), "unknown")
        }

        function test_escapeHtml() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            compare(wizard.escapeHtml("<a&\">"), "&lt;a&amp;&quot;&gt;")
            compare(wizard.escapeHtml(null), "")
        }

        function test_linkTag() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            compare(wizard.linkTag("a\"b", "x<y"),
                    "<a href=\"a&quot;b\" style=\"color: " + wizard.accentCss
                    + "; text-decoration: underline;\">x&lt;y</a>")
        }

        function test_doneBannerDoesNotLeakIntoNextOpen() {
            // The completion banner has no fade-out; open() must reset it,
            // otherwise the empty check pill lingers in every later dialog.
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            let banner = findChild(wizard, "doneBanner")
            verify(!!banner, "done banner found")
            banner.opacity = 1
            wizard.open('{"mode":"uninstall","id":"x.y","name":"X"}')
            compare(banner.opacity, 0, "stale completion banner reset")
            wizard.close()
        }

        function test_sectionLabel() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            compare(wizard.sectionLabel("left"), "Left")
            compare(wizard.sectionLabel("centerEnd"), "Center end")
            compare(wizard.sectionLabel("zzz"), "zzz")
        }

        function test_sectionIcon() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            compare(wizard.sectionIcon("left"), "\uF036")
            compare(wizard.sectionIcon("tray"), "\uF01C")
            compare(wizard.sectionIcon("zzz"), "\uF037")
        }

        function test_manifestUrl() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            wizard.pluginRepo = "https://github.com/omarchy/x"
            compare(wizard.manifestUrl(), "https://raw.githubusercontent.com/omarchy/x/HEAD/manifest.json")
            wizard.pluginRepo = ""
            compare(wizard.manifestUrl(), "")
        }

        function test_extensionFamily() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            wizard.defaultBrowserId = "google-chrome"
            compare(wizard.extensionFamily, "chromium")
            compare(wizard.primaryExtensionUrl, wizard.cwsUrl)
            wizard.defaultBrowserId = "org.mozilla.firefox"
            compare(wizard.extensionFamily, "firefox")
            compare(wizard.primaryExtensionUrl, wizard.amoUrl)
            compare(wizard.otherExtensionUrl, wizard.cwsUrl)
        }

        function test_snapHelpers() {
            let wizard = createTemporaryObject(wizardComponent, root)
            verify(!!wizard, "Component exists")
            wizard.settingsSnap = ({ a: "x", b: true, c: [1, 2] })
            compare(wizard.snapStr("a"), "x")
            compare(wizard.snapStr("zz"), "")
            compare(wizard.snapBool("b"), true)
            compare(wizard.snapBool("a"), false)
            compare(wizard.snapList("c").length, 2)
            compare(wizard.snapList("zz").length, 0)
        }
    }
}
