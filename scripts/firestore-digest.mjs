#!/usr/bin/env node
// Reads every document in the Firestore emulator and reduces the whole
// database to one SHA-256 digest, for the restore rehearsal
// (docs/operations/backup-and-restore.md). Two databases with the same
// documents, field values and value types have the same digest; create and
// update times are left out because an import rewrites them.
//
// Usage (with the Firestore emulator running):
//   node scripts/firestore-digest.mjs sample          write typed sample inspection data
//   node scripts/firestore-digest.mjs write <file>    save the digest and document count
//   node scripts/firestore-digest.mjs check <file>    exit 1 unless the database matches <file>
//   node scripts/firestore-digest.mjs tamper-check    change one field, confirm the digest moves, put it back
//
// Like the seed, it only talks to an emulator on a loopback address and uses
// the emulator's `Bearer owner` token, which bypasses security rules.

import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";

const PROJECT_ID = process.env.GCLOUD_PROJECT || "demo-fieldproof";
const ROOT = `projects/${PROJECT_ID}/databases/(default)/documents`;

function baseUrl(host = process.env.FIRESTORE_EMULATOR_HOST || "127.0.0.1:8080") {
  const url = new URL(`http://${host}`);
  if (!["127.0.0.1", "localhost", "[::1]"].includes(url.hostname)) {
    throw new Error(`Refusing to read non-loopback host "${host}".`);
  }
  return `${url.origin}/v1/${ROOT}`;
}

async function call(path, init = {}) {
  const response = await fetch(`${baseUrl()}${path}`, {
    ...init,
    headers: { "content-type": "application/json", authorization: "Bearer owner" },
  });
  const json = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(`${init.method ?? "GET"} ${path} failed: ${response.status} ${json?.error?.message ?? ""}`);
  return json;
}

/** Collection IDs directly under a document path ("" = the root). */
async function collectionIds(docPath) {
  const ids = [];
  let pageToken = "";
  do {
    const page = await call(`${docPath ? `/${docPath}` : ""}:listCollectionIds`, {
      method: "POST",
      body: JSON.stringify({ pageSize: 300, ...(pageToken ? { pageToken } : {}) }),
    });
    ids.push(...(page.collectionIds ?? []));
    pageToken = page.nextPageToken ?? "";
  } while (pageToken);
  return ids;
}

/**
 * Every document under a collection, depth first. `showMissing` also returns
 * paths that have no document but do have subcollections, so nothing below
 * a missing parent is skipped.
 */
async function walk(collectionPath, out) {
  let pageToken = "";
  do {
    const query = new URLSearchParams({ pageSize: "300", showMissing: "true" });
    if (pageToken) query.set("pageToken", pageToken);
    const page = await call(`/${collectionPath}?${query}`);
    for (const doc of page.documents ?? []) {
      const path = doc.name.slice(ROOT.length + 1);
      if (doc.fields !== undefined || doc.createTime !== undefined) out.push({ path, fields: doc.fields ?? {} });
      for (const sub of await collectionIds(path)) await walk(`${path}/${sub}`, out);
    }
    pageToken = page.nextPageToken ?? "";
  } while (pageToken);
}

async function allDocuments() {
  const docs = [];
  for (const id of await collectionIds("")) await walk(id, docs);
  return docs.sort((a, b) => (a.path < b.path ? -1 : a.path > b.path ? 1 : 0));
}

/** JSON with object keys sorted at every level, so field order never matters. */
function canonical(value) {
  if (Array.isArray(value)) return `[${value.map(canonical).join(",")}]`;
  if (value !== null && typeof value === "object") {
    return `{${Object.keys(value)
      .sort()
      .map((key) => `${JSON.stringify(key)}:${canonical(value[key])}`)
      .join(",")}}`;
  }
  return JSON.stringify(value);
}

async function digest() {
  const docs = await allDocuments();
  const hash = createHash("sha256");
  for (const doc of docs) hash.update(`${doc.path}\n${canonical(doc.fields)}\n`);
  return { documents: docs.length, sha256: hash.digest("hex") };
}

const SAMPLE = "orgs/acme/inspections/insp_restore_rehearsal";

/** One inspection with events covering every Firestore value type the app stores. */
async function writeSample() {
  const doc = (path, fields) => ({ update: { name: `${ROOT}/${path}`, fields } });
  const event = (id, fields) =>
    doc(`${SAMPLE}/events/${id}`, {
      authorUid: { stringValue: "u-luis" },
      deviceId: { stringValue: "pixel-7-luis" },
      baseRevision: { integerValue: "0" },
      clientCreatedAt: { timestampValue: "2026-12-04T09:00:00.123456Z" },
      receivedAt: { timestampValue: "2026-12-04T09:00:01.654321Z" },
      ...fields,
    });
  const writes = [
    doc(SAMPLE, {
      assignees: { arrayValue: { values: [{ stringValue: "u-luis" }, { stringValue: "u-marta" }] } },
      status: { stringValue: "submitted" },
      revision: { integerValue: "4" },
      score: { doubleValue: 87.5 },
      result: { nullValue: null },
      submission: {
        mapValue: {
          fields: {
            revision: { integerValue: "4" },
            on: { stringValue: "2026-12-04" },
            blockers: { arrayValue: {} },
          },
        },
      },
    }),
    event("01JF0000000000000000000001", {
      type: { stringValue: "answer" },
      questionId: { stringValue: "accessible" },
      value: { booleanValue: true },
    }),
    event("01JF0000000000000000000002", {
      type: { stringValue: "answer" },
      questionId: { stringValue: "pressure_bar" },
      value: { doubleValue: 11.75 },
    }),
    event("01JF0000000000000000000003", {
      type: { stringValue: "note" },
      value: { stringValue: "Seal intact — gauge reads 11,75 bar; ñ, 漢字 and emoji 🔥 survive." },
    }),
    event("01JF0000000000000000000004", {
      type: { stringValue: "signature" },
      value: { stringValue: "0,0 10,12 20,30;40,40 41,45" },
    }),
    // A photo record with its hash as raw bytes, to cover the bytes type.
    doc(`${SAMPLE}/photos/01JFPH0T000000000000000001`, {
      status: { stringValue: "accepted" },
      sha256: { bytesValue: createHash("sha256").update("photo").digest("base64") },
    }),
  ];
  await call(":commit", { method: "POST", body: JSON.stringify({ writes }) });
  console.log(`sample written: ${writes.length} documents under ${SAMPLE}`);
}

async function tamperCheck() {
  const before = await digest();
  const path = `/${SAMPLE}/events/01JF0000000000000000000002`;
  const original = await call(path);
  await call(`${path}?updateMask.fieldPaths=value`, {
    method: "PATCH",
    body: JSON.stringify({ fields: { value: { doubleValue: 11.76 } } }),
  });
  const changed = await digest();
  await call(`${path}?updateMask.fieldPaths=value`, {
    method: "PATCH",
    body: JSON.stringify({ fields: { value: original.fields.value } }),
  });
  const restored = await digest();
  if (changed.sha256 === before.sha256) throw new Error("A changed field did not change the digest.");
  if (restored.sha256 !== before.sha256) throw new Error("Putting the field back did not restore the digest.");
  console.log("tamper check: one changed field moves the digest; putting it back restores it");
}

async function main() {
  const [mode, file] = process.argv.slice(2);
  if (mode === "sample") return writeSample();
  if (mode === "tamper-check") return tamperCheck();
  if ((mode === "write" || mode === "check") && file) {
    const now = await digest();
    if (mode === "write") {
      writeFileSync(file, `${JSON.stringify(now, null, 2)}\n`);
      console.log(`digest ${now.sha256} over ${now.documents} documents saved to ${file}`);
      return;
    }
    const want = JSON.parse(readFileSync(file, "utf8"));
    if (now.documents !== want.documents || now.sha256 !== want.sha256) {
      throw new Error(
        `Restored database differs: ${now.documents} documents / ${now.sha256}, expected ${want.documents} / ${want.sha256}.`,
      );
    }
    console.log(`restored database matches: ${now.documents} documents, digest ${now.sha256}`);
    return;
  }
  throw new Error("Usage: firestore-digest.mjs sample | write <file> | check <file> | tamper-check");
}

main().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
