#!/bin/bash
# Unit suite for the extension's background service worker
# (browser/extension/background.js): the native-messaging relay internals
# (single-port FIFO reuse, per-type timeouts, port drop + reconnect on
# timeout/disconnect/connect failure, invalid host answers, idle disconnect)
# and the tab-presence heartbeat (visit beats with stable keys, active-window
# marking, activate-jump semantics, unvisit on tab close and navigation,
# single-flight under a slow host, Firefox source detection, boot "seen").
#
# The security gate (isTrustedSender / sanitizeMessage / relay refusals) is
# covered by test/extension-guards.sh; no checks are duplicated here.
#
# background.js runs unmodified inside a node `vm` with a controllable
# chrome.* stub and manual timers. No npm dependencies.
#
# Usage: test/extension-relay.sh   (exit 0 = all checks pass)
set -u

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
node "$REPO_ROOT/test/node/bg-test.js" "$REPO_ROOT"
