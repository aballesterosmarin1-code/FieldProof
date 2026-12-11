import { FieldValue, getFirestore } from "firebase-admin/firestore";

import { ensureAdminApp } from "../adminApp.js";
import { plain, TEMPLATE_SERVER_FIELDS } from "../fold/adminStore.js";
import type { SubmissionStore, SubmissionTarget } from "./submitInspection.js";

const RESULTS = ["pass", "pass_with_findings", "fail", "incomplete"];

/** `SubmissionStore` backed by Firestore through the Admin SDK. */
export function adminSubmissionStore(): SubmissionStore {
  ensureAdminApp();
  const db = getFirestore();
  return {
    transaction(orgId, inspectionId, fn) {
      const org = db.doc(`orgs/${orgId}`);
      const ref = org.collection("inspections").doc(inspectionId);
      return db.runTransaction((t) =>
        fn({
          async inspection() {
            const data = (await t.get(ref)).data();
            if (data === undefined) return null;
            const stored = data["submission"] as Record<string, unknown> | undefined;
            let submission: SubmissionTarget["submission"] = null;
            if (typeof stored === "object" && stored !== null && typeof stored["revision"] === "number") {
              const result = String(data["result"]);
              const due = data["reinspectionDue"];
              submission = {
                revision: stored["revision"],
                result: (RESULTS.includes(result) ? result : "incomplete") as never,
                reinspectionDue: typeof due === "string" ? due : null,
              };
            }
            return {
              status: String(data["status"]),
              templateId: String(data["templateId"]),
              templateVersion: Number(data["templateVersion"]),
              assignees: Array.isArray(data["assignees"]) ? data["assignees"].map(String) : [],
              submission,
            };
          },
          async templateVersion(templateId, version) {
            const snap = await t.get(org.collection("templates").doc(templateId).collection("versions").doc(String(version)));
            if (!snap.exists) return null;
            const data = { ...snap.data()! };
            for (const key of TEMPLATE_SERVER_FIELDS) delete data[key];
            return data;
          },
          async orgTimezone() {
            const zone = (await t.get(org)).data()?.["timezone"];
            return typeof zone === "string" ? zone : null;
          },
          async events() {
            const snap = await t.get(ref.collection("events"));
            return snap.docs.map((doc) => ({ id: doc.id, data: plain(doc.data()) }));
          },
          async acceptedPhotos() {
            const snap = await t.get(ref.collection("photos").where("status", "==", "accepted"));
            return snap.docs
              .filter((doc) => typeof doc.data()["questionId"] === "string")
              .map((doc) => ({ photoId: doc.id, questionId: String(doc.data()["questionId"]) }));
          },
          submit(record) {
            const { scoring, ...submission } = record;
            t.update(ref, {
              status: "submitted",
              result: scoring.result,
              score: scoring.score,
              scoring,
              reinspectionDue: scoring.reinspectionDue,
              submitBlockers: [],
              submittedBy: record.submittedBy,
              submittedAt: FieldValue.serverTimestamp(),
              submission: { ...submission, submittedAt: FieldValue.serverTimestamp() },
            });
          },
        }),
      );
    },
  };
}
