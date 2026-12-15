import { FieldValue, getFirestore, type DocumentData, type Firestore, type Transaction } from "firebase-admin/firestore";
import { getStorage } from "firebase-admin/storage";

import { ensureAdminApp } from "../adminApp.js";
import { plain, TEMPLATE_SERVER_FIELDS } from "../fold/adminStore.js";
import type { ApprovedDraft, ApprovedReportStore } from "./approveReport.js";
import { reserveFrom } from "./budget.js";
import type { ReportDraftContent } from "./draft.js";
import type { DraftDecision, DraftStatus, ReportDraftStore, StoredDraft } from "./requestReportDraft.js";
import type { ReportSource } from "./source.js";

const STATUSES: DraftStatus[] = ["draft", "invalid", "approved", "rejected"];

type Get = (ref: FirebaseFirestore.DocumentReference) => Promise<FirebaseFirestore.DocumentSnapshot>;
type Query = (query: FirebaseFirestore.Query) => Promise<FirebaseFirestore.QuerySnapshot>;

async function readSource(db: Firestore, get: Get, query: Query, orgId: string, inspectionId: string): Promise<ReportSource | null> {
  const org = db.doc(`orgs/${orgId}`);
  const ref = org.collection("inspections").doc(inspectionId);
  const data = (await get(ref)).data();
  if (data === undefined) return null;
  const submission = data["submission"] as Record<string, unknown> | undefined;
  const completedOn = submission?.["completedOn"];
  const revision = submission?.["revision"];
  const templateId = String(data["templateId"]);
  const templateVersion = Number(data["templateVersion"]);
  const templateSnap = await get(org.collection("templates").doc(templateId).collection("versions").doc(String(templateVersion)));
  let template: Record<string, unknown> | null = null;
  if (templateSnap.exists) {
    template = { ...templateSnap.data()! };
    for (const key of TEMPLATE_SERVER_FIELDS) delete template[key];
  }
  const zone = (await get(org)).data()?.["timezone"];
  // The client of the inspected site, copied onto an approved report so its
  // client viewers can read it (see docs/reports/client-viewer.md).
  const siteId = data["siteId"];
  const site = typeof siteId === "string" && siteId.length > 0 ? (await get(org.collection("sites").doc(siteId))).data() : undefined;
  const clientId = site?.["clientId"];
  const events = await query(ref.collection("events"));
  return {
    inspection: {
      status: String(data["status"]),
      assignees: Array.isArray(data["assignees"]) ? data["assignees"].map(String) : [],
      templateId,
      templateVersion,
      completedOn: typeof completedOn === "string" ? completedOn : null,
      revision: typeof revision === "number" ? revision : null,
      scoring: data["scoring"] ?? null,
      assetId: typeof data["assetId"] === "string" ? data["assetId"] : null,
      report: storedReportRef(data["report"]),
    },
    template,
    timezone: typeof zone === "string" ? zone : null,
    events: events.docs.map((doc) => ({ id: doc.id, data: plain(doc.data()) })),
    clientId: typeof clientId === "string" && clientId.length > 0 ? clientId : null,
  };
}

function storedReportRef(value: unknown): NonNullable<ReportSource["inspection"]["report"]> | null {
  if (typeof value !== "object" || value === null) return null;
  const report = value as Record<string, unknown>;
  return {
    reportId: String(report["reportId"]),
    draftId: String(report["draftId"]),
    sha256: String(report["sha256"]),
    pdfPath: String(report["pdfPath"]),
  };
}

function toApprovedDraft(id: string, data: DocumentData | undefined): ApprovedDraft | null {
  if (data === undefined) return null;
  const decision = data["decision"] as Record<string, unknown> | null | undefined;
  return {
    draftId: id,
    inspectionId: String(data["inspectionId"]),
    status: String(data["status"]),
    factsDigest: String(data["factsDigest"]),
    approvedContent: (data["approvedContent"] ?? null) as ReportDraftContent | null,
    model: String(data["model"]),
    promptVersion: String(data["promptVersion"]),
    edited: typeof decision === "object" && decision !== null && decision["edited"] === true,
  };
}

function toDraft(id: string, data: DocumentData | undefined): StoredDraft | null {
  if (data === undefined) return null;
  const status = STATUSES.includes(data["status"]) ? (data["status"] as DraftStatus) : "invalid";
  const decision = data["decision"] as Record<string, unknown> | null | undefined;
  return {
    draftId: id,
    inspectionId: String(data["inspectionId"]),
    status,
    content: (data["content"] ?? null) as ReportDraftContent | null,
    factsDigest: String(data["factsDigest"]),
    decision:
      typeof decision === "object" && decision !== null
        ? {
            decision: decision["decision"] === "approve" ? "approve" : "reject",
            by: String(decision["by"]),
            note: typeof decision["note"] === "string" ? decision["note"] : null,
            edited: decision["edited"] === true,
            digest: String(decision["digest"]),
          }
        : null,
  };
}

/** `ReportDraftStore` backed by Firestore through the Admin SDK. */
export function adminReportDraftStore(): ReportDraftStore {
  ensureAdminApp();
  const db = getFirestore();
  const drafts = (orgId: string) => db.collection(`orgs/${orgId}/ai_drafts`);
  return {
    source: (orgId, inspectionId) =>
      readSource(db, (ref) => ref.get(), (q) => q.get(), orgId, inspectionId),
    async draft(orgId, draftId) {
      return toDraft(draftId, (await drafts(orgId).doc(draftId).get()).data());
    },
    async create(orgId, draft) {
      try {
        await drafts(orgId).doc(draft.draftId).create({
          ...draft,
          decision: null,
          approvedContent: null,
          createdAt: FieldValue.serverTimestamp(),
        });
        return true;
      } catch (error) {
        // ALREADY_EXISTS: a concurrent request stored the same draft.
        if ((error as { code?: unknown }).code === 6) return false;
        throw error;
      }
    },
    reserveModelCall(orgId, day, limit) {
      const ref = db.doc(`orgs/${orgId}/ai_usage/${day}`);
      return db.runTransaction(async (t: Transaction) => {
        const reservation = reserveFrom((await t.get(ref)).get("reportDraftCalls"), limit);
        if (reservation.allowed) {
          t.set(ref, { reportDraftCalls: reservation.used, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
        }
        return reservation;
      });
    },
    review(orgId, draftId, fn) {
      const ref = drafts(orgId).doc(draftId);
      return db.runTransaction((t: Transaction) =>
        fn({
          draft: async () => toDraft(draftId, (await t.get(ref)).data()),
          source: (inspectionId) => readSource(db, (r) => t.get(r), (q) => t.get(q), orgId, inspectionId),
          decide(update) {
            const decision: DraftDecision & { decidedAt: FieldValue } = {
              ...update.decision,
              decidedAt: FieldValue.serverTimestamp(),
            };
            t.update(ref, { status: update.status, decision, approvedContent: update.approvedContent });
          },
        }),
      );
    },
  };
}

/**
 * `ApprovedReportStore` on Firestore and Cloud Storage through the Admin
 * SDK. PDFs go to the photo bucket, under the inspection's folder.
 */
export function adminApprovedReportStore(bucketName?: string): ApprovedReportStore {
  ensureAdminApp();
  const db = getFirestore();
  const bucket = getStorage().bucket(bucketName);
  const draftRef = (orgId: string, draftId: string) => db.doc(`orgs/${orgId}/ai_drafts/${draftId}`);
  return {
    async draft(orgId, draftId) {
      return toApprovedDraft(draftId, (await draftRef(orgId, draftId).get()).data());
    },
    source: (orgId, inspectionId) => readSource(db, (ref) => ref.get(), (q) => q.get(), orgId, inspectionId),
    async savePdf(path, bytes) {
      await bucket.file(path).save(bytes, {
        resumable: false,
        contentType: "application/pdf",
        metadata: { cacheControl: "private, max-age=86400" },
      });
    },
    approve(orgId, draftId, fn) {
      const ref = draftRef(orgId, draftId);
      return db.runTransaction((t: Transaction) =>
        fn({
          draft: async () => toApprovedDraft(draftId, (await t.get(ref)).data()),
          source: (inspectionId) => readSource(db, (r) => t.get(r), (q) => t.get(q), orgId, inspectionId),
          approve(report) {
            const approvedAt = FieldValue.serverTimestamp();
            const { reportId, draftId: fromDraft, sha256, pdfPath } = report;
            t.create(db.doc(`orgs/${orgId}/reports/${reportId}`), { ...report, approvedAt });
            t.update(db.doc(`orgs/${orgId}/inspections/${report.inspectionId}`), {
              status: "approved",
              report: { reportId, draftId: fromDraft, sha256, pdfPath },
              approvedBy: report.approvedBy,
              approvedAt,
            });
            t.update(ref, { report: { reportId, sha256 } });
          },
        }),
      );
    },
  };
}
