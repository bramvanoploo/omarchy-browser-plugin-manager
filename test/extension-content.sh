#!/bin/bash
# Unit suite for the extension's plugin-detail content script
# (browser/extension/content.js): install/installed/enable/update action
# buttons anchored to the site's Copy button, the manual-setup (passive)
# page variant anchored to the tag row, the preview corner banner, the
# trusted-click guard, host failure notes, the 1s state-sync rebuild on
# live divergence, and the bar-icon watcher beacon (live watch, paused on
# blur, unwatch on hide, full teardown on uninstall).
#
# The real content.js (with util.js first, like the manifest) runs unmodified
# inside a node `vm` over a minimal DOM shim (test/node/dom-shim.js) - no
# browser, no npm dependencies.
#
# Usage: test/extension-content.sh   (exit 0 = all checks pass)
set -u

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
node "$REPO_ROOT/test/node/content-test.js" "$REPO_ROOT"
