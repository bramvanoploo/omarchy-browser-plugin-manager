#!/bin/bash
# Shared test harness library for omarchy-browser-plugin-manager test suites.
#
# Provides:
#   - check() and check_tally(): standard ok/FAIL assertion reporter and summary
#   - setup_qs_imports(): copy the pinned shell's qs.Ui/qs.Commons into test/imports
#   - init_test_home(): throwaway sandboxed HOME/XDG environment with EXIT cleanup
#   - setup_shims(): PATH shims for omarchy, omarchy-shell, omarchy-notification-send, curl
#   - send_msg(): native-messaging 4-byte LE length-prefixed frame encoder
#   - lift_qml_function() / lift_qml_block(): brace-matching QML extractor helpers
#
# NOTE: Sourcing this file intentionally never touches PATH. Only an explicit call
# to setup_shims() will prepend $SHIMBIN to PATH.
#
# Running the QML suites (tst_Wizard.qml / tst_BarWatch.qml) locally needs the
# shell's qs.Ui / qs.Commons modules on disk, same as CI does (see
# .github/workflows/tests.yml):
#   git clone --depth 1 -b v4.5.0 --filter=blob:none --sparse \
#     https://github.com/omacom/omarchy.git .ci-shell
#   git -C .ci-shell sparse-checkout set shell/Ui shell/Commons
#   source test/lib.sh && setup_qs_imports
#   cmake -B test/stub/build -S test/stub && cmake --build test/stub/build
#   QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -input test \
#     -import "$PWD/test/stub/qml" -import "$PWD/test/imports"
# On an omarchy dev box set QS_SHELL_SRC=/usr/share/omarchy/shell first.

# setup_qs_imports(): copy the shell's qs.Ui / qs.Commons modules into
# test/imports/qs. Copies, not symlinks: the marketplace validator rejects
# symlinks inside a plugin folder.
setup_qs_imports() {
  local src="${QS_SHELL_SRC:-$PWD/.ci-shell/shell}"
  mkdir -p test/imports/qs
  rm -rf test/imports/qs/Ui test/imports/qs/Commons
  cp -r "$src/Ui"      test/imports/qs/Ui
  cp -r "$src/Commons" test/imports/qs/Commons
}

FAILURES=0

# check <label> <expected> <actual>
check() {
  if [[ "$2" == "$3" ]]; then
    echo "ok   $1"
  else
    echo "FAIL $1: expected [$2] got [$3]"
    FAILURES=$((FAILURES + 1))
  fi
}

check_tally() {
  echo
  if (( FAILURES > 0 )); then
    echo "$FAILURES check(s) failed"
    exit 1
  fi
  echo "all checks passed"
}

# Does the shared lib's valid_plugin_id reject this id? Used to check that a
# grammar duplicated inline in a standalone worker (bin/omarchy-plugin-update
# cannot source the lib: sourcing prepends PATH) never accepts more than the
# lib does.
lib_rejects_id() {
  OMARCHY_PATH=/nonexistent bash -c \
    'source "$1" >/dev/null 2>&1; ! valid_plugin_id "$2"' \
    _ "$REPO_ROOT/bin/omarchy-plugin-lib" "$1"
}

# Sandbox initialization: isolated HOME, XDG directories, and git commit identity.
# Traps EXIT to clean up $TESTHOME.
init_test_home() {
  TESTHOME=$(mktemp -d)
  trap 'rm -rf "$TESTHOME"' EXIT
  export HOME="$TESTHOME"
  export XDG_CONFIG_HOME="$TESTHOME/.config"
  export XDG_STATE_HOME="$TESTHOME/.local/state"
  mkdir -p "$TESTHOME/tmp"
  export TMPDIR="$TESTHOME/tmp"
  export GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=t@example.com
  export GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=t@example.com
}

# PATH shims for omarchy, omarchy-shell, omarchy-notification-send, curl, and
# manager-plugin installer setup.
# Preserves both update-worker and regression behaviors (rescan swallow vs omit,
# uninstall sleep delay, custom logs).
setup_shims() {
  SHIMBIN="$TESTHOME/shim/bin"
  mkdir -p "$SHIMBIN"
  export SHELLLOG="$TESTHOME/shell.log"
  export NOTIFLOG="$TESTHOME/notify.log"
  export UNINSTALLLOG="$TESTHOME/uninstall.log"
  export uninstalllog="$UNINSTALLLOG"
  export SETUPLOG="$TESTHOME/setup.log"
  export OMARCHYLOG="$TESTHOME/omarchy.log"

  cat > "$SHIMBIN/omarchy" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${OMARCHYLOG:-/dev/null}"
case "$1 $2" in
  "plugin list")
    if [[ -n "${FIX_LIST:-}" && -f "$FIX_LIST" ]]; then
      cat "$FIX_LIST"
    else
      printf '%s' "${FIX_LIST:-[]}"
    fi
    exit 0
    ;;
  "plugin validate")
    [ -n "${FIX_VALIDATE_FAIL:-}" ] && exit 1
    exit 0
    ;;
  "plugin update")
    # Real CLIs end with "omarchy-shell shell rescanPlugins"; update-worker
    # shadows this to swallow per-plugin rescans during batch updates.
    printf '%s\n' "${FIX_UPDATE_OUT:-Updated $3}"
    if [[ "${OMARCHY_SHIM_UPDATE_RESCAN:-1}" == "1" ]]; then
      omarchy-shell shell rescanPlugins >/dev/null 2>&1 || true
    fi
    exit "${FIX_UPDATE_RC:-0}"
    ;;
  "plugin add")
    id="${FIX_ADD_ID:-from-repo.plugin}"
    mkdir -p "$XDG_CONFIG_HOME/omarchy/plugins/$id"
    printf '{"id":"%s","name":"From Repo","version":"0.1.0"}' "$id" \
      > "$XDG_CONFIG_HOME/omarchy/plugins/$id/manifest.json"
    exit 0
    ;;
  "plugin remove")
    if [[ -n "${UNINSTALLSLEEP:-}" && "${UNINSTALLSLEEP}" != "0" ]]; then
      sleep "$UNINSTALLSLEEP"
    fi
    target_log="${UNINSTALLLOG:-${uninstalllog:-/dev/null}}"
    printf '%s\n' "$3" >> "$target_log"
    exit "${FIX_UNINSTALL_RC:-0}"
    ;;
  *)
    exit 0
    ;;
esac
EOF

  cat > "$SHIMBIN/omarchy-shell" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${SHELLLOG:-/dev/null}"
exit 0
EOF

  cat > "$SHIMBIN/omarchy-notification-send" <<'EOF'
#!/bin/bash
# args: --app-name NAME --expire-time MS TITLE BODY
while [ $# -gt 0 ] && [ "${1:0:2}" = "--" ]; do
  case "$1" in
    --app-name|--expire-time) shift 2;;
    *) break;;
  esac
done
printf '%s\t%s\n' "${1:-}" "${2:-}" >> "${NOTIFLOG:-/dev/null}"
exit 0
EOF

  cat > "$SHIMBIN/curl" <<'EOF'
#!/bin/bash
if [[ -n "${FIX_SLOW:-}" ]]; then
  sleep "$FIX_SLOW"
fi
if [[ -n "${FIX_CATALOG_FAIL:-}" ]]; then
  exit 22
fi
if [[ -n "${FIX_CATALOG:-}" && -f "$FIX_CATALOG" ]]; then
  cat "$FIX_CATALOG"
  exit 0
fi
exit 22
EOF

  chmod +x "$SHIMBIN/omarchy" "$SHIMBIN/omarchy-shell" "$SHIMBIN/omarchy-notification-send" "$SHIMBIN/curl"
  export PATH="$SHIMBIN:$PATH"
  export OMARCHY_PATH="$TESTHOME/shim"

  MANAGER_ID="bramvanoploo.omarchy-browser-plugin-manager"
  MGR_DIR="$XDG_CONFIG_HOME/omarchy/plugins/$MANAGER_ID"
  mkdir -p "$MGR_DIR/bin"
  cat > "$MGR_DIR/bin/plugin-installer-setup" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${SETUPLOG:-/dev/null}"
exit 0
EOF
  chmod +x "$MGR_DIR/bin/plugin-installer-setup"
}

# Encode JSON string as native messaging wire frame (4-byte little-endian length + JSON payload).
send_msg() {
  local json="$1" len h0 h1 h2 h3
  len=${#json}
  printf -v h0 "%02x" $(( len & 0xff ))
  printf -v h1 "%02x" $(( (len >> 8) & 0xff ))
  printf -v h2 "%02x" $(( (len >> 16) & 0xff ))
  printf -v h3 "%02x" $(( (len >> 24) & 0xff ))
  printf "\\x$h0\\x$h1\\x$h2\\x$h3%s" "$json"
}

# Lift a JavaScript function from a QML file by matching outer braces.
lift_qml_function() { # <file> <function_signature>
  node -e '
    const fs = require("fs");
    const src = fs.readFileSync(process.argv[1], "utf8");
    const sig = process.argv[2];
    const start = src.indexOf(sig);
    if (start < 0) { console.error(sig + " not found in " + process.argv[1]); process.exit(1); }
    let depth = 0, i = src.indexOf("{", start), end = -1;
    for (; i < src.length; i++) {
      if (src[i] === "{") depth++;
      else if (src[i] === "}") { depth--; if (depth === 0) { end = i + 1; break; } }
    }
    if (end < 0) { console.error("unbalanced braces in " + sig); process.exit(1); }
    process.stdout.write(src.slice(start, end));
  ' "$1" "$2"
}

# Lift a QML object block enclosing an anchor string by matching outer braces.
lift_qml_block() { # <file> <anchor_string>
  node -e '
    const fs = require("fs");
    const src = fs.readFileSync(process.argv[1], "utf8");
    const anchor = process.argv[2];
    const idx = src.indexOf(anchor);
    if (idx < 0) { console.error(anchor + " not found in " + process.argv[1]); process.exit(1); }
    const openBrace = src.lastIndexOf("{", idx);
    if (openBrace < 0) { console.error("no opening brace before " + anchor); process.exit(1); }
    let depth = 0, end = -1;
    for (let i = openBrace; i < src.length; i++) {
      if (src[i] === "{") depth++;
      else if (src[i] === "}") {
        depth--;
        if (depth === 0) { end = i + 1; break; }
      }
    }
    if (end < 0) { console.error("unbalanced braces around " + anchor); process.exit(1); }
    process.stdout.write(src.slice(openBrace, end));
  ' "$1" "$2"
}
