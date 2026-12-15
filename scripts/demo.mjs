#!/usr/bin/env node
// Prepares the emulators for the README demo workflow: demo accounts, the
// synthetic orgs/sites/assets, the published "Quarterly fire extinguisher
// check" template and one inspection in Harbor Building C assigned to the two
// Acme technicians (Luis and Mara).
//
// The template and the assignment go through the real callables on the
// Functions emulator, signed in as the demo admin (Ana) and supervisor
// (Priya), so the demo data is exactly what the product would have stored.
//
//   npm run demo:seed    adds whatever is missing; safe to repeat
//   npm run demo:reset   first deletes every account, document and stored
//                        object in the emulators, then seeds
//
// Only ever talks to emulators on loopback addresses for a `demo-` project,
// never to a real Firebase project. Needs Auth, Firestore, Functions and (for
// --reset) Storage running: `npm run emulators`.

import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

import { buildSeed } from "../fixtures/seed/synthetic-orgs.mjs";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
const PROJECT_ID = process.env.GCLOUD_PROJECT || "demo-fieldproof";
const REGION = "europe-west1";
const DEMO_PASSWORD = "fieldproof-demo";

const ORG = "acme";
const SITE = "harbor-building-c";
const ADMIN = "ana.admin@acme-demo.example";
const SUPERVISOR = "priya.supervisor@acme-demo.example";
const TECHNICIANS = ["luis.technician@acme-demo.example", "mara.technician@acme-demo.example"];
const TEMPLATE_FILE = "fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json";
/** Fixed per demo, so a repeated seed finds the inspection it created. */
const ASSIGNMENT_KEY = "demo-quarterly-building-c-v1";
/** Days from the seed to the inspection's due date. */
const DUE_IN_DAYS = 7;

const LOOPBACK = new Set(["127.0.0.1", "localhost", "[::1]"]);

/** Emulator origin from an env var or default, refusing anything not on loopback. */
export function emulatorOrigin(envName, fallback, env = process.env) {
  const host = env[envName] || fallback;
  const url = new URL(`http://${host}`);
  if (!LOOPBACK.has(url.hostname)) throw new Error(`Refusing ${envName}="${host}": not a loopback address.`);
  return url.origin;
}

/** Refuses project IDs the Firebase tools would treat as real projects. */
export function checkDemoProject(projectId) {
  if (!projectId.startsWith("demo-")) {
    throw new Error(`Refusing project "${projectId}": the demo only runs against a demo- project.`);
  }
  return projectId;
}

/** Due date: midnight UTC `days` after `now`, so every seed on one day asks for the same instant. */
export function dueAtFrom(now, days = DUE_IN_DAYS) {
  const day = Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate()) + days * 86_400_000;
  return new Date(day).toISOString().replace(".000Z", "Z");
}

/** Same derivation as `inspectionIdFor` in functions/src/inspections/assignInspection.ts. */
export function inspectionIdFor(orgId, callerUid, key) {
  const digest = createHash("sha256").update(`${orgId}\n${callerUid}\n${key}`).digest("hex");
  return `insp_${digest.slice(0, 24)}`;
}

/** The demo asset: the first seeded fire extinguisher in Harbor Building C. */
export function demoAsset(seed = buildSeed()) {
  const asset = seed.assets.find(
    (a) => a.path.startsWith(`orgs/${ORG}/assets/`) && a.data.siteId === SITE && a.data.type === "fire_extinguisher",
  );
  if (asset === undefined) throw new Error(`The seed has no fire extinguisher in ${SITE}.`);
  return { id: asset.path.split("/").pop(), serial: asset.data.serial };
}

async function call(url, init = {}, what = url) {
  let response;
  try {
    response = await fetch(url, init);
  } catch (error) {
    if (error?.cause?.code === "ECONNREFUSED") {
      throw new Error(`${what}: emulator not reachable. Start them with \`npm run emulators\` first.`);
    }
    throw error;
  }
  const body = await response.json().catch(() => ({}));
  return { status: response.status, body };
}

function runScript(name) {
  const result = spawnSync(process.execPath, [join(ROOT, "scripts", name)], { stdio: "inherit", env: process.env });
  if (result.status !== 0) throw new Error(`scripts/${name} failed.`);
}

async function wipe(origins, projectId) {
  const steps = [
    ["Firestore", `${origins.firestore}/emulator/v1/projects/${projectId}/databases/(default)/documents`],
    ["Auth", `${origins.auth}/emulator/v1/projects/${projectId}/accounts`],
  ];
  for (const [name, url] of steps) {
    const { status } = await call(url, { method: "DELETE" }, name);
    if (status !== 200) throw new Error(`Clearing the ${name} emulator failed with ${status}.`);
  }
  // Storage: delete every object of every bucket the emulator knows.
  const buckets = await call(`${origins.storage}/b?project=${projectId}`, { headers: { authorization: "Bearer owner" } }, "Storage");
  let deleted = 0;
  for (const bucket of buckets.body.items ?? []) {
    let pageToken = "";
    do {
      const query = new URLSearchParams(pageToken ? { pageToken } : {});
      const list = await call(`${origins.storage}/storage/v1/b/${encodeURIComponent(bucket.name)}/o?${query}`, {
        headers: { authorization: "Bearer owner" },
      });
      for (const object of list.body.items ?? []) {
        const url = `${origins.storage}/storage/v1/b/${encodeURIComponent(bucket.name)}/o/${encodeURIComponent(object.name)}`;
        const { status } = await call(url, { method: "DELETE", headers: { authorization: "Bearer owner" } });
        if (status !== 204 && status !== 200) throw new Error(`Deleting a stored object failed with ${status}.`);
        deleted++;
      }
      pageToken = list.body.nextPageToken ?? "";
    } while (pageToken);
  }
  console.log(`reset: Firestore and Auth emulators cleared, ${deleted} stored object(s) deleted`);
}

async function signIn(origins, email) {
  const { status, body } = await call(
    `${origins.auth}/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo-api-key`,
    {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ email, password: DEMO_PASSWORD, returnSecureToken: true }),
    },
    "Auth",
  );
  if (status !== 200) throw new Error(`Signing in as ${email} failed: ${body?.error?.message ?? status}.`);
  return { uid: body.localId, idToken: body.idToken };
}

async function callable(origins, projectId, name, idToken, data) {
  const { status, body } = await call(
    `${origins.functions}/${projectId}/${REGION}/${name}`,
    {
      method: "POST",
      headers: { "content-type": "application/json", authorization: `Bearer ${idToken}` },
      body: JSON.stringify({ data }),
    },
    "Functions",
  );
  if (status !== 200) {
    const reason = body?.error?.details?.reason;
    throw new Error(`${name} refused (${status}${reason ? `, ${reason}` : ""}): ${body?.error?.message ?? ""}`.trim());
  }
  return body.result;
}

async function getDoc(origins, projectId, path) {
  const url = `${origins.firestore}/v1/projects/${projectId}/databases/(default)/documents/${path}`;
  const { status, body } = await call(url, { headers: { authorization: "Bearer owner" } }, "Firestore");
  if (status === 404) return null;
  if (status !== 200) throw new Error(`Reading ${path} failed with ${status}.`);
  return body.fields ?? {};
}

async function main(argv) {
  const projectId = checkDemoProject(PROJECT_ID);
  const origins = {
    auth: emulatorOrigin("FIREBASE_AUTH_EMULATOR_HOST", "127.0.0.1:9099"),
    firestore: emulatorOrigin("FIRESTORE_EMULATOR_HOST", "127.0.0.1:8080"),
    functions: emulatorOrigin("FUNCTIONS_EMULATOR_HOST", "127.0.0.1:5001"),
    storage: emulatorOrigin("FIREBASE_STORAGE_EMULATOR_HOST", "127.0.0.1:9199"),
  };
  const unknown = argv.filter((arg) => arg !== "--reset");
  if (unknown.length > 0) throw new Error(`Unknown argument(s): ${unknown.join(" ")}. Use --reset or nothing.`);

  if (argv.includes("--reset")) await wipe(origins, projectId);

  runScript("demo-users.mjs");
  runScript("seed-emulators.mjs");

  // Template: published once by the admin; a later seed finds the head.
  const template = JSON.parse(readFileSync(join(ROOT, TEMPLATE_FILE), "utf8"));
  const head = await getDoc(origins, projectId, `orgs/${ORG}/templates/${template.templateId}`);
  if (head === null) {
    const admin = await signIn(origins, ADMIN);
    const published = await callable(origins, projectId, "publishTemplateVersion", admin.idToken, {
      templateId: template.templateId,
      baseVersion: 0,
      template,
    });
    console.log(`template ${published.templateId} v${published.version} published by ${ADMIN}`);
  } else {
    console.log(`template ${template.templateId} already published (v${head.latestVersion?.integerValue ?? "?"})`);
  }

  // Assignment: one inspection of the demo asset for both technicians.
  const supervisor = await signIn(origins, SUPERVISOR);
  const inspectionId = inspectionIdFor(ORG, supervisor.uid, ASSIGNMENT_KEY);
  const asset = demoAsset();
  if ((await getDoc(origins, projectId, `orgs/${ORG}/inspections/${inspectionId}`)) === null) {
    const assignees = [];
    for (const email of TECHNICIANS) assignees.push((await signIn(origins, email)).uid);
    const result = await callable(origins, projectId, "assignInspection", supervisor.idToken, {
      idempotencyKey: ASSIGNMENT_KEY,
      assetId: asset.id,
      templateId: template.templateId,
      assignees,
      dueAt: dueAtFrom(new Date()),
    });
    console.log(`inspection ${result.inspectionId} of ${asset.id} (${asset.serial}) assigned to ${TECHNICIANS.join(", ")}`);
  } else {
    console.log(`inspection ${inspectionId} of ${asset.id} already assigned`);
  }

  console.log(`demo ready: sign in with any demo account, password "${DEMO_PASSWORD}" (emulators only)`);
}

if (process.argv[1] !== undefined && fileURLToPath(import.meta.url) === process.argv[1]) {
  main(process.argv.slice(2)).catch((error) => {
    console.error(error.message);
    process.exitCode = 1;
  });
}
