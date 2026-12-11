import { processPhoto, type PhotoRejection } from "./processPhoto.js";

/**
 * Where devices upload photos. The Storage rules let an assigned technician
 * create an object here once; nobody can read it, and this function removes
 * it after processing. The photo ID is the device's ULID, so a retried
 * upload of the same photo lands on the same path.
 *
 * Org IDs follow `ORG_ID_PATTERN` and inspection IDs are plain tokens, so
 * object names with `.`/`..` segments, encoded slashes or other characters
 * never reach a Firestore or Storage path built from them; such objects are
 * ignored (the rules never let a client create them).
 */
export const UPLOAD_PATH =
  /^orgs\/([a-z0-9][a-z0-9-]{1,38}[a-z0-9])\/inspections\/([A-Za-z0-9_-]{1,128})\/uploads\/([0-7][0-9A-HJKMNP-TV-Z]{25})$/;

/** Paths of an accepted photo and its thumbnail, readable per the rules. */
export function photoPaths(orgId: string, inspectionId: string, photoId: string) {
  const base = `orgs/${orgId}/inspections/${inspectionId}/photos/${photoId}`;
  return { photo: `${base}/photo.jpg`, thumb: `${base}/thumb.jpg` };
}

/** Reasons an upload is refused, beyond the image checks. */
export type UploadRejection =
  | PhotoRejection
  | "bad_metadata"
  | "inspection_not_found"
  | "inspection_closed"
  | "not_assigned";

/** The Firestore photo document, without the server timestamp the store adds. */
export type PhotoDoc =
  | {
      status: "accepted";
      questionId: string;
      uploadedBy: string;
      uploadedAt: string | null;
      photoPath: string;
      thumbPath: string;
      width: number;
      height: number;
      bytes: number;
      sha256: string;
      thumbWidth: number;
      thumbHeight: number;
      reason: null;
    }
  | {
      status: "rejected";
      questionId: string | null;
      uploadedBy: string | null;
      uploadedAt: string | null;
      reason: UploadRejection;
    };

/** Data access for the trigger; the Admin SDK version is in `adminStore.ts`. */
export interface PhotoStore {
  /** The uploaded object's bytes, or null when it is gone (already processed). */
  download(path: string): Promise<Buffer | null>;
  /** Writes a processed JPEG. Overwriting with the same output is harmless. */
  save(path: string, bytes: Buffer): Promise<void>;
  /** Deletes an object; a missing object is not an error. */
  remove(path: string): Promise<void>;
  inspection(orgId: string, inspectionId: string): Promise<{ status: string; assignees: string[] } | null>;
  /** Whether the photo document exists already (the upload was processed). */
  photoExists(orgId: string, inspectionId: string, photoId: string): Promise<boolean>;
  /** Creates the photo document; false when it already existed. */
  createPhoto(orgId: string, inspectionId: string, photoId: string, doc: PhotoDoc): Promise<boolean>;
}

/** The finalized object as the Storage trigger reports it. */
export interface UploadedObject {
  name: string;
  metadata?: Record<string, string> | undefined;
  timeCreated?: string | undefined;
}

export type AcceptOutcome =
  | { outcome: "accepted"; orgId: string; inspectionId: string; photoId: string }
  | { outcome: "rejected"; orgId: string; inspectionId: string; photoId: string; reason: UploadRejection }
  | { outcome: "duplicate"; orgId: string; inspectionId: string; photoId: string }
  | { outcome: "ignored" };

const OPEN_STATUSES = new Set(["assigned", "in_progress"]);
const QUESTION_ID = /^[A-Za-z0-9_-]{1,64}$/;
const UID = /^[A-Za-z0-9_-]{1,128}$/;

/**
 * Processes one finalized upload: validates it, strips all metadata by
 * re-encoding, stores the photo and a thumbnail, records the outcome in
 * `photos/{photoId}` and deletes the upload.
 *
 * Idempotent: Storage triggers are delivered at least once, so a photo
 * whose document exists, or whose upload is already gone, is skipped. The
 * document is created last; a crash before that leaves the upload in place
 * and the redelivery repeats the same work.
 */
export async function acceptPhoto(store: PhotoStore, object: UploadedObject): Promise<AcceptOutcome> {
  const match = UPLOAD_PATH.exec(object.name);
  if (match === null) return { outcome: "ignored" };
  const [, orgId, inspectionId, photoId] = match as unknown as [string, string, string, string];
  const ids = { orgId, inspectionId, photoId };

  if (await store.photoExists(orgId, inspectionId, photoId)) {
    await store.remove(object.name);
    return { outcome: "duplicate", ...ids };
  }

  const questionId = object.metadata?.["questionId"];
  const uploadedBy = object.metadata?.["uploadedBy"];
  const uploadedAt = object.timeCreated ?? null;
  const reject = async (reason: UploadRejection): Promise<AcceptOutcome> => {
    const created = await store.createPhoto(orgId, inspectionId, photoId, {
      status: "rejected",
      questionId: questionId !== undefined && QUESTION_ID.test(questionId) ? questionId : null,
      uploadedBy: uploadedBy !== undefined && UID.test(uploadedBy) ? uploadedBy : null,
      uploadedAt,
      reason,
    });
    await store.remove(object.name);
    return created ? { outcome: "rejected", ...ids, reason } : { outcome: "duplicate", ...ids };
  };

  if (questionId === undefined || !QUESTION_ID.test(questionId) || uploadedBy === undefined || !UID.test(uploadedBy)) {
    return reject("bad_metadata");
  }
  const inspection = await store.inspection(orgId, inspectionId);
  if (inspection === null) return reject("inspection_not_found");
  // The rules checked both at upload time; an inspection submitted or
  // reassigned since then no longer takes the photo.
  if (!OPEN_STATUSES.has(inspection.status)) return reject("inspection_closed");
  if (!inspection.assignees.includes(uploadedBy)) return reject("not_assigned");

  const bytes = await store.download(object.name);
  if (bytes === null) return { outcome: "duplicate", ...ids };
  const result = await processPhoto(bytes);
  if (!result.ok) return reject(result.reason);

  const paths = photoPaths(orgId, inspectionId, photoId);
  await store.save(paths.photo, result.photo.bytes);
  await store.save(paths.thumb, result.thumb.bytes);
  const created = await store.createPhoto(orgId, inspectionId, photoId, {
    status: "accepted",
    questionId,
    uploadedBy,
    uploadedAt,
    photoPath: paths.photo,
    thumbPath: paths.thumb,
    width: result.photo.width,
    height: result.photo.height,
    bytes: result.photo.bytes.length,
    sha256: result.photo.sha256,
    thumbWidth: result.thumb.width,
    thumbHeight: result.thumb.height,
    reason: null,
  });
  await store.remove(object.name);
  return created ? { outcome: "accepted", ...ids } : { outcome: "duplicate", ...ids };
}
