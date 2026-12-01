#!/bin/bash
# Unit suite for the extension's catalog (index) content script
# (browser/extension/catalog.js): card decoration from live host state
# (batch status_all snapshot vs legacy per-plugin probes with TTL), the
# passive non-installable card handling, corner ribbons, the trusted-click
# guard, and the Installed source view (source button, enabled/disabled
# subfilters, counts, URL sync, cross-source cloned stash) plus the
# no-host no-op.
#
# The real catalog.js (with util.js first, like the manifest) runs unmodified
# inside a node `vm` over a minimal DOM shim (test/node/dom-shim.js) - no
# browser, no npm dependencies.
#
# Usage: test/extension-catalog.sh   (exit 0 = all checks pass)
set -u

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
node "$REPO_ROOT/test/node/catalog-test.js" "$REPO_ROOT"
