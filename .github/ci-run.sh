#!/bin/bash
# CI glue, run as root inside the Arch container (see workflows/tests.yml).
# Kept as a file, not inline in the YAML: an inline single-quoted `bash -c`
# script here used to break the moment a comment grew an apostrophe - the
# string closed early and the QML runner line ran on the Ubuntu host.
set -euo pipefail

# Arch Linux to match the dev box: current Qt 6 (qmltestrunner, QuickTest)
# plus node/jq/git for the shell harnesses.
pacman -Syu --noconfirm --needed \
  base-devel cmake qt6-declarative git jq nodejs curl
git config --global user.name  ci
git config --global user.email ci@example.com

# qmltestrunner resolves the declared qs.* module names by directory
# layout, unlike quickshell -p. Copies, not symlinks: the marketplace
# validator rejects symlinks inside a plugin folder (same recipe as
# setup_qs_imports in test/lib.sh).
QS_SHELL_SRC=/src/.ci-shell/shell
. test/lib.sh
setup_qs_imports
mkdir -p build/tests/reports/junit

for t in test/*.sh; do
  [ "$t" = test/lib.sh ] && continue
  echo "::group::$t"
  bash "$t"
  echo "::endgroup::"
done

cmake -B test/stub/build -S test/stub \
  -DCMAKE_BUILD_TYPE=RelWithDebInfo
cmake --build test/stub/build

# Arch's qt6-declarative has no /usr/bin alias for this one.
# Known harness noise: the pinned qs.Ui/Style internals still reference the
# bare Color singleton, which Qt >=6.10's built-in QtQuick `Color` object
# shadows under plain qmltestrunner resolution, so those bindings log
# "assign [undefined] to QColor". The plugin's own files use Commons.Color
# (see the import comment in BarWatch.qml); quickshell resolves everything
# correctly in production (no such warnings in the shell journal), and the
# suites assert state, not colors.
QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -input test \
  -import /src/test/stub/qml -import /src/test/imports \
  -o /src/build/tests/reports/junit/qmltests-ci.xml,junitxml

chown -R "$HOST_UID":"$HOST_GID" /src
