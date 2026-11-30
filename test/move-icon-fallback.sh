#!/bin/bash
# Regression harness for the bar widget's move-icon chain (BarWatch.qml,
# movePluginIcon -> moveProc): "omarchy bar move || omarchy bar put ||
# { [ "$3" = 1 ] && omarchy plugin enable ... }".
#
# What is verified (the chain text is lifted straight from the QML, so the
# shell that runs here is the shell the widget runs):
#   - a working move runs nothing else
#   - when move fails, put is the fallback and enable is NOT touched
#   - only when both layout commands fail does the enable fallback run, and
#     only for a plugin that was already enabled ($3=1) - a failed move must
#     never silently ENABLE a disabled plugin
#   - id and section stay quoted: a hostile id cannot inject commands
#
# Usage: test/move-icon-fallback.sh   (exit 0 = all checks pass)
set -u

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
QML="$REPO_ROOT/BarWatch.qml"

source "$REPO_ROOT/test/lib.sh"
init_test_home

# Lift the single-quoted bash -c script out of the QML command array.
CHAIN=$(sed -n "s/^[[:space:]]*'\(omarchy bar move.*\)',\$/\1/p" "$QML")
[[ -n $CHAIN ]] || { echo "could not lift the move chain from BarWatch.qml"; exit 1; }
printf '%s\n' "$CHAIN" > "$TESTHOME/move.sh"

# Stub omarchy logging each call; the rc knobs decide which step fails.
mkdir -p "$TESTHOME/bin"
cat >"$TESTHOME/bin/omarchy" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >>"$STUBLOG"
case "$1 $2" in
  "bar move")     exit "${MOVE_RC:-0}" ;;
  "bar put")      exit "${PUT_RC:-0}" ;;
  "plugin enable") exit "${ENABLE_RC:-0}" ;;
esac
exit 0
EOF
chmod +x "$TESTHOME/bin/omarchy"

STUBLOG="$TESTHOME/calls.log"
export STUBLOG

# run <flag> [move_rc] [put_rc]
run() {
  : > "$STUBLOG"
  MOVE_RC="${2:-0}" PUT_RC="${3:-0}" PATH="$TESTHOME/bin:$PATH" \
    bash "$TESTHOME/move.sh" "acme.plugin" "right" "$1" >/dev/null 2>&1
}

run 0
check "move works: only bar move runs" "bar move acme.plugin --section right" "$(cat "$STUBLOG")"

run 0 1 0
check "move fails: put is the fallback" \
  "$(printf 'bar move acme.plugin --section right\nbar put acme.plugin --section right')" \
  "$(cat "$STUBLOG")"

run 1 1 1
check "both layout steps fail + already enabled: enable runs" "3" "$(wc -l < "$STUBLOG")"
check "  ...and it is the enable fallback" "plugin enable acme.plugin --section right" "$(tail -1 "$STUBLOG")"

run 0 1 1
check "both layout steps fail + disabled plugin: never enabled" \
  "0" "$(grep -c 'plugin enable' "$STUBLOG")"

# Quoting: the id/section arrive as argv, so nothing they contain runs.
: > "$STUBLOG"
MOVE_RC=1 PUT_RC=1 PATH="$TESTHOME/bin:$PATH" \
  bash "$TESTHOME/move.sh" 'acme.plugin; touch '"$TESTHOME/pwned" "right" 1 >/dev/null 2>&1
check "hostile id stays data (no command injection)" "missing" \
  "$([[ -e $TESTHOME/pwned ]] && echo present || echo missing)"

check_tally
