import { HttpsError, type CallableRequest } from "firebase-functions/v2/https";

import { readClaims } from "../claims/roles.js";
import { foldEvents, type RawEvent } from "../fold/foldEvents.js";
import { localDateIn } from "../scoring/localDate.js";
import { scoreInspection, type ScoreResult } from "../scoring/score.js";
import { parseTemplate, TemplateValidationError } from "../scoring/template.js";

/** Payload of the `submitInspection` callable. */
export interface SubmitInspectionRequest {
  inspectionId: string;
  /**
   * The inspection revision the technician reviewed before submitting. The
   * server refuses (`stale_revision`) when the log has moved on since, so
   * nobody submits answers they have not seen.
   */
  revision: number;
}

export interface SubmitInspectionResponse {
  status: "submitted";
  revision: number;
  result: ScoreResult["result"];
  reinspectionDue: string | null;
  /** False when the inspection had already been submitted at this revision (a retry). */
  created: boolean;
}

/** Reasons in `HttpsError.details.reason`, for the apps to explain. */
export type SubmitRefusal =
  | "inspection_not_found"
  | "inspection_closed"
  | "already_submitted"
  | "template_unavailable"
  | "stale_revision"
  | "open_conflicts"
  | "incomplete";

/** What the submission stores on the inspection, besides the status and server timestamp. */
export interface SubmissionRecord {
  submittedBy: string;
  /** The revision that was submitted (= number of events in the log). */
  revision: number;
  /** `fold.digest` of the log as submitted. */
  foldDigest: string;
  /** Org-local date of the submission, the completion date for scoring. */
  completedOn: string;
  /** Accepted photos that counted, sorted by ID. */
  photoIds: string[];
  /** Authoritative scoring with accepted photos. */
  scoring: ScoreResult;
}

/** The stored inspection, as far as submitting needs it. */
export interface SubmissionTarget {
  status: string;
  templateId: string;
  templateVersion: number;
  assignees: string[];
  /** Set once submitted. */
  submission: { revision: number; result: ScoreResult["result"]; reinspectionDue: string | null } | null;
}

/**
 * Data access for the callable. The Admin SDK implementation runs
 * `transaction` as a Firestore transaction that reads the whole event log
 * and the accepted photos, so a concurrent event or fold makes it retry.
 */
export interface SubmissionStore {
  transaction<T>(orgId: string, inspectionId: string, fn: (tx: SubmissionTx) => Promise<T>): Promise<T>;
}

export interface SubmissionTx {
  inspection(): Promise<SubmissionTarget | null>;
  /** The stored template version without server fields, or null. */
  templateVersion(templateId: string, version: number): Promise<unknown>;
  orgTimezone(): Promise<string | null>;
  events(): Promise<RawEvent[]>;
  /** Photos the server accepted for this inspection. */
  acceptedPhotos(): Promise<{ photoId: string; questionId: string }[]>;
  /** Sets the status to `submitted` with the record; the store adds `submittedAt`. */
  submit(record: SubmissionRecord): void;
}

const REQUEST_KEYS = ["inspectionId", "revision"];
const DOC_ID_PATTERN = /^[A-Za-z0-9_-]{1,128}$/;
const OPEN_STATUSES = ["assigned", "in_progress"];
const MAX_REVISION = 1_000_000;

function refuse(
  code: "not-found" | "failed-precondition",
  reason: SubmitRefusal,
  message: string,
  extra: Record<string, unknown> = {},
) {
  return new HttpsError(code, message, { reason, ...extra });
}

/** Validates the untrusted payload's shape. */
export function parseSubmitRequest(data: unknown): SubmitInspectionRequest {
  if (typeof data !== "object" || data === null || Array.isArray(data)) {
    throw new HttpsError("invalid-argument", "Expected an object.");
  }
  const record = data as Record<string, unknown>;
  const unknownKeys = Object.keys(record).filter((key) => !REQUEST_KEYS.includes(key));
  if (unknownKeys.length > 0) {
    throw new HttpsError("invalid-argument", `Unexpected field(s): ${unknownKeys.sort().join(", ")}.`);
  }
  const { inspectionId, revision } = record;
  if (typeof inspectionId !== "string" || !DOC_ID_PATTERN.test(inspectionId)) {
    throw new HttpsError("invalid-argument", "inspectionId must be a document ID.");
  }
  if (typeof revision !== "number" || !Number.isInteger(revision) || revision < 1 || revision > MAX_REVISION) {
    throw new HttpsError("invalid-argument", "revision must be a positive integer.");
  }
  return { inspectionId, revision };
}

function safeLocalDate(instant: Date, timeZone: string): string {
  try {
    return localDateIn(instant, timeZone);
  } catch {
    return localDateIn(instant, "UTC");
  }
}

/**
 * Submits an inspection for supervisor review.
 *
 * Assigned technicians only; the org comes from the caller's token, and an
 * inspection of another org, or one the caller is not assigned to, is
 * simply not found.
 *
 * The server does not trust the stored preview: inside one transaction it
 * folds the full event log again, adds the photos the photo pipeline
 * accepted and scores the result with the authoritative engine, dated in
 * the org's timezone on the day of submission. It refuses when
 *
 * - the log has moved past the revision the technician reviewed
 *   (`stale_revision`, with the current revision),
 * - a sync conflict is still open (`open_conflicts`), or
 * - a required answer or photo is missing (`incomplete`, with the
 *   question IDs).
 *
 * Idempotent: a retry at the revision that was submitted, by any assignee,
 * gets the stored outcome back (`created: false`); a submission at another
 * revision is refused as `already_submitted`. Once submitted, the rules
 * accept no new events and the fold leaves the inspection alone.
 */
export async function submitInspection(
  request: Pick<CallableRequest<unknown>, "auth" | "data">,
  store: SubmissionStore,
  now: () => Date = () => new Date(),
): Promise<SubmitInspectionResponse> {
  if (request.auth == null) {
    throw new HttpsError("unauthenticated", "Sign in to submit inspections.");
  }
  const caller = readClaims(request.auth.token as Record<string, unknown>);
  if (caller === null || caller.role !== "technician") {
    throw new HttpsError("permission-denied", "Only assigned technicians can submit inspections.");
  }
  const input = parseSubmitRequest(request.data);
  const uid = request.auth.uid;

  return store.transaction(caller.org_id, input.inspectionId, async (tx) => {
    const inspection = await tx.inspection();
    if (inspection === null || !inspection.assignees.includes(uid)) {
      throw refuse("not-found", "inspection_not_found", "No such inspection assigned to you.");
    }

    if (inspection.submission !== null) {
      const submitted = inspection.submission;
      if (submitted.revision !== input.revision) {
        throw refuse("failed-precondition", "already_submitted", "This inspection was already submitted.", {
          revision: submitted.revision,
        });
      }
      return {
        status: "submitted",
        revision: submitted.revision,
        result: submitted.result,
        reinspectionDue: submitted.reinspectionDue,
        created: false,
      };
    }
    if (!OPEN_STATUSES.includes(inspection.status)) {
      throw refuse("failed-precondition", "inspection_closed", "This inspection is no longer open.", {
        status: inspection.status,
      });
    }

    let template;
    try {
      template = parseTemplate(await tx.templateVersion(inspection.templateId, inspection.templateVersion));
    } catch (error) {
      if (!(error instanceof TemplateValidationError)) throw error;
      throw refuse("failed-precondition", "template_unavailable", "The inspection's checklist cannot be loaded.");
    }
    const timeZone = (await tx.orgTimezone()) ?? "UTC";
    const folded = foldEvents(inspection, template, timeZone, await tx.events());

    if (folded.revision !== input.revision) {
      throw refuse("failed-precondition", "stale_revision", "New answers arrived since you reviewed this inspection.", {
        revision: folded.revision,
      });
    }
    if (folded.openConflicts > 0) {
      throw refuse("failed-precondition", "open_conflicts", "A supervisor must resolve the open conflicts first.", {
        openConflicts: folded.openConflicts,
      });
    }

    const photos = (await tx.acceptedPhotos()).sort((a, b) => (a.photoId < b.photoId ? -1 : a.photoId > b.photoId ? 1 : 0));
    const completedOn = safeLocalDate(now(), timeZone);
    const scoring = scoreInspection(template, {
      answers: Object.fromEntries(Object.entries(folded.answers).map(([id, answer]) => [id, answer.value])),
      photos: [...new Set(photos.map((photo) => photo.questionId))].sort(),
      completedOn,
    });
    if (scoring.result === "incomplete") {
      throw refuse("failed-precondition", "incomplete", "Required answers or photos are missing.", {
        missingRequired: scoring.missingRequired,
        missingPhotos: scoring.missingPhotos,
      });
    }

    tx.submit({
      submittedBy: uid,
      revision: folded.revision,
      foldDigest: folded.digest,
      completedOn,
      photoIds: photos.map((photo) => photo.photoId),
      scoring,
    });
    return {
      status: "submitted",
      revision: folded.revision,
      result: scoring.result,
      reinspectionDue: scoring.reinspectionDue,
      created: true,
    };
  });
}
