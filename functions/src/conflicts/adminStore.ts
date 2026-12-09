import { FieldValue, getFirestore } from "firebase-admin/firestore";

import { ensureAdminApp } from "../adminApp.js";
import type { ConflictStore, StoredConflict } from "./resolveConflict.js";

function isValue(value: unknown): value is boolean | number | string {
  return typeof value === "boolean" || typeof value === "number" || typeof value === "string";
}

/** `ConflictStore` backed by Firestore through the Admin SDK. */
export function adminConflictStore(): ConflictStore {
  ensureAdminApp();
  const db = getFirestore();
  return {
    transaction(orgId, inspectionId, conflictId, fn) {
      const ref = db.doc(`orgs/${orgId}/inspections/${inspectionId}`);
      const marker = ref.collection("resolutions").doc(conflictId);
      return db.runTransaction((t) =>
        fn({
          async inspection() {
            const data = (await t.get(ref)).data();
            if (data === undefined) return null;
            const revision = data["revision"];
            return {
              status: String(data["status"]),
              revision: typeof revision === "number" && Number.isInteger(revision) && revision >= 0 ? revision : 0,
            };
          },
          async conflict() {
            const data = (await t.get(ref.collection("conflicts").doc(conflictId))).data();
            if (data === undefined) return null;
            const candidates: StoredConflict["candidates"] = [];
            for (const c of Array.isArray(data["candidates"]) ? data["candidates"] : []) {
              const candidate = c as Record<string, unknown>;
              if (typeof candidate["eventId"] === "string" && isValue(candidate["value"])) {
                candidates.push({
                  eventId: candidate["eventId"],
                  authorUid: String(candidate["authorUid"]),
                  value: candidate["value"],
                });
              }
            }
            return {
              questionId: String(data["questionId"]),
              status: String(data["status"]),
              digest: String(data["digest"]),
              candidates,
            };
          },
          async resolution() {
            const data = (await t.get(marker)).data();
            if (data === undefined || !isValue(data["value"])) return null;
            return {
              eventId: String(data["eventId"]),
              candidateEventId: String(data["candidateEventId"]),
              value: data["value"],
              resolvedBy: String(data["resolvedBy"]),
            };
          },
          create(eventId, event, resolution) {
            const now = FieldValue.serverTimestamp();
            t.create(ref.collection("events").doc(eventId), { ...event, clientCreatedAt: now, receivedAt: now });
            t.create(marker, { ...resolution, resolvedAt: now });
          },
        }),
      );
    },
  };
}
