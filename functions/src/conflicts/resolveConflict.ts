import { HttpsError, type CallableRequest } from "firebase-functions/v2/https";

import { readClaims } from "../claims/roles.js";
import { newUlid } from "./ulid.js";

/** Payload of the `resolveConflict` callable. */
export interface ResolveConflictRequest {
  inspectionId: string;
  conflictId: string;
  /** The candidate answer whose value the supervisor chose. */
  candidateEventId: string;
  /**
   * `digest` of the conflict document the resolver showed. A conflict that
   * changed since (a technician joined or changed their answer) is refused
   * as `stale_conflict`, so nobody decides on candidates they never saw.
   */
  conflictDigest: string;
}

export interface ResolveConflictResponse {
  /** ID of the resolution event; the fold applies it like any other event. */
  eventId: string;
  value: boolean | number | string;
  /** False when this conflict was already resolved the same way (a retry). */
  created: boolean;
}

/** Reasons in `HttpsError.details.reason`, for the console to explain. */
export type ResolveRefusal =
  | "inspection_not_found"
  | "inspection_closed"
  | "conflict_not_found"
  | "conflict_not_open"
  | "stale_conflict"
  | "unknown_candidate"
  | "already_resolved";

/** The stored conflict document, as far as resolving needs it. */
export interface StoredConflict {
  questionId: string;
  status: string;
  digest: string;
  candidates: { eventId: string; authorUid: string; value: boolean | number | string }[];
}

/** The marker kept per resolved conflict, at `resolutions/{conflictId}`. */
export interface StoredResolution {
  eventId: string;
  candidateEventId: string;
  value: boolean | number | string;
  resolvedBy: string;
}

/** The resolution event, as stored (the store adds the server timestamps). */
export interface ResolutionEvent {
  type: "resolution";
  questionId: string;
  conflictId: string;
  candidateEventId: string;
  value: boolean | number | string;
  authorUid: string;
  deviceId: null;
  /** The inspection revision the supervisor decided at. */
  baseRevision: number;
}

/**
 * Data access for the callable. The Admin SDK implementation runs
 * `transaction` as a Firestore transaction; tests use a fake.
 */
export interface ConflictStore {
  transaction<T>(
    orgId: string,
    inspectionId: string,
    conflictId: string,
    fn: (tx: ConflictTx) => Promise<T>,
  ): Promise<T>;
}

export interface ConflictTx {
  inspection(): Promise<{ status: string; revision: number } | null>;
  conflict(): Promise<StoredConflict | null>;
  resolution(): Promise<StoredResolution | null>;
  /** Creates the event and the marker; fails the transaction if either exists. */
  create(eventId: string, event: ResolutionEvent, marker: StoredResolution): void;
}

const REQUEST_KEYS = ["candidateEventId", "conflictDigest", "conflictId", "inspectionId"];
const DOC_ID_PATTERN = /^[A-Za-z0-9_-]{1,128}$/;
const ULID_PATTERN = /^[0-7][0-9A-HJKMNP-TV-Z]{25}$/;
const DIGEST_PATTERN = /^[0-9a-f]{64}$/;
const OPEN_STATUSES = ["assigned", "in_progress"];

function refuse(
  code: "not-found" | "failed-precondition" | "invalid-argument",
  reason: ResolveRefusal,
  message: string,
  extra: Record<string, unknown> = {},
) {
  return new HttpsError(code, message, { reason, ...extra });
}

/** Validates the untrusted payload's shape. */
export function parseResolveRequest(data: unknown): ResolveConflictRequest {
  if (typeof data !== "object" || data === null || Array.isArray(data)) {
    throw new HttpsError("invalid-argument", "Expected an object.");
  }
  const record = data as Record<string, unknown>;
  const unknownKeys = Object.keys(record).filter((key) => !REQUEST_KEYS.includes(key));
  if (unknownKeys.length > 0) {
    throw new HttpsError("invalid-argument", `Unexpected field(s): ${unknownKeys.sort().join(", ")}.`);
  }
  const { inspectionId, conflictId, candidateEventId, conflictDigest } = record;
  if (typeof inspectionId !== "string" || !DOC_ID_PATTERN.test(inspectionId)) {
    throw new HttpsError("invalid-argument", "inspectionId must be a document ID.");
  }
  if (typeof conflictId !== "string" || !ULID_PATTERN.test(conflictId)) {
    throw new HttpsError("invalid-argument", "conflictId must be an event ID.");
  }
  if (typeof candidateEventId !== "string" || !ULID_PATTERN.test(candidateEventId)) {
    throw new HttpsError("invalid-argument", "candidateEventId must be an event ID.");
  }
  if (typeof conflictDigest !== "string" || !DIGEST_PATTERN.test(conflictDigest)) {
    throw new HttpsError("invalid-argument", "conflictDigest must be a SHA-256 hex digest.");
  }
  return { inspectionId, conflictId, candidateEventId, conflictDigest };
}

/**
 * Settles an open answer conflict by choosing one candidate's value.
 *
 * Supervisors and admins only; the org always comes from the caller's
 * token, and an inspection or conflict of another org is simply not found.
 * The decision is not written onto the inspection: it is appended as a
 * `resolution` event (the rules let no client create that type), and the
 * fold applies it like every other event, so the state is still a function
 * of the log alone.
 *
 * Refused when the inspection is no longer open, the conflict is not
 * `open`, the resolver showed an older version of it (`stale_conflict`,
 * with the current digest) or the candidate is not one of it.
 *
 * Idempotent: a marker at `resolutions/{conflictId}` is created with the
 * event in one transaction. A retry that chooses the same candidate gets
 * the first event back (`created: false`); choosing another one is refused
 * as `already_resolved`. The marker is checked before the conflict's
 * status, so a retry still succeeds after the fold has marked it resolved.
 */
export async function resolveConflict(
  request: Pick<CallableRequest<unknown>, "auth" | "data">,
  store: ConflictStore,
  now: () => Date = () => new Date(),
): Promise<ResolveConflictResponse> {
  if (request.auth == null) {
    throw new HttpsError("unauthenticated", "Sign in to resolve conflicts.");
  }
  const caller = readClaims(request.auth.token as Record<string, unknown>);
  if (caller === null || (caller.role !== "supervisor" && caller.role !== "admin")) {
    throw new HttpsError("permission-denied", "Only supervisors and admins can resolve conflicts.");
  }
  const input = parseResolveRequest(request.data);
  const uid = request.auth.uid;

  return store.transaction(caller.org_id, input.inspectionId, input.conflictId, async (tx) => {
    const inspection = await tx.inspection();
    if (inspection === null) throw refuse("not-found", "inspection_not_found", "No such inspection in your organization.");

    const existing = await tx.resolution();
    if (existing !== null) {
      if (existing.candidateEventId !== input.candidateEventId) {
        throw refuse("failed-precondition", "already_resolved", "This conflict was already resolved.", {
          candidateEventId: existing.candidateEventId,
        });
      }
      return { eventId: existing.eventId, value: existing.value, created: false };
    }

    if (!OPEN_STATUSES.includes(inspection.status)) {
      throw refuse("failed-precondition", "inspection_closed", "This inspection is no longer open.");
    }
    const conflict = await tx.conflict();
    if (conflict === null) throw refuse("not-found", "conflict_not_found", "No such conflict on this inspection.");
    if (conflict.status !== "open") {
      throw refuse("failed-precondition", "conflict_not_open", `This conflict is ${conflict.status}.`, {
        status: conflict.status,
      });
    }
    if (conflict.digest !== input.conflictDigest) {
      throw refuse("failed-precondition", "stale_conflict", "The answers changed since you opened this conflict.", {
        conflictDigest: conflict.digest,
      });
    }
    const chosen = conflict.candidates.find((candidate) => candidate.eventId === input.candidateEventId);
    if (chosen === undefined) {
      throw refuse("invalid-argument", "unknown_candidate", "Choose one of the conflict's answers.");
    }

    const eventId = newUlid(now());
    const marker: StoredResolution = {
      eventId,
      candidateEventId: chosen.eventId,
      value: chosen.value,
      resolvedBy: uid,
    };
    tx.create(
      eventId,
      {
        type: "resolution",
        questionId: conflict.questionId,
        conflictId: input.conflictId,
        candidateEventId: chosen.eventId,
        value: chosen.value,
        authorUid: uid,
        deviceId: null,
        baseRevision: inspection.revision,
      },
      marker,
    );
    return { eventId, value: chosen.value, created: true };
  });
}
