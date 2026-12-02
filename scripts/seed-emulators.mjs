#!/usr/bin/env node
// Loads the synthetic orgs, sites and assets from fixtures/seed into the
// Firestore emulator, then reads them back and checks they match.
//
// Safe to run repeatedly: documents have fixed IDs and are overwritten with
// the same values, so a second run changes nothing. Documents the seed does
// not know about (for example a site an admin created in the console) are
// left alone and only counted. It only ever talks to an emulator on a
// loopback address, never to a real Firebase project; the emulator's
// `Bearer owner` token bypasses security rules the way the Admin SDK would.
//
// Usage: npm run seed   (with the emulators running)

import { buildSeed, seedDigest } from "../fixtures/seed/synthetic-orgs.mjs";

const DEFAULT_HOST = "127.0.0.1:8080";

/** Project ID of the Emulator Suite; `demo-` projects never reach real Firebase. */
const PROJECT_ID = process.env.GCLOUD_PROJECT || "demo-fieldproof";

/** Firestore accepts at most 500 writes per commit. */
const BATCH_SIZE = 500;

/** Fields stored as Firestore timestamps rather than strings. */
const TIMESTAMP_FIELDS = new Set(["lastInspectionAt"]);

/** Returns the emulator's documents URL, refusing anything that is not loopback. */
function documentsUrl(host = process.env.FIRESTORE_EMULATOR_HOST || DEFAULT_HOST) {
  const url = new URL(`http://${host}`);
  const loopback = ["127.0.0.1", "localhost", "[::1]"];
  if (!loopback.includes(url.hostname)) {
    throw new Error(`Refusing to seed non-loopback host "${host}".`);
  }
  return `${url.origin}/v1/projects/${PROJECT_ID}/databases/(default)/documents`;
}

const documentName = (path) => `projects/${PROJECT_ID}/databases/(default)/documents/${path}`;

function encodeFields(data) {
  const fields = {};
  for (const [key, value] of Object.entries(data)) {
    if (typeof value !== "string") throw new Error(`Unsupported value for ${key}`);
    fields[key] = TIMESTAMP_FIELDS.has(key) ? { timestampValue: value } : { stringValue: value };
  }
  return fields;
}

function decodeFields(fields = {}) {
  const data = {};
  for (const [key, value] of Object.entries(fields)) {
    if ("stringValue" in value) data[key] = value.stringValue;
    else if ("timestampValue" in value) data[key] = new Date(value.timestampValue).toISOString();
    else data[key] = value; // unexpected type: kept as-is so the comparison fails loudly
  }
  return data;
}

async function request(url, init = {}) {
  let response;
  try {
    response = await fetch(url, {
      ...init,
      headers: { "content-type": "application/json", authorization: "Bearer owner", ...init.headers },
    });
  } catch (error) {
    if (error?.cause?.code === "ECONNREFUSED") {
      throw new Error("Firestore emulator is not running. Start it with `npm run emulators` first.");
    }
    throw error;
  }
  const json = await response.json().catch(() => ({}));
  if (!response.ok) {
    throw new Error(`${init.method ?? "GET"} ${url} failed: ${response.status} ${json?.error?.message ?? ""}`.trim());
  }
  return json;
}

async function commit(baseUrl, docs) {
  for (let i = 0; i < docs.length; i += BATCH_SIZE) {
    const writes = docs.slice(i, i + BATCH_SIZE).map(({ path, data }) => ({
      update: { name: documentName(path), fields: encodeFields(data) },
    }));
    await request(`${baseUrl}:commit`, { method: "POST", body: JSON.stringify({ writes }) });
  }
}

/** Reads every document of a collection, following page tokens. */
async function listCollection(baseUrl, collectionPath) {
  const docs = [];
  let pageToken = "";
  do {
    const query = new URLSearchParams({ pageSize: "300" });
    if (pageToken) query.set("pageToken", pageToken);
    const page = await request(`${baseUrl}/${collectionPath}?${query}`);
    for (const doc of page.documents ?? []) {
      const path = doc.name.slice(documentName("").length);
      docs.push({ path, data: decodeFields(doc.fields) });
    }
    pageToken = page.nextPageToken ?? "";
  } while (pageToken);
  return docs;
}

async function main() {
  const baseUrl = documentsUrl();
  const seed = buildSeed();
  const expected = [...seed.orgs, ...seed.sites, ...seed.assets];

  await commit(baseUrl, expected);

  // Read back what is stored for the seeded orgs.
  const stored = new Map();
  for (const org of seed.orgs) {
    const orgDoc = await request(`${baseUrl}/${org.path}`);
    stored.set(org.path, decodeFields(orgDoc.fields));
    for (const sub of ["sites", "assets"]) {
      for (const doc of await listCollection(baseUrl, `${org.path}/${sub}`)) stored.set(doc.path, doc.data);
    }
  }

  const readBack = {
    orgs: seed.orgs.map((d) => ({ path: d.path, data: stored.get(d.path) ?? {} })),
    sites: seed.sites.map((d) => ({ path: d.path, data: stored.get(d.path) ?? {} })),
    assets: seed.assets.map((d) => ({ path: d.path, data: stored.get(d.path) ?? {} })),
  };
  const want = seedDigest(seed);
  const got = seedDigest(readBack);
  if (got !== want) {
    throw new Error(`Read-back digest ${got} does not match the seed (${want}).`);
  }

  const seededPaths = new Set(expected.map((d) => d.path));
  const extra = [...stored.keys()].filter((path) => !seededPaths.has(path)).length;

  console.log(
    `seeded v${seed.version}: ${seed.orgs.length} orgs, ${seed.sites.length} sites, ${seed.assets.length} assets`,
  );
  console.log(`digest ${want}`);
  if (extra > 0) console.log(`left alone: ${extra} document(s) not created by the seed`);
}

main().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
