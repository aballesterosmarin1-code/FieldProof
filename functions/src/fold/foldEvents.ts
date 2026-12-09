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
export const FOLD_VERSION = 2;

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
  /** Set while the question has an open conflict; the answer is then not scored. */
  conflictId?: string;
}

/** One technician's side of a conflict: their latest answer to the question. */
export interface ConflictCandidate {
  eventId: string;
  authorUid: string;
  deviceId: string | null;
  value: boolean | number | string;
  /** Revision at which this answer was applied. */
  revision: number;
  /** Revision the device had seen when the answer was given. */
  baseRevision: number;
  /** Server receipt time, ISO 8601. */
  receivedAt: string;
}

/**
 * `open`: the candidates give different values and nobody has decided.
 * `agreed`: the candidates changed their answers until they all agree;
 * nothing is left to decide, so it does not block submission.
 */
export type ConflictStatus = "open" | "agreed";

export interface FoldedConflict {
  /** The ID of the answer event that opened the conflict (a ULID, so unique). */
  conflictId: string;
  questionId: string;
  status: ConflictStatus;
  /** One per author, in the order their latest answers were applied. */
  candidates: ConflictCandidate[];
  /** Revision at which the conflict was opened. */
  openedAtRevision: number;
  /** SHA-256 of the conflict document's content; unchanged documents are not rewritten. */
  digest: string;
}

/** Why the inspection cannot be submitted yet. */
export type SubmitBlocker = "open_conflicts" | "incomplete";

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
  /** Conflicts between technicians' answers, in the order they were opened. */
  conflicts: FoldedConflict[];
  openConflicts: number;
  /** Empty when the inspection could be submitted as folded. */
  submitBlockers: SubmitBlocker[];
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
 * - Conflicts (`ConflictTracker`): an answer that differs from another
 *   technician's latest answer to the same question, given without having
 *   seen it, opens a conflict on that question (or joins the open one). The
 *   later answer in server order still shows in `answers`, marked with the
 *   conflict, but is not scored, and the inspection cannot be submitted
 *   until the conflict is settled.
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
  const conflicts = new ConflictTracker();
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
      else {
        answers[question.id] = { value, eventId: event.id, authorUid, revision };
        conflicts.answer(question.id, {
          eventId: event.id,
          authorUid,
          deviceId: typeof event.data["deviceId"] === "string" ? event.data["deviceId"] : null,
          value,
          revision,
          baseRevision: baseRevisionOf(event.data["baseRevision"]),
          receivedAt: event.receivedAt.toISOString(),
        });
      }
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

  const folded = conflicts.result();
  for (const conflict of folded) {
    const current = answers[conflict.questionId];
    if (conflict.status === "open" && current !== undefined) current.conflictId = conflict.conflictId;
  }
  const openConflicts = folded.filter((conflict) => conflict.status === "open").length;

  let scoring: ScoreResult | null = null;
  if (lastAcceptedAt !== null) {
    scoring = scoreInspection(template, {
      // An answer under an open conflict is undecided: it is not scored.
      answers: Object.fromEntries(
        Object.entries(answers)
          .filter(([, answer]) => answer.conflictId === undefined)
          .map(([id, answer]) => [id, answer.value]),
      ),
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
    conflicts: folded,
    openConflicts,
    submitBlockers: [
      ...(openConflicts > 0 ? (["open_conflicts"] as const) : []),
      ...(scoring === null || scoring.result === "incomplete" ? (["incomplete"] as const) : []),
    ],
    ignoredEvents,
    lastEventId: ordered.length > 0 ? ordered[ordered.length - 1]!.id : null,
  };
  const digest = createHash("sha256")
    .update(canonicalJson({ foldVersion: FOLD_VERSION, ...state }))
    .digest("hex");
  return { ...state, digest };
}

/** `baseRevision` as stored; the rules guarantee a non-negative integer, anything else counts as 0 (saw nothing). */
function baseRevisionOf(value: unknown): number {
  return typeof value === "number" && Number.isInteger(value) && value >= 0 ? value : 0;
}

/**
 * Whether `answer` conflicts with `other`, an earlier answer to the same
 * question (sync protocol, conflict rule): different technicians, different
 * values, and the device that gave `answer` had not seen `other`
 * (`answer.baseRevision < other.revision`). `other` was applied first, so it
 * cannot have seen `answer` either. The same value is never a conflict.
 */
export function isConcurrentDisagreement(answer: ConflictCandidate, other: ConflictCandidate): boolean {
  return (
    answer.authorUid !== other.authorUid && answer.value !== other.value && answer.baseRevision < other.revision
  );
}

interface ConflictDraft {
  conflictId: string;
  questionId: string;
  openedAtRevision: number;
  /** By author; Map keeps the order authors joined, re-sorted by revision at the end. */
  candidates: Map<string, ConflictCandidate>;
}

/**
 * Tracks, per question, every technician's latest valid answer and the open
 * conflict, while answers are applied in server order.
 *
 * - A new answer that disagrees concurrently with another technician's latest
 *   answer opens a conflict whose candidates are the new answer and every
 *   such latest answer. Its ID is the new answer's event ID.
 * - While a question has a conflict, a technician who is already a candidate
 *   replaces their candidate with their new answer (they changed their mind).
 *   Another technician joins when their answer disagrees concurrently with a
 *   candidate, bringing in any other latest answers it disagrees with. An
 *   answer given after seeing every candidate does not join and does not
 *   close the conflict.
 * - A conflict whose candidates all give the same value is `agreed`.
 *
 * Supervisor resolutions are events too (roadmap); until then a conflict
 * stays for the whole log.
 */
class ConflictTracker {
  private readonly latest = new Map<string, Map<string, ConflictCandidate>>();
  private readonly byQuestion = new Map<string, ConflictDraft>();
  private readonly opened: ConflictDraft[] = [];

  answer(questionId: string, answer: ConflictCandidate): void {
    let latest = this.latest.get(questionId);
    if (latest === undefined) this.latest.set(questionId, (latest = new Map()));
    const disagreeing = [...latest.values()].filter((other) => isConcurrentDisagreement(answer, other));
    latest.set(answer.authorUid, answer);

    const conflict = this.byQuestion.get(questionId);
    if (conflict === undefined) {
      if (disagreeing.length === 0) return;
      const draft: ConflictDraft = {
        conflictId: answer.eventId,
        questionId,
        openedAtRevision: answer.revision,
        candidates: new Map(),
      };
      for (const other of disagreeing) draft.candidates.set(other.authorUid, other);
      draft.candidates.set(answer.authorUid, answer);
      this.byQuestion.set(questionId, draft);
      this.opened.push(draft);
      return;
    }

    const isCandidate = conflict.candidates.has(answer.authorUid);
    const joins = [...conflict.candidates.values()].some((candidate) => isConcurrentDisagreement(answer, candidate));
    if (!isCandidate && !joins) return;
    conflict.candidates.set(answer.authorUid, answer);
    for (const other of disagreeing) conflict.candidates.set(other.authorUid, other);
  }

  result(): FoldedConflict[] {
    return this.opened.map((draft) => {
      const candidates = [...draft.candidates.values()].sort((a, b) => a.revision - b.revision);
      const status: ConflictStatus = new Set(candidates.map((c) => c.value)).size > 1 ? "open" : "agreed";
      const content = {
        conflictId: draft.conflictId,
        questionId: draft.questionId,
        status,
        candidates,
        openedAtRevision: draft.openedAtRevision,
      };
      const digest = createHash("sha256").update(canonicalJson(content)).digest("hex");
      return { ...content, digest };
    });
  }
}
