// Client viewers read approved reports of their own client, and nothing
// else: no drafts, inspections, events, conflicts, photos, sites or assets,
// and only the PDF their report document points at. See
// docs/reports/client-viewer.md.

import { assertFails, assertSucceeds, type RulesTestEnvironment } from "@firebase/rules-unit-testing";
import { collection, doc, getDoc, getDocs, limit, query, setDoc, where, type Firestore } from "firebase/firestore";
import { getBytes, ref, uploadBytes } from "firebase/storage";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { claims, otherOrgClaims, startRulesEnv } from "./env.js";

const ACME = "orgs/acme";
const INSPECTION = `${ACME}/inspections/insp_harbor`;
const RIVERSIDE_INSPECTION = `${ACME}/inspections/insp_riverside`;
const reportId = (c: string) => `rep_${c.repeat(40)}`;
const pdfPath = (inspection: string, id: string) => `${inspection}/reports/${id}.pdf`;

const HARBOR = reportId("a");
const RIVERSIDE = reportId("b");
const NO_CLIENT = reportId("c");
/** A PDF stored by an approval that lost its transaction: no report points at it. */
const ORPHAN = reportId("d");
/** A harbor report document that (wrongly) points at another report's PDF. */
const MISPOINTED = reportId("e");

const report = (inspection: string, id: string, clientId: string | null, pdf = pdfPath(inspection, id)) => ({
  inspectionId: inspection.split("/").pop(),
  draftId: "rpt_x",
  clientId,
  result: "pass",
  completedOn: "2026-12-14",
  reinspectionDue: "2027-03-14",
  pdfPath: pdf,
  sha256: id.slice(4).padEnd(64, "0"),
  renderer: "fieldproof-pdf.v1",
});

const docs: Record<string, Record<string, unknown>> = {
  [`${ACME}/reports/${HARBOR}`]: report(INSPECTION, HARBOR, "harbor-properties"),
  [`${ACME}/reports/${RIVERSIDE}`]: report(RIVERSIDE_INSPECTION, RIVERSIDE, "riverside-health"),
  [`${ACME}/reports/${NO_CLIENT}`]: report(INSPECTION, NO_CLIENT, null),
  [`${ACME}/reports/${MISPOINTED}`]: report(INSPECTION, MISPOINTED, "harbor-properties", pdfPath(RIVERSIDE_INSPECTION, RIVERSIDE)),
  [INSPECTION]: { status: "approved", siteId: "harbor-building-a", assignees: ["u-luis"] },
  [`${INSPECTION}/events/01JF0000000000000000000001`]: { type: "answer", authorUid: "u-luis" },
  [`${INSPECTION}/conflicts/01JF0000000000000000000001`]: { status: "resolved" },
  [`${INSPECTION}/photos/01JF0000000000000000000001`]: { status: "accepted" },
  [`${ACME}/ai_drafts/rpt_x`]: { inspectionId: "insp_harbor", status: "approved" },
  [`${ACME}/sites/harbor-building-a`]: { name: "Harbor Building A", clientId: "harbor-properties" },
  [`${ACME}/assets/acme-asset-001`]: { siteId: "harbor-building-a", type: "fire_extinguisher" },
  [`${ACME}/templates/extinguisher-quarterly`]: { title: "Extinguisher" },
};

const pdfs = [
  pdfPath(INSPECTION, HARBOR),
  pdfPath(RIVERSIDE_INSPECTION, RIVERSIDE),
  pdfPath(INSPECTION, NO_CLIENT),
  pdfPath(INSPECTION, ORPHAN),
  pdfPath(INSPECTION, MISPOINTED),
];

let env: RulesTestEnvironment;

beforeAll(async () => {
  env = await startRulesEnv();
});

afterAll(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
  await env.clearStorage();
  await env.withSecurityRulesDisabled(async (ctx) => {
    for (const [path, data] of Object.entries(docs)) await setDoc(doc(ctx.firestore(), path), data);
    for (const path of pdfs) {
      await uploadBytes(ref(ctx.storage(), path), new TextEncoder().encode("%PDF-1.4\n"), { contentType: "application/pdf" });
    }
  });
});

const viewer = (): Firestore => env.authenticatedContext("u-daniel", claims.clientViewer).firestore();
const reports = (db: Firestore) => collection(db, `${ACME}/reports`);

describe("client viewer: report documents", () => {
  it("reads and lists their own client's reports", async () => {
    const db = viewer();
    await assertSucceeds(getDoc(doc(db, `${ACME}/reports/${HARBOR}`)));
    const snap = await assertSucceeds(getDocs(query(reports(db), where("clientId", "==", "harbor-properties"))));
    expect(snap.docs.map((d) => d.id).sort()).toEqual([HARBOR, MISPOINTED].sort());
  });

  it("cannot read another client's report, one without a client, or list without the client filter", async () => {
    const db = viewer();
    await assertFails(getDoc(doc(db, `${ACME}/reports/${RIVERSIDE}`)));
    await assertFails(getDoc(doc(db, `${ACME}/reports/${NO_CLIENT}`)));
    await assertFails(getDocs(reports(db)));
    await assertFails(getDocs(query(reports(db), limit(10))));
    await assertFails(getDocs(query(reports(db), where("clientId", "==", "riverside-health"))));
    await assertFails(getDocs(query(reports(db), where("clientId", "==", null))));
  });

  it.each([
    ["no client_id claim", { org_id: "acme", role: "client_viewer" }],
    ["an empty client_id", { org_id: "acme", role: "client_viewer", client_id: "" }],
    ["a non-string client_id", { org_id: "acme", role: "client_viewer", client_id: ["harbor-properties"] }],
    ["a null client_id", { org_id: "acme", role: "client_viewer", client_id: null }],
  ])("a viewer with %s reads no report at all", async (_name, token) => {
    const db = env.authenticatedContext("u-x", token as Record<string, unknown>).firestore();
    for (const id of [HARBOR, NO_CLIENT, RIVERSIDE]) await assertFails(getDoc(doc(db, `${ACME}/reports/${id}`)));
    await assertFails(getDocs(query(reports(db), where("clientId", "==", null))));
  });

  it("the client_id claim grants nothing to other roles or other orgs", async () => {
    const tech = env
      .authenticatedContext("u-luis", { ...claims.technician, client_id: "harbor-properties" })
      .firestore();
    await assertFails(getDoc(doc(tech, `${ACME}/reports/${HARBOR}`)));
    const other = env.authenticatedContext("u-globex", otherOrgClaims.clientViewer).firestore();
    await assertFails(getDoc(doc(other, `${ACME}/reports/${HARBOR}`)));
    await assertFails(getDocs(query(reports(other), where("clientId", "==", "harbor-properties"))));
  });

  it("supervisors still read every report of the org", async () => {
    const db = env.authenticatedContext("u-priya", claims.supervisor).firestore();
    const snap = await assertSucceeds(getDocs(reports(db)));
    expect(snap.size).toBe(4);
  });
});

describe("client viewer: nothing behind the report", () => {
  it.each([
    "orgs/acme/ai_drafts/rpt_x",
    INSPECTION,
    `${INSPECTION}/events/01JF0000000000000000000001`,
    `${INSPECTION}/conflicts/01JF0000000000000000000001`,
    `${INSPECTION}/photos/01JF0000000000000000000001`,
    `${ACME}/sites/harbor-building-a`,
    `${ACME}/assets/acme-asset-001`,
    `${ACME}/templates/extinguisher-quarterly`,
  ])("cannot read %s", async (path) => {
    await assertFails(getDoc(doc(viewer(), path)));
  });

  it("cannot list drafts, inspections or conflicts, even filtered by client", async () => {
    const db = viewer();
    await assertFails(getDocs(collection(db, `${ACME}/ai_drafts`)));
    await assertFails(getDocs(query(collection(db, `${ACME}/inspections`), where("clientId", "==", "harbor-properties"))));
    await assertFails(getDocs(collection(db, `${INSPECTION}/conflicts`)));
  });

  it("cannot write a report, even one of their client", async () => {
    const db = viewer();
    await assertFails(setDoc(doc(db, `${ACME}/reports/${reportId("f")}`), report(INSPECTION, reportId("f"), "harbor-properties")));
    await assertFails(setDoc(doc(db, `${ACME}/reports/${HARBOR}`), { clientId: "harbor-properties" }, { merge: true }));
  });
});

describe("client viewer: report PDFs", () => {
  const storage = () => env.authenticatedContext("u-daniel", claims.clientViewer).storage();

  it("downloads the PDF of their own client's report", async () => {
    await assertSucceeds(getBytes(ref(storage(), pdfPath(INSPECTION, HARBOR))));
  });

  it("cannot download another client's, an unclaimed, an orphaned or a mispointed PDF", async () => {
    await assertFails(getBytes(ref(storage(), pdfPath(RIVERSIDE_INSPECTION, RIVERSIDE))));
    await assertFails(getBytes(ref(storage(), pdfPath(INSPECTION, NO_CLIENT))));
    await assertFails(getBytes(ref(storage(), pdfPath(INSPECTION, ORPHAN))));
    // Its report is the viewer's client but points at another file.
    await assertFails(getBytes(ref(storage(), pdfPath(INSPECTION, MISPOINTED))));
  });

  it("a viewer without a client, or of another org, downloads nothing", async () => {
    const noClient = env.authenticatedContext("u-x", { org_id: "acme", role: "client_viewer" }).storage();
    await assertFails(getBytes(ref(noClient, pdfPath(INSPECTION, HARBOR))));
    await assertFails(getBytes(ref(noClient, pdfPath(INSPECTION, NO_CLIENT))));
    const other = env.authenticatedContext("u-globex", otherOrgClaims.clientViewer).storage();
    await assertFails(getBytes(ref(other, pdfPath(INSPECTION, HARBOR))));
  });

  it("cannot upload or replace a report PDF", async () => {
    await assertFails(
      uploadBytes(ref(storage(), pdfPath(INSPECTION, HARBOR)), new Uint8Array([1]), { contentType: "application/pdf" }),
    );
  });
});
