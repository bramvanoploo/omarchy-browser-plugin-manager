"use strict";
// Tiny assertion reporter for the node extension suites, mirroring the
// ok/FAIL line format of test/lib.sh so every suite reports alike.

let checks = 0;
let failures = 0;

function check(label, ok) {
  checks += 1;
  if (ok) console.log(`ok   ${label}`);
  else { console.log(`FAIL ${label}`); failures += 1; }
}

function eq(label, got, want) {
  const ok = got === want;
  checks += 1;
  if (ok) console.log(`ok   ${label}`);
  else { console.log(`FAIL ${label}: expected [${want}] got [${got}]`); failures += 1; }
}

function done() {
  console.log();
  if (failures > 0) {
    console.log(`${failures} check(s) failed`);
    process.exit(1);
  }
  console.log("all checks passed");
}

module.exports = { check, eq, done };
