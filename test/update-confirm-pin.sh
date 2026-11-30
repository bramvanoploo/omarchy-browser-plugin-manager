#!/bin/bash
# Regression harness for the bar's update-confirmation pin (BarWatch.qml,
# applySettingsCmd "run_update"): the wizard pins every VERIFIED row to the
# exact commit it showed ("id:sha"), and the bar must refuse a row whose
# candidate commit moved while the confirmation dialog was open, so the
# worker can never be handed a commit the user did not confirm. Unverified
# rows stay unpinned (SECURITY.md rule 7): their spec is bare and the worker
# runs the plain CLI update.
#
# applySettingsCmd is plain JavaScript inside the QML file, so it is lifted
# out of the source text (brace-matched) and run in a node vm against a stub
# `root` (eligibleUpdates / updateSpecs / startUpdate / notify). No Qt, no
# Quickshell, no npm dependencies.
#
# Usage: test/update-confirm-pin.sh   (exit 0 = all checks pass)
set -u

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
QML="$REPO_ROOT/BarWatch.qml"
[[ -f $QML ]] || { echo "bar source not found: $QML"; exit 1; }
command -v node >/dev/null 2>&1 || { echo "node is required for this test" >&2; exit 1; }

source "$REPO_ROOT/test/lib.sh"
APPLY_FN=$(lift_qml_function "$QML" "function applySettingsCmd(")
SPEC_FN=$(lift_qml_function "$QML" "function updateSpec(")

APPLY_FN="$APPLY_FN" SPEC_FN="$SPEC_FN" node - <<'NODE'
const fn = process.env.APPLY_FN;
const specFn = new Function("p", `${process.env.SPEC_FN}; return updateSpec(p);`);

let failures = 0;
const check = (label, ok) => {
  if (ok) console.log(`ok   ${label}`);
  else { failures++; console.log(`FAIL ${label}`); }
};

// A stub bar: the live poll offers `acme.plugin` at remote sha REMOTE.
// updateSpecs uses the REAL updateSpec lifted from the source, so the specs
// asserted here are the ones the worker would actually be handed.
const REMOTE = "a".repeat(40);
function makeRoot(eligible) {
  const calls = { specs: null, notes: [] };
  const root = {
    eligibleUpdates: () => eligible,
    updateSpecs: (list) => list.map((p) => specFn(p)),
    startUpdate: (specs) => { calls.specs = specs; },
    notify: (title, body) => { calls.notes.push(`${title}: ${body}`); },
    setAllowUnverified: () => {}, setNotifyUpdates: () => {}, setPollInterval: () => {},
    checkForUpdates: () => {}, openStore: () => {}, startUninstall: () => {},
    movePluginIcon: () => {}, toggleInstalledPlugin: () => {},
    validPluginId: (s) => /^[a-z0-9][a-z0-9.-]{0,127}$/.test(String(s)),
    rowIsFirstParty: () => false,
  };
  return { root, calls };
}

const run = (root, cmd) => {
  const fnRoot = new Function("root", "cmd", `${fn}; return applySettingsCmd(cmd);`);
  fnRoot(root, cmd);
};

// 1. pinned sha == live sha: the update runs, pinned to that commit.
{
  const { root, calls } = makeRoot([{ id: "acme.plugin", remote: REMOTE, verified: true }]);
  run(root, { action: "run_update", ids: ["acme.plugin"], specs: [`acme.plugin:${REMOTE}`] });
  check("matching pin runs the update at that commit",
    JSON.stringify(calls.specs) === JSON.stringify([`acme.plugin:${REMOTE}`]) && calls.notes.length === 0);
}

// 2. the poll moved the candidate while the confirmation was open: refused,
// nothing reaches the worker.
{
  const { root, calls } = makeRoot([{ id: "acme.plugin", remote: "b".repeat(40), verified: true }]);
  run(root, { action: "run_update", ids: ["acme.plugin"], specs: [`acme.plugin:${REMOTE}`] });
  check("moved candidate is refused",
    calls.specs === null && calls.notes.some((n) => /newer commit/.test(n)));
}

// 3. an id the current poll no longer offers stays refused (with the
// verification-opt-in explanation, as before).
{
  const { root, calls } = makeRoot([]);
  run(root, { action: "run_update", ids: ["acme.plugin"], specs: [`acme.plugin:${REMOTE}`] });
  check("unknown id is refused",
    calls.specs === null && calls.notes.some((n) => /Update not applied/.test(n)));
}

// 4. unverified rows are never pinned: the spec stays bare so the worker
// takes the plain CLI path and follows the live tip.
{
  const { root, calls } = makeRoot([{ id: "acme.plugin", remote: REMOTE, verified: false }]);
  run(root, { action: "run_update", ids: ["acme.plugin"], specs: ["acme.plugin:"] });
  check("unverified row runs unpinned",
    JSON.stringify(calls.specs) === JSON.stringify(["acme.plugin:"]));
}

// 5. an older wizard command (ids only, no specs) still resolves.
{
  const { root, calls } = makeRoot([{ id: "acme.plugin", remote: REMOTE, verified: true }]);
  run(root, { action: "run_update", ids: ["acme.plugin"] });
  check("ids-only command still resolves by id",
    JSON.stringify(calls.specs) === JSON.stringify([`acme.plugin:${REMOTE}`]));
}

// 6. a forged/garbage pin fails closed instead of running anything.
{
  const { root, calls } = makeRoot([{ id: "acme.plugin", remote: REMOTE, verified: true }]);
  run(root, { action: "run_update", ids: ["acme.plugin"], specs: ["acme.plugin:not-a-sha"] });
  check("garbage pin fails closed",
    calls.specs === null && calls.notes.some((n) => /newer commit/.test(n)));
}

// 7. even if a sha arrives for an unverified row, the spec handed to the
// worker stays bare: unverified updates are never pinned.
{
  const { root, calls } = makeRoot([{ id: "acme.plugin", remote: REMOTE, verified: false }]);
  run(root, { action: "run_update", ids: ["acme.plugin"], specs: [`acme.plugin:${REMOTE}`] });
  check("unverified row cannot be pinned by the command",
    JSON.stringify(calls.specs) === JSON.stringify(["acme.plugin:"]));
}

process.exit(failures === 0 ? 0 : 1);
NODE
