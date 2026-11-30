#!/bin/bash
# Regression harness for the native host's privacy fixes
# (bin/omarchy-plugin-install-host):
#   - owner-only state storage: dir 700, every entry loses group/other access,
#     including pre-existing files written world-readable by older releases
#   - presence heartbeats (marketplace URLs) never travel in process argv
#   - record_visit dedupe, staleness pruning, payload validation
#   - clear_visit prunes exactly one tab key
#   - focus-request consumption answers "activate" and stamps consumedBy
#   - stamp_seen install evidence: mode, freshness, key pruning, corrupt-entry
#     repair (a non-numeric value must not read as fresh)
#
# The host script guards main() behind [[ ${BASH_SOURCE[0]} == "$0" ]], so
# sourcing it here only defines functions. Everything runs against a throwaway
# HOME/XDG_STATE_HOME and is cleaned up on exit.
#
# Usage: test/host-state-privacy.sh   (exit 0 = all checks pass)
set -u

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
HOST="$REPO_ROOT/bin/omarchy-plugin-install-host"
[[ -f $HOST ]] || { echo "host script not found: $HOST"; exit 1; }

source "$REPO_ROOT/test/lib.sh"
init_test_home
setup_shims
STATE_DIR="$XDG_STATE_HOME/omarchy/bramvanoploo.omarchy-browser-plugin-manager"
TABS_FILE="$STATE_DIR/browser-tabs.json"

perms() { stat -c '%a' "$1" 2>/dev/null || echo missing; }

# Source the host library once (functions only; main() does not run).
# shellcheck disable=SC1091
source "$HOST"
# The host sets `set -euo pipefail`; relax -e so the checks below can inspect
# the exit codes of intentionally-invalid payloads.
set +e

# --- seed: pre-existing state from an older release, world-readable (022) ---
(
  umask 022
  mkdir -p "$STATE_DIR"
  printf '%s\n' '{"tabs":[{"source":"firefox","key":"stale1","url":"http://old/x","ts":1}]}' >"$TABS_FILE"
  printf '%s\n' '{"pollMinutes":5}' >"$STATE_DIR/settings.json"
  printf 'not json\n' >"$STATE_DIR/browser-watch.json"
  mkdir -p "$STATE_DIR/sub"
  printf 'x' >"$STATE_DIR/sub/nested.conf"
)

# --- heartbeat writes: validation, dedupe, argv-hostile URL -----------------
# Live argv sampler: /proc is polled continuously while the heartbeats and host
# actions run, ensuring the sampling overlaps active execution rather than an
# idle window. Canary string is unique to this harness.
CANARY='plugins.omarchy.org/plugin.html?id=argvcanary'
SAMPLE="$TESTHOME/argv-hits"
: > "$SAMPLE"
touch "$TESTHOME/sampling-active"
(
  while [[ -f "$TESTHOME/sampling-active" ]]; do
    for p in $(pgrep -f -- "$CANARY" 2>/dev/null); do
      [[ "$p" == "$$" || "$p" == "$BASHPID" ]] && continue
      echo hit >> "$SAMPLE"
    done
    sleep 0.002
  done
) &
sampler=$!

# Hold the host on a slow catalog fetch while running visits with the canary URL
# so sampling overlaps active host execution:
printf '[]' > "$TESTHOME/catalog.json"
FIX_SLOW=0.08 FIX_CATALOG="$TESTHOME/catalog.json" \
  validate_action "{\"id\":\"acme.weather\",\"repo\":\"https://github.com/acme/weather\",\"canary\":\"$CANARY\"}" install >/dev/null 2>&1 &
slow_host_pid=$!

record_visit '{"type":"visit","source":"firefox","key":"k1","url":"https://plugins.omarchy.org/plugin.html?id=argvcanary&x=--arg foo","active":true}' >/dev/null
record_visit '{"type":"visit","source":"chromium","key":"k2","url":"https://plugins.omarchy.org/","active":false}' >/dev/null
record_visit '{"type":"visit","source":"firefox","key":"k1","url":"https://plugins.omarchy.org/plugin.html?id=argvcanary&x=--arg foo","active":true}' >/dev/null
record_visit '{"type":"visit","source":"firefox","key":"k4","url":"https://plugins.omarchy.org/plugin.html?id=argvcanary","active":true}' >/dev/null
record_visit '{"type":"visit","source":"chromium","key":"k5","url":"https://plugins.omarchy.org/","active":false}' >/dev/null
record_visit '{"type":"visit","source":"firefox","key":"k1","url":"https://plugins.omarchy.org/plugin.html?id=argvcanary&x=--arg foo","active":true}' >/dev/null

wait "$slow_host_pid" 2>/dev/null
rm -f "$TESTHOME/sampling-active"
wait "$sampler" 2>/dev/null

check "heartbeat URL never appears in child argv" 0 "$(grep -c . "$SAMPLE")"

# Positive control: assert the sampler CAN detect a known argv secret when one
# is deliberately introduced, so a broken sampler fails loudly.
POS_SECRET="positive_control_canary_secret_$$"
POS_SAMPLE="$TESTHOME/argv-pos-hits"
: > "$POS_SAMPLE"
(
  for _ in $(seq 1 100); do
    for p in $(pgrep -f -- "$POS_SECRET" 2>/dev/null); do
      [[ "$p" == "$$" || "$p" == "$BASHPID" ]] && continue
      echo hit >> "$POS_SAMPLE"
    done
    [[ -s "$POS_SAMPLE" ]] && break
    sleep 0.005
  done
) &
pos_sampler=$!
( exec -a "leak-$POS_SECRET" sleep 0.2 ) &
leak_pid=$!
while kill -0 "$leak_pid" 2>/dev/null; do
  [[ -s "$POS_SAMPLE" ]] && break
  sleep 0.005
done
kill "$leak_pid" 2>/dev/null; wait "$leak_pid" 2>/dev/null
wait "$pos_sampler" 2>/dev/null
check "sampler positive control detects leaked argv" "true" \
  "$([[ $(grep -c . "$POS_SAMPLE") -gt 0 ]] && echo true || echo false)"

record_visit '{"type":"visit","source":"firefox","key":"k3"}' >/dev/null 2>&1
check "url-less visit rejected (rc)" 1 $?
record_visit '"just-a-string"' >/dev/null 2>&1
check "non-object payload rejected (rc)" 1 $?

check "tabs file keys (deduped, stale pruned)" "k1,k2,k4,k5" \
  "$(jq -r '[.tabs[].key] | sort | join(",")' "$TABS_FILE")"
check "url survives verbatim" "https://plugins.omarchy.org/plugin.html?id=argvcanary&x=--arg foo" \
  "$(jq -r '.tabs[] | select(.key=="k1") | .url' "$TABS_FILE")"

# --- owner-only tightening (dir + pre-existing files, incl. subdir) ---------
check "state dir mode" 700 "$(perms "$STATE_DIR")"
check "browser-tabs.json mode" 600 "$(perms "$TABS_FILE")"
check "settings.json mode" 600 "$(perms "$STATE_DIR/settings.json")"
check "browser-watch.json mode" 600 "$(perms "$STATE_DIR/browser-watch.json")"
check "subdir mode" 700 "$(perms "$STATE_DIR/sub")"
# Nested files are not chmod'ed individually; the 700 directory makes them
# unreachable for anyone but the owner, which is the protection.
check "nested file mode (protected by dir 700)" 644 "$(perms "$STATE_DIR/sub/nested.conf")"

# --- clear_visit drops exactly one key ---------------------------------------
clear_visit '{"type":"unvisit","key":"k2"}' >/dev/null
check "clear_visit prunes one key" "k1,k4,k5" "$(jq -r '[.tabs[].key] | sort | join(",")' "$TABS_FILE")"

# --- focus request consumption ------------------------------------------------
( umask 022
  printf '{"ts":%s,"nonce":1,"consumedBy":""}\n' "$(( $(date +%s) * 1000 ))" >"$STATE_DIR/browser-focus.json" )
out=$(record_visit '{"type":"visit","source":"firefox","key":"k1","url":"https://plugins.omarchy.org/","active":true}')
check "focus request answered" "activate" "$out"
check "consumedBy stamped" "k1" "$(jq -r .consumedBy "$STATE_DIR/browser-focus.json")"
check "browser-focus.json mode" 600 "$(perms "$STATE_DIR/browser-focus.json")"

# --- stale-entry pruning -------------------------------------------------------
printf '%s\n' '{"tabs":[{"source":"firefox","key":"ancient","url":"http://x","ts":1}]}' >"$TABS_FILE"
record_visit '{"type":"visit","source":"firefox","key":"fresh","url":"http://y"}' >/dev/null
check "stale entry pruned" "fresh" "$(jq -r '[.tabs[].key] | join(",")' "$TABS_FILE")"

# --- watch beacon still writes, privately --------------------------------------
record_watch '{"type":"watch","id":"acme.weather","repo":"https://github.com/acme/weather.git","name":"Weather"}'
check "browser-watch.json mode (watch)" 600 "$(perms "$STATE_DIR/browser-watch.json")"
check "watch record id" "acme.weather" "$(jq -r .id "$STATE_DIR/browser-watch.json")"

# --- stamp_seen install evidence (browser-extension-seen.json) ---------------
check "seen file absent initially" "missing" "$(perms "$STATE_DIR/browser-extension-seen.json")"
stamp_seen firefox
check "seen file mode" 600 "$(perms "$SEEN_FILE")"
check "seen firefox numeric" "number" "$(jq -r '.firefox | type' "$SEEN_FILE")"
check "seen chrome absent" "null" "$(jq -r '.chrome | type' "$SEEN_FILE")"
stamp_seen brave
check "unknown family ignored" "null" "$(jq -r '.chrome | type' "$SEEN_FILE")"
first_seen=$(jq -r '.firefox' "$SEEN_FILE")
stamp_seen firefox
check "fresh stamp not rewritten" "$first_seen" "$(jq -r '.firefox' "$SEEN_FILE")"
# stale entries are refreshed and unknown keys pruned on merge
printf '{"firefox":1,"safari":123}\n' >"$SEEN_FILE"
stamp_seen firefox
check "stale firefox refreshed" "true" "$(jq -r '.firefox > 1' "$SEEN_FILE")"
check "merge prunes unknown keys" "firefox" "$(jq -r 'keys | join(",")' "$SEEN_FILE")"
stamp_seen chrome
check "second family merged in" "chrome,firefox" "$(jq -r 'keys | sort | join(",")' "$SEEN_FILE")"
# regression: a corrupt non-numeric entry must not read as fresh (jq's total
# ordering puts strings above numbers, which used to lock the family out of
# ever being re-stamped)
printf '{"firefox":"yesterday"}\n' >"$SEEN_FILE"
stamp_seen firefox
check "corrupt entry repaired" "number" "$(jq -r '.firefox | type' "$SEEN_FILE")"
check "corrupt sibling kept usable" "true" "$(jq -r '.firefox > 0' "$SEEN_FILE")"

# --- concurrent record_visit preserves every key & live tmp files ---------
rm -f "$TABS_FILE"
live_tmp="$STATE_DIR/live.tmp.999999"
printf 'keep' > "$live_tmp"
for i in 1 2 3 4 5 6; do
  record_visit "{\"type\":\"visit\",\"source\":\"firefox\",\"key\":\"conc$i\",\"url\":\"https://plugins.omarchy.org/#$i\"}" >/dev/null &
done
wait
check "concurrent record_visit preserves all 6 keys" "conc1,conc2,conc3,conc4,conc5,conc6" \
  "$(jq -r '[.tabs[].key] | sort | join(",")' "$TABS_FILE")"
check "ensure_private_state leaves active tmp files intact" "yes" "$([[ -f $live_tmp ]] && echo yes || echo no)"
rm -f "$live_tmp"

# --- corrupt focus/cache/settings resilience -------------------------------
printf '{"ts":"not-a-number"}\n' > "$FOCUS_FILE"
check "corrupt focus ts does not crash record_visit" "0" \
  "$(record_visit '{"type":"visit","source":"firefox","key":"kfocus","url":"https://plugins.omarchy.org/"}' >/dev/null; echo $?)"
printf '{"checked":"bad"}\n' > "$UPDATE_CACHE_FILE"
check "corrupt update cache age stays positive numeric" "true" "$([[ $(update_cache_age) -gt 100000 ]] && echo true || echo false)"
rm -f "$SETTINGS_FILE"
check "missing settings defaults allowUnverified false" "false" "$(allow_unverified_setting)"

check_tally
