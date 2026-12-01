#!/bin/bash
# Unit suite for the extension's shared content-script helpers
# (browser/extension/util.js): host relay with per-call timeouts and answer
# mapping, the marketplace installability mirror, catalog fetch, style
# injection and the shared corner ribbon (setRibbon).
#
# util.js is loaded unmodified inside a node `vm` over a minimal DOM shim
# (test/node/dom-shim.js) - no browser, no npm dependencies.
#
# Usage: test/extension-util.sh   (exit 0 = all checks pass)
set -u

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
node "$REPO_ROOT/test/node/util-test.js" "$REPO_ROOT"
