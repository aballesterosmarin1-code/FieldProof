import { FieldValue, Timestamp, getFirestore } from "firebase-admin/firestore";

import { ensureAdminApp } from "../adminApp.js";
import type { FoldStore } from "./foldInspection.js";
import { FOLD_VERSION } from "./foldEvents.js";

/** Fields the server adds to a stored template version; not part of the template. */
export const TEMPLATE_SERVER_FIELDS = ["publishedAt", "publishedBy"];

/** Firestore timestamps become `Date`s; everything else is passed through. */
export function plain(data: Record<string, unknown>): Record<string, unknown> {
  return Object.fromEntries(
    Object.entries(data).map(([key, value]) => [key, value instanceof Timestamp ? value.toDate() : value]),
  );
}

/** `FoldStore` backed by Firestore through the Admin SDK. */
export function adminFoldStore(): FoldStore {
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
            const fold = data["fold"] as { digest?: unknown } | undefined;
            const conflicts = data["conflicts"];
            const conflictDigests: Record<string, string> = {};
            if (typeof conflicts === "object" && conflicts !== null) {
              for (const [id, summary] of Object.entries(conflicts as Record<string, { digest?: unknown }>)) {
                if (typeof summary?.digest === "string") conflictDigests[id] = summary.digest;
              }
            }
            return {
              status: String(data["status"]),
              templateId: String(data["templateId"]),
              templateVersion: Number(data["templateVersion"]),
              assignees: Array.isArray(data["assignees"]) ? data["assignees"].map(String) : [],
              foldDigest: typeof fold?.digest === "string" ? fold.digest : null,
              conflictDigests,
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
            // Read inside the transaction: a concurrent fold that commits
            // first makes this one retry with the newer log.
            const snap = await t.get(ref.collection("events"));
            return snap.docs.map((doc) => ({ id: doc.id, data: plain(doc.data()) }));
          },
          write(state) {
            const { digest, ignoredEvents, lastEventId, conflicts, ...fields } = state;
            t.update(ref, {
              ...fields,
              // A summary without answer values; the documents hold the candidates.
              conflicts: Object.fromEntries(
                conflicts.map((c) => [c.conflictId, { questionId: c.questionId, status: c.status, digest: c.digest }]),
              ),
              fold: {
                version: FOLD_VERSION,
                digest,
                eventCount: state.revision,
                lastEventId,
                ignoredEvents,
                foldedAt: FieldValue.serverTimestamp(),
              },
            });
          },
          writeConflict(conflict) {
            const { digest, ...content } = conflict;
            t.set(ref.collection("conflicts").doc(conflict.conflictId), {
              ...content,
              inspectionId,
              digest,
              foldVersion: FOLD_VERSION,
              updatedAt: FieldValue.serverTimestamp(),
            });
          },
          withdrawConflict(conflictId) {
            t.set(
              ref.collection("conflicts").doc(conflictId),
              { status: "withdrawn", updatedAt: FieldValue.serverTimestamp() },
              { merge: true },
            );
          },
        }),
      );
    },
  };
}
