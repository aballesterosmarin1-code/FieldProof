#!/usr/bin/env node
// Restore rehearsal on the Emulator Suite (docs/operations/backup-and-restore.md):
//
//   1. start an empty Firestore emulator, load the synthetic seed and a typed
//      sample inspection, record the digest of the whole database, and export
//      it on exit;
//   2. start a second, fresh emulator from that export and check that every
//      document came back with the same values and types (same digest), then
//      confirm the digest notices a single changed field.
//
// The export goes to a new temporary directory, removed afterwards unless
// `--keep` is given. Exit code 0 = restored database matches, 1 = it does not
// or a step failed.
//
// Usage: npm run rehearse:restore [-- --keep]

import { spawnSync } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const repoRoot = resolve(import.meta.dirname, "..");
const firebase = join(repoRoot, "node_modules", ".bin", "firebase");
const keep = process.argv.includes("--keep");

function emulatorsExec(extraArgs, script) {
  const result = spawnSync(
    firebase,
    ["emulators:exec", "--only", "firestore", "--project", "demo-fieldproof", ...extraArgs, script],
    { cwd: repoRoot, stdio: "inherit" },
  );
  if (result.error) throw result.error;
  return result.status === 0;
}

const work = mkdtempSync(join(tmpdir(), "fieldproof-restore-"));
const exportDir = join(work, "export");
const digestFile = join(work, "before.json");
let ok = false;
try {
  console.log(`\n== 1/2 seed, record digest, export to ${exportDir}`);
  ok = emulatorsExec(
    ["--export-on-exit", exportDir],
    `node scripts/seed-emulators.mjs && node scripts/firestore-digest.mjs sample && node scripts/firestore-digest.mjs write "${digestFile}"`,
  );
  if (ok) {
    console.log("\n== 2/2 import into a fresh emulator and compare");
    ok = emulatorsExec(
      ["--import", exportDir],
      `node scripts/firestore-digest.mjs check "${digestFile}" && node scripts/firestore-digest.mjs tamper-check`,
    );
  }
} finally {
  if (keep) console.log(`kept ${work}`);
  else rmSync(work, { recursive: true, force: true });
}

console.log(ok ? "\nrestore rehearsal passed" : "\nrestore rehearsal FAILED");
process.exitCode = ok ? 0 : 1;
