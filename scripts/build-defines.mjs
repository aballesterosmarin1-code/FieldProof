#!/usr/bin/env node
// Writes the `--dart-define-from-file` JSON that points a release build of the
// console (web) or the mobile app (android) at a real Firebase project.
//
// The values come from environment variables set by the release workflows
// (GitHub environment `staging`, filled from `terraform output`). They are the
// apps' public Firebase config, not secrets, but a wrong one sends a build to
// the wrong backend, so the same checks as `FirebaseTarget.fromDefines`
// (packages/fieldproof_auth) run here, before anything is built.
//
// Usage:
//   node scripts/build-defines.mjs --platform web|android --out <file>

import { writeFileSync } from "node:fs";

export class DefinesError extends Error {}

const REQUIRED = [
  "FIREBASE_API_KEY",
  "FIREBASE_APP_ID",
  "FIREBASE_MESSAGING_SENDER_ID",
  "FIREBASE_PROJECT_ID",
  "FIREBASE_STORAGE_BUCKET",
];

/** Builds the defines object for `platform` from `env`, or throws DefinesError. */
export function buildDefines(platform, env) {
  if (platform !== "web" && platform !== "android") {
    throw new DefinesError(`platform must be web or android, not ${JSON.stringify(platform)}`);
  }
  const value = (name) => (env[name] ?? "").trim();
  const missing = REQUIRED.filter((name) => value(name) === "");
  if (platform === "web" && value("FIREBASE_AUTH_DOMAIN") === "") missing.push("FIREBASE_AUTH_DOMAIN");
  if (missing.length > 0) throw new DefinesError(`missing ${missing.join(", ")}`);

  const projectId = value("FIREBASE_PROJECT_ID");
  if (!/^[a-z][a-z0-9-]{4,28}[a-z0-9]$/.test(projectId)) {
    throw new DefinesError(`${JSON.stringify(projectId)} is not a project ID`);
  }
  if (projectId.startsWith("demo-")) {
    throw new DefinesError("demo- projects only exist in the emulators");
  }
  const appId = value("FIREBASE_APP_ID");
  const app = /^1:(\d+):(web|android|ios):[0-9a-f]+$/.exec(appId);
  if (!app) throw new DefinesError(`${JSON.stringify(appId)} is not a Firebase app ID`);
  if (app[2] !== platform) {
    throw new DefinesError(`FIREBASE_APP_ID is a ${app[2]} app, the build is for ${platform}`);
  }
  const sender = value("FIREBASE_MESSAGING_SENDER_ID");
  if (app[1] !== sender) {
    throw new DefinesError(`the app ID belongs to project number ${app[1]}, not ${sender}`);
  }
  const defines = {
    FIELDPROOF_FIREBASE: "project",
    FIREBASE_API_KEY: value("FIREBASE_API_KEY"),
    FIREBASE_APP_ID: appId,
    FIREBASE_MESSAGING_SENDER_ID: sender,
    FIREBASE_PROJECT_ID: projectId,
    FIREBASE_STORAGE_BUCKET: value("FIREBASE_STORAGE_BUCKET"),
  };
  if (platform === "web") defines.FIREBASE_AUTH_DOMAIN = value("FIREBASE_AUTH_DOMAIN");
  return defines;
}

function arg(argv, name) {
  const i = argv.indexOf(name);
  return i === -1 ? undefined : argv[i + 1];
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const platform = arg(process.argv, "--platform");
  const out = arg(process.argv, "--out");
  try {
    if (!out) throw new DefinesError("--out <file> is required");
    const defines = buildDefines(platform, process.env);
    writeFileSync(out, `${JSON.stringify(defines, null, 2)}\n`, { mode: 0o600 });
    console.log(`Wrote ${platform} defines for ${defines.FIREBASE_PROJECT_ID} to ${out}`);
  } catch (error) {
    if (!(error instanceof DefinesError)) throw error;
    console.error(`build-defines: ${error.message}`);
    process.exit(1);
  }
}
