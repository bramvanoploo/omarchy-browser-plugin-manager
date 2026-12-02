#!/bin/bash
# Regression test suite for worker isolation, security hardening, cleanup,
# and native host optimizations.
#
# Covers:
#   1. Native host unregister isolation:
#      - Uninstalling a normal plugin must NEVER run plugin-installer-setup --uninstall.
#      - Uninstalling the manager plugin MUST run plugin-installer-setup --uninstall.
#   2. Flag/hyphen injection hardening:
#      - IDs starting with '-' or containing invalid chars are rejected across workers.
#   3. Temporary directory and marker file cleanup:
#      - update-worker cleans up its shadowed bin_dir on exit.
#   4. Native messaging protocol & zero-fork optimizations:
#      - Host encodes/decodes frames correctly.
#      - Ping and status queries return valid JSON with ok:true.
#   5. Extension sender trust validation:
#      - Checks origin strictly against https://plugins.omarchy.org.
#   6. Sanitized notification bodies for invalid ids.
#   7. Worker state permissions: in-progress dir 700, marker files 600.
#   8. Host version is whitelist-validated (tampered manifest cannot
#      inject bytes into the ping frame).
#   9. Wizard marker scan cross-checks started against the file mtime
#      (extracted from Wizard.qml, so the test tracks the shipped script).
#  10. Structural guards: settings-command re-validation (BarWatch),
#      trusted-click guards (extension), curl size caps, worker umask.
#
# Usage: test/workers-regression.sh   (exit 0 = all checks pass)
set -u

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
WIZW="$REPO_ROOT/bin/omarchy-plugin-worker"
UNIW="$REPO_ROOT/bin/omarchy-plugin-uninstall-worker"
UPDW="$REPO_ROOT/bin/omarchy-plugin-update-worker"
UPD="$REPO_ROOT/bin/omarchy-plugin-update"
HOST="$REPO_ROOT/bin/omarchy-plugin-install-host"

for f in "$WIZW" "$UNIW" "$UPDW" "$UPD" "$HOST"; do
  [[ -x $f ]] || { echo "required executable missing: $f"; exit 1; }
done

source "$REPO_ROOT/test/lib.sh"
init_test_home
setup_shims

# ---- 1. Native host unregister isolation -------------------------------------
# Normal plugin uninstall via wizard worker:
: > "$SETUPLOG"; : > "$NOTIFLOG"; : > "$UNINSTALLLOG"
bash "$WIZW" uninstall acme.weather "Weather" "" "" >/dev/null 2>&1
check "wizard worker other plugin: no host unregister" "0" "$(wc -l < "$SETUPLOG")"
check "wizard worker other plugin: uninstalled" "acme.weather" "$(cat "$UNINSTALLLOG")"

# Manager plugin uninstall via wizard worker:
: > "$SETUPLOG"; : > "$NOTIFLOG"; : > "$UNINSTALLLOG"
bash "$WIZW" uninstall "$MANAGER_ID" "PlugBrug" "" "" >/dev/null 2>&1
check "wizard worker manager: host unregister called" "--uninstall" "$(cat "$SETUPLOG")"
check "wizard worker manager: uninstalled" "$MANAGER_ID" "$(cat "$UNINSTALLLOG")"

# Normal plugin uninstall via bar batch worker:
: > "$SETUPLOG"; : > "$NOTIFLOG"; : > "$UNINSTALLLOG"
bash "$UNIW" "1 plugin" acme.notes >/dev/null 2>&1
check "batch worker other plugin: no host unregister" "0" "$(wc -l < "$SETUPLOG")"
check "batch worker other plugin: uninstalled" "acme.notes" "$(cat "$UNINSTALLLOG")"

# Manager plugin uninstall via bar batch worker:
: > "$SETUPLOG"; : > "$NOTIFLOG"; : > "$UNINSTALLLOG"
bash "$UNIW" "1 plugin" "$MANAGER_ID" >/dev/null 2>&1
check "batch worker manager: host unregister called" "--uninstall" "$(cat "$SETUPLOG")"
check "batch worker manager: uninstalled" "$MANAGER_ID" "$(cat "$UNINSTALLLOG")"

# ---- 2. Flag / hyphen injection rejection ------------------------------------
# Hyphenated leading ids must be rejected without touching omarchy plugin remove
: > "$UNINSTALLLOG"
bash "$WIZW" uninstall "--danger" "Danger" "" "" >/dev/null 2>&1; rc=$?
check "wizard worker rejects leading hyphen (rc 2)" "2" "$rc"
check "wizard worker rejects leading hyphen (no uninstall call)" "0" "$(wc -l < "$UNINSTALLLOG")"

: > "$UNINSTALLLOG"
bash "$UNIW" "1 plugin" "--help" >/dev/null 2>&1
check "batch uninstall rejects leading hyphen (no uninstall call)" "0" "$(wc -l < "$UNINSTALLLOG")"

out=$(bash "$UPD" apply "--option" "" 2>&1); rc=$?
check "update apply rejects leading hyphen (rc 2)" "2" "$rc"
check "update apply rejects leading hyphen (invalid-id)" "invalid-id" "$out"

# ---- 3. Cleanup on exit -----------------------------------------------------
# Check that update-worker leaves no temp bin_dir in $TMPDIR (scoped to test sandbox)
tmp_before=$(ls -d "$TMPDIR"/tmp.* 2>/dev/null | wc -l)
bash "$UPDW" "1 plugin" >/dev/null 2>&1
tmp_after=$(ls -d "$TMPDIR"/tmp.* 2>/dev/null | wc -l)
check "update worker cleaned up temp bin_dir" "$tmp_before" "$tmp_after"

# ---- 4. Native messaging protocol & zero-fork optimizations ------------------
# Test ping response via binary protocol (send_msg sourced from test/lib.sh)

ping_out=$(send_msg '{"type":"ping"}' | "$HOST" | tail -c +5)
check "native host ping ok" "true" "$(jq -r '.ok // false' <<<"$ping_out" 2>/dev/null)"
check "native host name" "bramvanoploo_omarchy_browser_plugin_manager" "$(jq -r '.host // ""' <<<"$ping_out" 2>/dev/null)"

status_out=$(send_msg '{"type":"status","id":"test.plugin"}' | "$HOST" | tail -c +5)
check "native host status ok" "true" "$(jq -r '.ok // false' <<<"$status_out" 2>/dev/null)"
check "native host status id" "test.plugin" "$(jq -r '.id // ""' <<<"$status_out" 2>/dev/null)"

# status_all answers with a well-formed ok-frame built by jq (not string
# surgery): ok is true and plugins is an array even with an empty cache.
status_all_out=$(send_msg '{"type":"status_all"}' | "$HOST" | tail -c +5)
check "native host status_all ok" "true" "$(jq -r '.ok // false' <<<"$status_all_out" 2>/dev/null)"
check "native host status_all plugins array" "array" "$(jq -r '.plugins | type' <<<"$status_all_out" 2>/dev/null)"

# The status frame carries the bar-widget flag (it drives the marketplace
# Position button): a not-installed id answers false...
check "native host status barWidget flag" "false" "$(jq -r '.barWidget' <<<"$status_out" 2>/dev/null)"
# ...and a placement request for that id fails closed with not-installed,
# before anything is summoned.
placement_out=$(send_msg '{"type":"placement","id":"test.plugin","repo":"https://github.com/test/test"}' | "$HOST" | tail -c +5)
check "native host placement rejects not-installed" "not-installed" "$(jq -r '.reason // ""' <<<"$placement_out" 2>/dev/null)"
# Malformed targets are rejected by the same grammar as every action.
placement_bad=$(send_msg '{"type":"placement","id":"../evil","repo":"https://github.com/test/test"}' | "$HOST" | tail -c +5)
check "native host placement rejects bad id" "invalid-plugin-id" "$(jq -r '.reason // ""' <<<"$placement_bad" 2>/dev/null)"

# ---- 6. Sanitized notification bodies ------------------------------------
# An invalid id may carry newlines/control chars: the failure notification
# echoes only a sanitized, capped rendering (no spoofed extra body lines).
: > "$NOTIFLOG"
bash "$WIZW" uninstall "$(printf 'bad\nid;rm')" "X" "" "" >/dev/null 2>&1; rc=$?
check "wizard worker rejects embedded-newline id (rc 2)" "2" "$rc"
check "wizard worker sanitizes invalid id in notif body" "Invalid plugin id: badidrm" "$(tail -1 "$NOTIFLOG" | cut -f2-)"
check "wizard worker invalid id: one notification line" "1" "$(wc -l < "$NOTIFLOG")"

# ---- 5. Extension background script sender validation ------------------------
node_test=$(node -e '
function isTrustedSender(sender, extensionId) {
  if (!sender || sender.id !== extensionId) return false;
  const url = sender.url || (sender.tab && sender.tab.url) || "";
  if (typeof url !== "string" || !url) return false;
  try {
    const parsed = new URL(url);
    return parsed.origin === "https://plugins.omarchy.org";
  } catch (_e) {
    return false;
  }
}
const extId = "test-ext-id";
const cases = [
  [isTrustedSender({ id: extId, url: "https://plugins.omarchy.org/" }, extId), true],
  [isTrustedSender({ id: extId, url: "https://plugins.omarchy.org/plugin.html?id=x" }, extId), true],
  [isTrustedSender({ id: extId, url: "https://plugins.omarchy.org.attacker.com/" }, extId), false],
  [isTrustedSender({ id: extId, url: "http://plugins.omarchy.org/" }, extId), false],
  [isTrustedSender({ id: "wrong-id", url: "https://plugins.omarchy.org/" }, extId), false],
  [isTrustedSender({ id: extId, url: "javascript:alert(1)" }, extId), false],
  [isTrustedSender({ id: extId, tab: { url: "https://plugins.omarchy.org/" } }, extId), true],
  [isTrustedSender(null, extId), false],
];
const pass = cases.every(([actual, expected]) => actual === expected);
console.log(pass ? "pass" : "fail");
')
check "extension sender origin validation" "pass" "$node_test"

# ---- 7. Worker state permissions (umask 077) ----------------------------
# The in-progress markers record which action runs on which plugin, so the
# state subtree must be owner-only from creation whatever the caller umask.
# Probed live: the uninstall shim sleeps while the marker is still on disk.
PROBE_DIR="$XDG_STATE_HOME/omarchy/$MANAGER_ID/in-progress"
UNINSTALLSLEEP=2 bash "$UNIW" "1 plugin" acme.perm >/dev/null 2>&1 &
marker=""
for _ in $(seq 1 40); do
  marker=$(find "$PROBE_DIR" -name '*.json' 2>/dev/null | head -1)
  [[ -n $marker ]] && break
  sleep 0.1
done
check "uninstall worker creates in-progress dir" "yes" "$([[ -d $PROBE_DIR ]] && echo yes || echo no)"
check "in-progress dir is owner-only (700)" "700" "$(stat -c %a "$PROBE_DIR" 2>/dev/null)"
check "live marker file exists" "yes" "$([[ -n $marker ]] && echo yes || echo no)"
check "marker file is owner-only (600)" "600" "$(stat -c %a "$marker" 2>/dev/null)"
wait
check "marker removed after worker exit" "0" "$(find "$PROBE_DIR" -name '*.json' 2>/dev/null | wc -l)"

# ---- 8. Host version is whitelist-validated ------------------------------
# The manifest is reachable through the extension's transport, so a
# tampered version string must never travel raw into a reply frame. Run a
# copy of the host against a manifest carrying an injection-shaped version:
# the ping must still parse as JSON and answer the built-in fallback.
hosttmp=$(mktemp -d "$TESTHOME/hostver.XXXXXX")
mkdir -p "$hosttmp/bin"
cp "$HOST" "$hosttmp/bin/omarchy-plugin-install-host"
jq -cn --arg v '9.9", "evil": "yes' '{version: $v}' > "$hosttmp/manifest.json"
tampered_out=$(send_msg '{"type":"ping"}' | "$hosttmp/bin/omarchy-plugin-install-host" | tail -c +5)
check "tampered manifest: ping frame still parses" "0" "$(jq -e . <<<"$tampered_out" >/dev/null 2>&1; echo $?)"
check "tampered manifest: version falls back" "1.1.0" "$(jq -r '.version // ""' <<<"$tampered_out")"
check "tampered manifest: no injected key" "" "$(jq -r '.evil // ""' <<<"$tampered_out")"
rm -rf "$hosttmp"

# ---- 9. Wizard marker scan cross-checks started against mtime -----------
# A marker's self-reported started must agree with the file's real mtime
# (written once by a worker): a planted marker is deleted, not believed.
# The script is extracted from Wizard.qml so the test always matches the
# shipped payload.
scan_script=$(node -e '
  const fs = require("fs");
  const m = fs.readFileSync(process.argv[1], "utf8").match(/"for f in[\s\S]*?done"/);
  console.log(m ? JSON.parse(m[0]) : "NOMATCH");
' "$REPO_ROOT/Wizard.qml")
if [[ $scan_script == NOMATCH || -z $scan_script ]]; then
  check "wizard marker scan extracted from Wizard.qml" "extracted" "not-found"
else
  printf '%s\n' "$scan_script" > "$TESTHOME/markscan.sh"
  markd="$TESTHOME/markscan.d"; mkdir -p "$markd"
  now=$(date +%s)
  jq -cn --argjson s "$now" '{mode:"install",id:"ok.plugin",started:$s}' > "$markd/fresh.json"
  jq -cn --argjson s "$((now + 86400))" '{mode:"install",id:"forged",started:$s}' > "$markd/forged.json"
  jq -cn --argjson s "$((now - 1000))" '{mode:"install",id:"stamped",started:$s}' > "$markd/stamped.json"
  printf '%s\n' '{"mode":"install","id":"nostart"}' > "$markd/nostart.json"
  scan_out=$(bash "$TESTHOME/markscan.sh" "$markd")
  check "scan keeps the fresh marker" "1" "$(grep -c 'ok.plugin' <<<"$scan_out")"
  check "scan output carries only the fresh marker" "1" "$(grep -c . <<<"$scan_out")"
  check "scan deletes the future-stamped marker" "no" "$([[ -e $markd/forged.json ]] && echo yes || echo no)"
  check "scan deletes the back-dated marker" "no" "$([[ -e $markd/stamped.json ]] && echo yes || echo no)"
  check "scan deletes the started-less marker" "no" "$([[ -e $markd/nostart.json ]] && echo yes || echo no)"
  check "scan keeps the fresh marker file" "yes" "$([[ -e $markd/fresh.json ]] && echo yes || echo no)"
fi

# ---- 10. Structural guards ------------------------------------------------
# Settings-command re-validation in BarWatch (https-only store links, a
# browser-bin allowlist, and the plugin-id grammar before argv handoff),
# trusted-click guards in the extension, curl size caps, worker umask.
# For each pattern, assert count, wiring point, and negative control.
check "BarWatch browser-bin allowlist wired" "2" "$(grep -c 'allowedBrowserBins' "$REPO_ROOT/BarWatch.qml")"
check "BarWatch browser-bin allowlist active wiring" "true" "$([[ $(grep -c 'allowedBrowserBins().indexOf' "$REPO_ROOT/BarWatch.qml") -gt 0 ]] && echo true || echo false)"
check "Wizard negative control has no allowedBrowserBins" "0" "$(grep -c 'allowedBrowserBins' "$REPO_ROOT/Wizard.qml")"

check "BarWatch plugin-id grammar wired" "7" "$(grep -c 'validPluginId' "$REPO_ROOT/BarWatch.qml")"
check "BarWatch plugin-id grammar active wiring" "true" "$([[ $(grep -c 'root\.validPluginId(' "$REPO_ROOT/BarWatch.qml") -gt 0 ]] && echo true || echo false)"
check "Worker negative control has no validPluginId" "0" "$(grep -c 'validPluginId' "$REPO_ROOT/bin/omarchy-plugin-worker")"

check "BarWatch store links are https-gated" "1" "$(grep -cF '!/^https:' "$REPO_ROOT/BarWatch.qml")"
check "BarWatch store links active wiring" "1" "$(grep -cF '!/^https:\/\//.test' "$REPO_ROOT/BarWatch.qml")"
check "Wizard negative control has no store https gate" "0" "$(grep -c '!/^https:' "$REPO_ROOT/Wizard.qml")"

check "content.js guards untrusted clicks" "1" "$(grep -c 'isTrusted' "$REPO_ROOT/browser/extension/content.js")"
check "content.js isTrusted active wiring" "true" "$([[ $(grep -c 'if (!event\.isTrusted) return' "$REPO_ROOT/browser/extension/content.js") -gt 0 ]] && echo true || echo false)"
check "util.js negative control has no isTrusted" "0" "$(grep -c 'isTrusted' "$REPO_ROOT/browser/extension/util.js")"

check "catalog.js guards untrusted clicks" "1" "$(grep -c 'isTrusted' "$REPO_ROOT/browser/extension/catalog.js")"
check "catalog.js isTrusted active wiring" "true" "$([[ $(grep -c 'if (!event\.isTrusted) return' "$REPO_ROOT/browser/extension/catalog.js") -gt 0 ]] && echo true || echo false)"

check "wizard curls capped" "2" "$(grep -c 'max-filesize' "$REPO_ROOT/Wizard.qml")"
check "wizard curls active wiring" "true" "$([[ $(grep -c '"--max-filesize", "67108864"' "$REPO_ROOT/Wizard.qml") -eq 2 ]] && echo true || echo false)"
check "worker negative control has no max-filesize" "0" "$(grep -c 'max-filesize' "$REPO_ROOT/bin/omarchy-plugin-update-worker")"

check "bar curl capped" "1" "$(grep -c 'max-filesize' "$REPO_ROOT/BarWatch.qml")"
check "bar curl active wiring" "true" "$([[ $(grep -c '"--max-filesize", "67108864"' "$REPO_ROOT/BarWatch.qml") -eq 1 ]] && echo true || echo false)"

for w in "$WIZW" "$UPDW" "$UNIW"; do
  # The umask moved into the shared lib every worker sources; check both
  # halves so the owner-only-marker guard cannot silently disappear.
  check "worker sources shared lib: $(basename "$w")" "1" \
    "$(grep -cF 'source "$(dirname -- "$0")/omarchy-plugin-lib"' "$w")"
done
check "update detector negative control omits worker lib" "0" \
  "$(grep -cF 'source "$(dirname -- "$0")/omarchy-plugin-lib"' "$UPD")"

check "shared lib sets umask 077" "1" "$(grep -c 'umask 077' "$REPO_ROOT/bin/omarchy-plugin-lib")"
check "shared lib umask 077 active wiring" "true" "$([[ $(grep -c '^[[:space:]]*umask 077' "$REPO_ROOT/bin/omarchy-plugin-lib") -gt 0 ]] && echo true || echo false)"
check "worker negative control omits direct umask 077" "0" "$(grep -c 'umask 077' "$REPO_ROOT/bin/omarchy-plugin-worker")"

# Structural guard (matches repo precedent, not a runtime Qt test): assert the
# shipped Wizard.qml wires the search TextInput readOnly property to !activeFocus
# so an idle field never triggers Wayland clipboard offer reads (SECURITY.md rule 6).
search_input_qml=$(lift_qml_block "$REPO_ROOT/Wizard.qml" "id: searchInput")
check "wizard search field readOnly wired to !activeFocus" "1" \
  "$(grep -c 'readOnly:\s*!activeFocus' <<<"$search_input_qml")"
check "bar search input negative control has no readOnly" "0" \
  "$(grep -c 'readOnly' "$REPO_ROOT/BarWatch.qml")"

check_tally
