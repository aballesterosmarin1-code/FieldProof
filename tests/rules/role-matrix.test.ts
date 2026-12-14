// Checks every cell of the Firestore table in docs/security/role-matrix.md
// against the rules running in the emulator. The document is the source:
// adding, removing or changing a row or column there without changing the
// rules (or this file's action list) fails the suite.

import { readFileSync } from "node:fs";
import { resolve } from "node:path";

import { assertFails, assertSucceeds, type RulesTestEnvironment } from "@firebase/rules-unit-testing";
import {
  Timestamp,
  collection,
  deleteDoc,
  doc,
  getDoc,
  getDocs,
  query,
  serverTimestamp,
  setDoc,
  updateDoc,
  where,
  type Firestore,
} from "firebase/firestore";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { buildSeed } from "../../fixtures/seed/synthetic-orgs.mjs";
import { claims, otherOrgClaims, startRulesEnv } from "./env.js";

const MATRIX_DOC = resolve(import.meta.dirname, "../../docs/security/role-matrix.md");

const COLUMNS = [
  "technician",
  "supervisor",
  "client_viewer",
  "admin",
  "other-org admin",
  "no claims",
  "signed out",
] as const;
type Column = (typeof COLUMNS)[number];

interface MatrixRow {
  action: string;
  cells: Record<Column, boolean>;
}

/** Parses the table between the `role-matrix:firestore` markers. */
function readMatrix(): MatrixRow[] {
  const text = readFileSync(MATRIX_DOC, "utf8");
  const start = text.indexOf("<!-- role-matrix:firestore:start -->");
  const end = text.indexOf("<!-- role-matrix:firestore:end -->");
  if (start < 0 || end < start) throw new Error("role-matrix:firestore markers not found");
  const lines = text
    .slice(start, end)
    .split("\n")
    .filter((line) => line.startsWith("|"));
  const split = (line: string) =>
    line
      .split("|")
      .slice(1, -1)
      .map((cell) => cell.trim());
  const [header, separator, ...rows] = lines;
  expect(split(header!)).toEqual(["Action", ...COLUMNS]);
  expect(separator).toMatch(/^\|(---\|)+$/);
  return rows.map((line) => {
    const [action, ...marks] = split(line);
    if (marks.length !== COLUMNS.length) throw new Error(`Wrong number of cells in row "${action}"`);
    const cells = {} as Record<Column, boolean>;
    COLUMNS.forEach((column, i) => {
      if (marks[i] !== "✅" && marks[i] !== "❌") throw new Error(`Cell "${marks[i]}" in "${action}" is not ✅ or ❌`);
      cells[column] = marks[i] === "✅";
    });
    return { action: action!, cells };
  });
}

// Base data: each org with its first seeded site and asset.
const seed = buildSeed();
const firstOf = (docs: typeof seed.sites, org: string) => docs.find((d) => d.path.startsWith(`orgs/${org}/`))!;
const ACME = "orgs/acme";
const acmeSite = firstOf(seed.sites, "acme");
const acmeAsset = firstOf(seed.assets, "acme");
const globexSite = firstOf(seed.sites, "globex");
const globexAsset = firstOf(seed.assets, "globex");
const ACME_TEMPLATE = `${ACME}/templates/extinguisher-quarterly`;
const ACME_SITE_ID_FOR_INSPECTION = acmeSite.path.split("/").pop()!;
const templateVersion = JSON.parse(
  readFileSync(resolve(import.meta.dirname, "../../fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json"), "utf8"),
) as Record<string, unknown>;
const templateHead = { title: templateVersion["title"], assetType: templateVersion["assetType"], latestVersion: 1 };
const ACME_INSPECTION = `${ACME}/inspections/insp_matrix`;
const inspectionDoc = {
  assetId: "acme-asset-001",
  siteId: ACME_SITE_ID_FOR_INSPECTION,
  templateId: "extinguisher-quarterly",
  templateVersion: 1,
  assignees: ["u-luis"],
  status: "assigned",
  dueAt: "2026-12-10T16:00:00Z",
  revision: 0,
  result: null,
  score: null,
  createdBy: "u-supervisor",
  requestHash: "x",
};
const ACME_EVENT = `${ACME_INSPECTION}/events/01JF0000000000000000000000`;
const eventDoc = {
  type: "answer",
  questionId: "accessible",
  value: true,
  authorUid: "u-luis",
  deviceId: "dev-l",
  baseRevision: 0,
  clientCreatedAt: "2026-12-04T09:00:00Z",
  receivedAt: "2026-12-04T09:00:02Z",
};
const { clientCreatedAt: _c, receivedAt: _r, ...eventContent } = eventDoc;
const ACME_CONFLICT = `${ACME_INSPECTION}/conflicts/01JF0000000000000000000009`;
// As the fold stores it (values only matter to the console).
const conflictDoc = {
  conflictId: "01JF0000000000000000000009",
  questionId: "accessible",
  status: "open",
  candidates: [],
  openedAtRevision: 2,
  resolution: null,
  inspectionId: "insp_matrix",
  digest: "0".repeat(64),
  foldVersion: 3,
};
const ACME_PHOTO = `${ACME_INSPECTION}/photos/01JF0000000000000000000010`;
// As `onPhotoUploaded` stores a rejected upload.
const photoDoc = {
  status: "rejected",
  questionId: "accessible",
  uploadedBy: "u-luis",
  uploadedAt: null,
  reason: "not_jpeg",
};
const ACME_DRAFT = `${ACME}/ai_drafts/rpt_${"a".repeat(40)}`;
// As `requestReportDraft` stores a valid draft (content shortened).
const draftDoc = {
  inspectionId: "insp_matrix",
  kind: "report",
  label: "AI draft - supervisor approval required",
  status: "draft",
  content: { summary: "Failed with 1 finding.", findings: [], nextSteps: [], limitations: [], reinspectionDue: "2026-12-21" },
  issues: [],
  model: "mock-report@1",
  promptVersion: "report-draft.v1",
  factsDigest: "0".repeat(64),
  requestedBy: "u-supervisor",
  decision: null,
  approvedContent: null,
};
const ACME_REPORT = `${ACME}/reports/rep_${"c".repeat(40)}`;
// As `approveReport` stores it (content shortened), for a site of the client
// viewer's client.
const reportDoc = {
  inspectionId: "insp_matrix",
  clientId: "harbor-properties",
  draftId: ACME_DRAFT.split("/").pop(),
  result: "fail",
  content: draftDoc.content,
  pdfPath: `${ACME_INSPECTION}/reports/rep_${"c".repeat(40)}.pdf`,
  sha256: "c".repeat(64),
  approvedBy: "u-supervisor",
  renderer: "fieldproof-pdf.v1",
};
// The same org's report for another client.
const OTHER_CLIENT_REPORT = `${ACME}/reports/rep_${"e".repeat(40)}`;
const otherClientReportDoc = {
  ...reportDoc,
  clientId: "riverside-health",
  pdfPath: `${ACME_INSPECTION}/reports/rep_${"e".repeat(40)}.pdf`,
  sha256: "e".repeat(64),
};
const baseDocs = [
  ...seed.orgs,
  acmeSite,
  acmeAsset,
  globexSite,
  globexAsset,
  // As `publishTemplateVersion` stores them.
  { path: ACME_TEMPLATE, data: templateHead },
  { path: `${ACME_TEMPLATE}/versions/1`, data: { ...templateVersion, publishedBy: "u-admin" } },
  // As `assignInspection` stores it, assigned to another technician.
  { path: ACME_INSPECTION, data: inspectionDoc },
  // An event its assignee wrote; dates are converted in beforeEach.
  { path: ACME_EVENT, data: eventDoc },
  { path: ACME_CONFLICT, data: conflictDoc },
  { path: ACME_PHOTO, data: photoDoc },
  { path: ACME_DRAFT, data: draftDoc },
  { path: ACME_REPORT, data: reportDoc },
  { path: OTHER_CLIENT_REPORT, data: otherClientReportDoc },
];

const siteId = (path: string) => path.split("/").pop()!;
const ACME_SITE_ID = siteId(acmeSite.path);
const GLOBEX_SITE_ID = siteId(globexSite.path);

const NEW_QR = "Hk2mP9qL4wR7tY1cV8bN3xZ6";
const newSite = { name: "Harbor Building D", areaLabel: "Port district", clientId: "harbor-properties" };
const newAsset = { siteId: ACME_SITE_ID, type: "fire_door", serial: "FD-AC55555", qrToken: NEW_QR };

type Operation = (db: Firestore) => Promise<unknown>;

/** Every action of the table, as the client calls that perform it. */
const ACTIONS: Record<string, Operation[]> = {
  "Read own org document": [(db) => getDoc(doc(db, ACME))],
  "List all orgs": [(db) => getDocs(collection(db, "orgs"))],
  "Rename org or change its timezone": [
    (db) => updateDoc(doc(db, ACME), { name: "Acme FM", timezone: "Atlantic/Canary" }),
  ],
  "Change any other org field": [(db) => updateDoc(doc(db, ACME), { plan: "enterprise" })],
  "Create or delete an org": [
    (db) => setDoc(doc(db, "orgs/initech"), { name: "Initech", timezone: "UTC" }),
    (db) => deleteDoc(doc(db, ACME)),
  ],
  "Read and list sites": [
    (db) => getDoc(doc(db, acmeSite.path)),
    (db) => getDocs(collection(db, `${ACME}/sites`)),
  ],
  "Create or update a site": [
    (db) => setDoc(doc(db, `${ACME}/sites/harbor-building-d`), newSite),
    (db) => updateDoc(doc(db, acmeSite.path), { areaLabel: "Quay 4" }),
  ],
  "Store coordinates on a site": [
    (db) => setDoc(doc(db, `${ACME}/sites/harbor-building-d`), { ...newSite, lat: 36.53, lng: -6.29 }),
    (db) => updateDoc(doc(db, acmeSite.path), { location: "36.53,-6.29" }),
  ],
  "Delete a site": [(db) => deleteDoc(doc(db, acmeSite.path))],
  "Read and list assets": [
    (db) => getDoc(doc(db, acmeAsset.path)),
    (db) => getDocs(collection(db, `${ACME}/assets`)),
  ],
  "Create or update an asset": [
    (db) => setDoc(doc(db, `${ACME}/assets/acme-asset-new`), newAsset),
    (db) => updateDoc(doc(db, acmeAsset.path), { type: "hvac_unit" }),
  ],
  "Create an asset on another org's site": [
    (db) => setDoc(doc(db, `${ACME}/assets/acme-asset-new`), { ...newAsset, siteId: GLOBEX_SITE_ID }),
  ],
  "Use the serial number as QR token": [
    (db) => setDoc(doc(db, `${ACME}/assets/acme-asset-new`), { ...newAsset, serial: NEW_QR }),
  ],
  "Set `lastInspectionAt`": [
    (db) => setDoc(doc(db, `${ACME}/assets/acme-asset-new`), { ...newAsset, lastInspectionAt: Timestamp.now() }),
    (db) => updateDoc(doc(db, acmeAsset.path), { lastInspectionAt: Timestamp.now() }),
  ],
  "Delete an asset": [(db) => deleteDoc(doc(db, acmeAsset.path))],
  "Read and list templates and their versions": [
    (db) => getDoc(doc(db, ACME_TEMPLATE)),
    (db) => getDocs(collection(db, `${ACME}/templates`)),
    (db) => getDoc(doc(db, `${ACME_TEMPLATE}/versions/1`)),
    (db) => getDocs(collection(db, `${ACME_TEMPLATE}/versions`)),
  ],
  "Create, change or delete a template or version": [
    (db) => setDoc(doc(db, `${ACME}/templates/forklift-daily`), templateHead),
    (db) => updateDoc(doc(db, ACME_TEMPLATE), { latestVersion: 2 }),
    (db) => deleteDoc(doc(db, ACME_TEMPLATE)),
    (db) => setDoc(doc(db, `${ACME_TEMPLATE}/versions/2`), { ...templateVersion, version: 2 }),
    (db) => updateDoc(doc(db, `${ACME_TEMPLATE}/versions/1`), { title: "Edited after publishing" }),
    (db) => deleteDoc(doc(db, `${ACME_TEMPLATE}/versions/1`)),
  ],
  "Read and list all inspections of the org and their events": [
    (db) => getDoc(doc(db, ACME_INSPECTION)),
    (db) => getDocs(collection(db, `${ACME}/inspections`)),
    (db) => getDocs(collection(db, `${ACME_INSPECTION}/events`)),
  ],
  "Create, change or delete an inspection": [
    (db) => setDoc(doc(db, `${ACME}/inspections/insp_new`), inspectionDoc),
    (db) => updateDoc(doc(db, ACME_INSPECTION), { status: "approved" }),
    (db) => deleteDoc(doc(db, ACME_INSPECTION)),
  ],
  // Only assignees may append (see tests/rules/inspections.test.ts); none of
  // the matrix accounts is assigned to this inspection.
  "Append an event to an inspection assigned to someone else": [
    (db) =>
      setDoc(doc(db, `${ACME_INSPECTION}/events/01JF0000000000000000000001`), {
        type: "answer",
        questionId: "accessible",
        value: true,
        authorUid: "u-technician",
        deviceId: "dev-1",
        baseRevision: 0,
        clientCreatedAt: Timestamp.now(),
        receivedAt: serverTimestamp(),
      }),
  ],
  // Only the author may rewrite an event, and only identically (see
  // tests/rules/inspections.test.ts); none of the matrix accounts wrote it.
  "Change, rewrite or delete someone else's event": [
    (db) => setDoc(doc(db, ACME_EVENT), eventContent, { merge: true }),
    (db) => updateDoc(doc(db, ACME_EVENT), { value: false }),
    (db) => deleteDoc(doc(db, ACME_EVENT)),
  ],
  "Read and list answer conflicts of the org's inspections": [
    (db) => getDoc(doc(db, ACME_CONFLICT)),
    (db) => getDocs(collection(db, `${ACME_INSPECTION}/conflicts`)),
  ],
  // Conflicts are written by the fold; decisions go through `resolveConflict`.
  "Create, change or delete a conflict, a resolution marker or a resolution event": [
    (db) => setDoc(doc(db, `${ACME_INSPECTION}/conflicts/01JF0000000000000000000008`), conflictDoc),
    (db) => updateDoc(doc(db, ACME_CONFLICT), { status: "resolved" }),
    (db) => deleteDoc(doc(db, ACME_CONFLICT)),
    (db) => setDoc(doc(db, `${ACME_INSPECTION}/resolutions/01JF0000000000000000000009`), { eventId: "x" }),
    (db) =>
      setDoc(doc(db, `${ACME_INSPECTION}/events/01JF0000000000000000000002`), {
        type: "resolution",
        questionId: "accessible",
        conflictId: "01JF0000000000000000000009",
        candidateEventId: "01JF0000000000000000000000",
        value: true,
        authorUid: "u-technician",
        deviceId: "dev-1",
        baseRevision: 0,
        clientCreatedAt: Timestamp.now(),
        receivedAt: serverTimestamp(),
      }),
  ],
  "Read and list photo records of all the org's inspections": [
    (db) => getDoc(doc(db, ACME_PHOTO)),
    (db) => getDocs(collection(db, `${ACME_INSPECTION}/photos`)),
  ],
  // Written by the `onPhotoUploaded` function only.
  "Create, change or delete a photo record": [
    (db) => setDoc(doc(db, `${ACME_INSPECTION}/photos/01JF0000000000000000000011`), { ...photoDoc, status: "accepted" }),
    (db) => updateDoc(doc(db, ACME_PHOTO), { status: "accepted", reason: null }),
    (db) => deleteDoc(doc(db, ACME_PHOTO)),
  ],
  "Read and list the org's AI report drafts": [
    (db) => getDoc(doc(db, ACME_DRAFT)),
    (db) => getDocs(collection(db, `${ACME}/ai_drafts`)),
  ],
  // Written by the `requestReportDraft` and `reviewReportDraft` callables only.
  "Create, change or delete an AI draft (including approving one)": [
    (db) => setDoc(doc(db, `${ACME}/ai_drafts/rpt_${"b".repeat(40)}`), draftDoc),
    (db) => updateDoc(doc(db, ACME_DRAFT), { status: "approved", approvedContent: draftDoc.content }),
    (db) => deleteDoc(doc(db, ACME_DRAFT)),
  ],
  "Read and list all the org's approved reports": [
    (db) => getDoc(doc(db, OTHER_CLIENT_REPORT)),
    (db) => getDocs(collection(db, `${ACME}/reports`)),
  ],
  "Read and list approved reports of the viewer's own client": [
    (db) => getDoc(doc(db, ACME_REPORT)),
    (db) => getDocs(query(collection(db, `${ACME}/reports`), where("clientId", "==", "harbor-properties"))),
  ],
  // Written by the `approveReport` callable only.
  "Create, change or delete an approved report": [
    (db) => setDoc(doc(db, `${ACME}/reports/rep_${"d".repeat(40)}`), reportDoc),
    (db) => updateDoc(doc(db, ACME_REPORT), { sha256: "d".repeat(64) }),
    (db) => deleteDoc(doc(db, ACME_REPORT)),
  ],
  "Read or write any other path": [
    (db) => getDoc(doc(db, "users/u1")),
    (db) => getDoc(doc(db, `${ACME_INSPECTION}/resolutions/01JF0000000000000000000009`)),
    (db) => getDoc(doc(db, `${ACME}/members/u1`)),
  ],
};

let env: RulesTestEnvironment;

beforeAll(async () => {
  env = await startRulesEnv();
});

afterAll(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    for (const { path, data } of baseDocs) {
      const stored: Record<string, unknown> = { ...data };
      if (typeof stored["dueAt"] === "string") {
        stored["dueAt"] = Timestamp.fromDate(new Date(stored["dueAt"] as string));
      }
      for (const key of ["clientCreatedAt", "receivedAt"]) {
        if (typeof stored[key] === "string") stored[key] = Timestamp.fromDate(new Date(stored[key] as string));
      }
      if (typeof stored["lastInspectionAt"] === "string") {
        stored["lastInspectionAt"] = Timestamp.fromDate(new Date(stored["lastInspectionAt"] as string));
      }
      await setDoc(doc(ctx.firestore(), path), stored);
    }
  });
});

function clientFor(column: Column): Firestore {
  switch (column) {
    case "technician":
      return env.authenticatedContext("u-technician", claims.technician).firestore();
    case "supervisor":
      return env.authenticatedContext("u-supervisor", claims.supervisor).firestore();
    case "client_viewer":
      return env.authenticatedContext("u-client", claims.clientViewer).firestore();
    case "admin":
      return env.authenticatedContext("u-admin", claims.admin).firestore();
    case "other-org admin":
      return env.authenticatedContext("u-globex-admin", otherOrgClaims.admin).firestore();
    case "no claims":
      return env.authenticatedContext("u-new", {}).firestore();
    case "signed out":
      return env.unauthenticatedContext().firestore();
  }
}

const matrix = readMatrix();

describe("role matrix document", () => {
  it("lists exactly the actions this suite knows how to perform", () => {
    expect(matrix.map((row) => row.action).sort()).toEqual(Object.keys(ACTIONS).sort());
  });

  it("refuses everything to accounts without claims and to signed-out users", () => {
    for (const row of matrix) {
      expect(row.cells["no claims"], row.action).toBe(false);
      expect(row.cells["signed out"], row.action).toBe(false);
    }
  });
});

describe.each(matrix)("$action", ({ action, cells }) => {
  it.each(COLUMNS.map((column) => [column, cells[column]] as const))("%s: allowed = %s", async (column, allowed) => {
    const operations = ACTIONS[action];
    if (operations === undefined) throw new Error(`No operations for "${action}"`);
    const db = clientFor(column);
    for (const operation of operations) {
      await (allowed ? assertSucceeds(operation(db)) : assertFails(operation(db)));
    }
  });
});
