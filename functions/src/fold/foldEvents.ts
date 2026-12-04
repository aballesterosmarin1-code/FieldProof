/**
 * Server-side event folding.
 *
 * An inspection's state is never edited directly: devices append events and
 * this module rebuilds the state from the whole log. Triggers are delivered
 * at least once and may run concurrently, so the fold is a pure function of
 * (inspection, template version, org timezone, all events): running it again
 * on the same log gives the same state and the same digest, and the store
 * writes nothing when the digest has not changed.
 */
import { createHash } from "node:crypto";

import { localDateIn } from "../scoring/localDate.js";
import { isValidAnswer, scoreInspection, type ScoreResult } from "../scoring/score.js";
import { isText, type TemplateVersion } from "../scoring/template.js";
import { canonicalJson } from "../templates/publishTemplateVersion.js";

/** Bumped when the fold's output changes for the same log. */
export const FOLD_VERSION = 1;

/** Longest note, in UTF-16 code units (as in the rules). */
const MAX_NOTE = 2000;
/** Longest encoded signature (as in the rules). */
const MAX_SIGNATURE = 20000;
const SIGNATURE_PATTERN = /^[0-9]+,[0-9]+([ ;][0-9]+,[0-9]+)*$/;
const ULID_PATTERN = /^[0-7][0-9A-HJKMNP-TV-Z]{25}$/;
const OPEN_STATUSES = ["assigned", "in_progress"];

/** An event as read from Firestore, with `receivedAt` already a `Date`. */
export interface RawEvent {
  id: string;
  data: Record<string, unknown>;
}

/** The inspection fields the fold depends on. */
export interface FoldTarget {
  status: string;
  assignees: string[];
}

/** Why an event did not change the state. */
export type IgnoredReason =
  | "malformed"
  | "unsupported_type"
  | "not_assignee"
  | "unknown_question"
  | "invalid_value";

export interface FoldedAnswer {
  value: boolean | number | string;
  eventId: string;
  authorUid: string;
  /** Revision at which this answer was applied. */
  revision: number;
}

export interface FoldedState {
  status: string;
  /** Number of events in the log, in server order. Only ever grows. */
  revision: number;
  /** Latest valid answer per question, by question ID. */
  answers: Record<string, FoldedAnswer>;
  noteCount: number;
  signature: { eventId: string; authorUid: string; revision: number } | null;
  /** Preview result until submission; null while nothing was accepted. */
  result: ScoreResult["result"] | null;
  score: ScoreResult["score"] | null;
  scoring: ScoreResult | null;
  /** In server order. */
  ignoredEvents: { eventId: string; reason: IgnoredReason }[];
  lastEventId: string | null;
  /** SHA-256 of everything above plus the fold version. */
  digest: string;
}

interface OrderedEvent {
  id: string;
  receivedAt: Date;
  data: Record<string, unknown>;
}

/** Code-unit order, the same as Firestore's document ID order. */
function compareStrings(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

/**
 * Server order: `receivedAt` (server time, set by the rules), then the
 * event ID. Events without a valid receipt time sort last and are ignored.
 */
export function serverOrder(events: readonly RawEvent[]): { ordered: OrderedEvent[]; unordered: RawEvent[] } {
  const ordered: OrderedEvent[] = [];
  const unordered: RawEvent[] = [];
  for (const event of events) {
    const receivedAt = event.data["receivedAt"];
    if (receivedAt instanceof Date && !Number.isNaN(receivedAt.getTime()) && ULID_PATTERN.test(event.id)) {
      ordered.push({ id: event.id, receivedAt, data: event.data });
    } else {
      unordered.push(event);
    }
  }
  ordered.sort((a, b) => a.receivedAt.getTime() - b.receivedAt.getTime() || compareStrings(a.id, b.id));
  unordered.sort((a, b) => compareStrings(a.id, b.id));
  return { ordered, unordered };
}

function safeLocalDate(instant: Date, timeZone: string): string {
  try {
    return localDateIn(instant, timeZone);
  } catch {
    return localDateIn(instant, "UTC");
  }
}

/**
 * Rebuilds an inspection from its full event log.
 *
 * - Events are applied in server order; each one raises the revision by one,
 *   so `revision` equals the number of events and never goes back.
 * - Only assignees' events count. An answer must name a question of the
 *   inspection's template version and be valid for it; the last valid answer
 *   to a question wins. Notes and signatures are checked like the rules do.
 *   Anything else is listed in `ignoredEvents` with a reason and changes
 *   nothing else.
 * - Photo references and submission are not folded yet (`unsupported_type`).
 * - An open inspection becomes `in_progress` with its first accepted event;
 *   submitted or approved inspections keep their status.
 * - The preview score uses the authoritative engine, with the org-local date
 *   of the last accepted event as the completion date.
 *
 * Conflicting answers from different technicians are not detected yet; until
 * then the later answer in server order wins, as on the device.
 */
export function foldEvents(
  target: FoldTarget,
  template: TemplateVersion,
  timeZone: string,
  events: readonly RawEvent[],
): FoldedState {
  const assignees = new Set(target.assignees);
  const questions = new Map(template.questions.map((question) => [question.id, question]));
  const { ordered, unordered } = serverOrder(events);

  const answers: Record<string, FoldedAnswer> = {};
  const ignoredEvents: FoldedState["ignoredEvents"] = [];
  let noteCount = 0;
  let signature: FoldedState["signature"] = null;
  let accepted = 0;
  let lastAcceptedAt: Date | null = null;

  for (const [index, event] of ordered.entries()) {
    const revision = index + 1;
    const { type, authorUid, questionId, value } = event.data;
    let reason: IgnoredReason | null = null;
    if (typeof type !== "string" || typeof authorUid !== "string" || !("value" in event.data)) {
      reason = "malformed";
    } else if (!assignees.has(authorUid)) {
      reason = "not_assignee";
    } else if (type === "answer") {
      const question = typeof questionId === "string" ? questions.get(questionId) : undefined;
      if (question === undefined) reason = "unknown_question";
      else if (!isValidAnswer(question, value)) reason = "invalid_value";
      else answers[question.id] = { value, eventId: event.id, authorUid, revision };
    } else if (type === "note") {
      if (!isText(value, MAX_NOTE) || (questionId !== undefined && typeof questionId !== "string")) {
        reason = "invalid_value";
      } else noteCount++;
    } else if (type === "signature") {
      if (!isText(value, MAX_SIGNATURE) || !SIGNATURE_PATTERN.test(value) || questionId !== undefined) {
        reason = "invalid_value";
      } else signature = { eventId: event.id, authorUid, revision };
    } else {
      reason = "unsupported_type";
    }

    if (reason !== null) {
      ignoredEvents.push({ eventId: event.id, reason });
    } else {
      accepted++;
      lastAcceptedAt = event.receivedAt;
    }
  }
  for (const event of unordered) ignoredEvents.push({ eventId: event.id, reason: "malformed" });

  let status = target.status;
  if (OPEN_STATUSES.includes(status)) status = accepted > 0 ? "in_progress" : "assigned";

  let scoring: ScoreResult | null = null;
  if (lastAcceptedAt !== null) {
    scoring = scoreInspection(template, {
      answers: Object.fromEntries(Object.entries(answers).map(([id, answer]) => [id, answer.value])),
      // Photos are folded once the photo pipeline accepts them.
      photos: [],
      completedOn: safeLocalDate(lastAcceptedAt, timeZone),
    });
  }

  const state: Omit<FoldedState, "digest"> = {
    status,
    revision: ordered.length,
    answers,
    noteCount,
    signature,
    result: scoring?.result ?? null,
    score: scoring?.score ?? null,
    scoring,
    ignoredEvents,
    lastEventId: ordered.length > 0 ? ordered[ordered.length - 1]!.id : null,
  };
  const digest = createHash("sha256")
    .update(canonicalJson({ foldVersion: FOLD_VERSION, ...state }))
    .digest("hex");
  return { ...state, digest };
}
