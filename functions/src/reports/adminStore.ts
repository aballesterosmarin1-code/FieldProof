import { FieldValue, getFirestore, type DocumentData, type Firestore, type Transaction } from "firebase-admin/firestore";

import { ensureAdminApp } from "../adminApp.js";
import { plain, TEMPLATE_SERVER_FIELDS } from "../fold/adminStore.js";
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
    },
    template,
    timezone: typeof zone === "string" ? zone : null,
    events: events.docs.map((doc) => ({ id: doc.id, data: plain(doc.data()) })),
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
