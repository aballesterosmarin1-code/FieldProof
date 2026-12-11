import { getFirestore, FieldValue } from "firebase-admin/firestore";
import { getStorage } from "firebase-admin/storage";

import { ensureAdminApp } from "../adminApp.js";
import type { PhotoStore } from "./acceptPhoto.js";

const ALREADY_EXISTS = 6;
const NOT_FOUND = 404;

function code(error: unknown): unknown {
  return typeof error === "object" && error !== null ? (error as { code?: unknown }).code : undefined;
}

/** `PhotoStore` on Cloud Storage and Firestore through the Admin SDK. */
export function adminPhotoStore(bucketName?: string): PhotoStore {
  ensureAdminApp();
  const db = getFirestore();
  const bucket = getStorage().bucket(bucketName);
  const photoRef = (orgId: string, inspectionId: string, photoId: string) =>
    db.doc(`orgs/${orgId}/inspections/${inspectionId}/photos/${photoId}`);
  return {
    async download(path) {
      try {
        const [bytes] = await bucket.file(path).download();
        return bytes;
      } catch (error) {
        if (code(error) === NOT_FOUND) return null;
        throw error;
      }
    },
    async save(path, bytes) {
      await bucket.file(path).save(bytes, {
        resumable: false,
        contentType: "image/jpeg",
        metadata: { cacheControl: "private, max-age=86400" },
      });
    },
    async remove(path) {
      await bucket.file(path).delete({ ignoreNotFound: true });
    },
    async inspection(orgId, inspectionId) {
      const data = (await db.doc(`orgs/${orgId}/inspections/${inspectionId}`).get()).data();
      if (data === undefined) return null;
      const assignees = Array.isArray(data["assignees"]) ? data["assignees"].filter((a) => typeof a === "string") : [];
      return { status: String(data["status"]), assignees };
    },
    async photoExists(orgId, inspectionId, photoId) {
      return (await photoRef(orgId, inspectionId, photoId).get()).exists;
    },
    async createPhoto(orgId, inspectionId, photoId, doc) {
      try {
        await photoRef(orgId, inspectionId, photoId).create({ ...doc, processedAt: FieldValue.serverTimestamp() });
        return true;
      } catch (error) {
        if (code(error) === ALREADY_EXISTS) return false;
        throw error;
      }
    },
  };
}
