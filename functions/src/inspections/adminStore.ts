import { getApps, initializeApp } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";
import { FieldValue, Timestamp, getFirestore } from "firebase-admin/firestore";

import type { AssignmentStore } from "./assignInspection.js";

/** `AssignmentStore` backed by Firebase Auth and Firestore through the Admin SDK. */
export function adminAssignmentStore(): AssignmentStore {
  if (getApps().length === 0) initializeApp();
  const db = getFirestore();
  const auth = getAuth();
  return {
    async userClaims(uid) {
      try {
        const user = await auth.getUser(uid);
        return { ...(user.customClaims ?? {}) };
      } catch (error) {
        if ((error as { code?: string }).code === "auth/user-not-found") return null;
        throw error;
      }
    },
    transaction(orgId, inspectionId, fn) {
      const org = db.doc(`orgs/${orgId}`);
      const ref = org.collection("inspections").doc(inspectionId);
      return db.runTransaction((t) =>
        fn({
          async asset(assetId) {
            const snap = await t.get(org.collection("assets").doc(assetId));
            const data = snap.data();
            if (data === undefined || typeof data["siteId"] !== "string" || typeof data["type"] !== "string") return null;
            return { siteId: data["siteId"], type: data["type"] };
          },
          async latestTemplateVersion(templateId) {
            const snap = await t.get(org.collection("templates").doc(templateId));
            const latest = snap.data()?.["latestVersion"];
            return typeof latest === "number" && latest >= 1 ? latest : null;
          },
          async templateAssetType(templateId, version) {
            const snap = await t.get(org.collection("templates").doc(templateId).collection("versions").doc(String(version)));
            const assetType = snap.data()?.["assetType"];
            return typeof assetType === "string" ? assetType : null;
          },
          async existing() {
            const snap = await t.get(ref);
            const data = snap.data();
            if (data === undefined) return null;
            return { requestHash: String(data["requestHash"]), templateVersion: Number(data["templateVersion"]) };
          },
          create(inspection) {
            t.create(ref, {
              ...inspection,
              dueAt: Timestamp.fromDate(inspection.dueAt),
              createdAt: FieldValue.serverTimestamp(),
            });
          },
        }),
      );
    },
  };
}
