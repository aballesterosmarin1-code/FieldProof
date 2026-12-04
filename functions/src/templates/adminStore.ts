import { getApps, initializeApp } from "firebase-admin/app";
import { FieldValue, getFirestore } from "firebase-admin/firestore";

import type { TemplateVersion } from "../scoring/template.js";
import type { TemplateHead, TemplateStore } from "./publishTemplateVersion.js";

/** Fields the server adds to a stored version; not part of the template. */
const SERVER_FIELDS = ["publishedAt", "publishedBy"];

/** `TemplateStore` backed by Firestore through the Admin SDK. */
export function adminTemplateStore(): TemplateStore {
  if (getApps().length === 0) initializeApp();
  const db = getFirestore();
  return {
    transaction(orgId, templateId, fn) {
      const headRef = db.doc(`orgs/${orgId}/templates/${templateId}`);
      return db.runTransaction((t) =>
        fn({
          async head() {
            const snap = await t.get(headRef);
            if (!snap.exists) return null;
            const data = snap.data()!;
            return {
              title: data["title"],
              assetType: data["assetType"],
              latestVersion: data["latestVersion"],
            } as TemplateHead;
          },
          async version(version) {
            const snap = await t.get(headRef.collection("versions").doc(String(version)));
            if (!snap.exists) return null;
            const data = { ...snap.data()! };
            for (const key of SERVER_FIELDS) delete data[key];
            return data as TemplateVersion;
          },
          publish({ head, version, publishedBy }) {
            // `create` fails if the document exists: a version is never overwritten.
            t.create(headRef.collection("versions").doc(String(version.version)), {
              ...version,
              publishedAt: FieldValue.serverTimestamp(),
              publishedBy,
            });
            t.set(headRef, { ...head, updatedAt: FieldValue.serverTimestamp() });
          },
        }),
      );
    },
  };
}
