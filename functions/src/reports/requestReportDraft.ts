import { createHash } from "node:crypto";

import { logger } from "firebase-functions/v2";
import { HttpsError, type CallableRequest } from "firebase-functions/v2/https";

import { readClaims } from "../claims/roles.js";
import { newUlid } from "../conflicts/ulid.js";
import { TemplateValidationError } from "../scoring/template.js";
import { budgetDay, budgetResetsAt, DEFAULT_DAILY_DRAFT_LIMIT, type BudgetReservation } from "./budget.js";
import { DraftShapeError, parseDraftContent, validateDraft, type DraftIssue, type ReportDraftContent } from "./draft.js";
import { factsDigest, ReportFactsError, type ReportFacts } from "./facts.js";
import { buildPrompt, PROMPT_VERSION, promptHash, type ModelReply, type ReportModel } from "./model.js";
import { factsFromSource, type ReportSource } from "./source.js";

/** Shown with every draft, in the console and in stored data. */
export const DRAFT_LABEL = "AI draft - supervisor approval required";

/** Longest a model call may take before the request counts as an outage. */
export const MODEL_TIMEOUT_MS = 30_000;

/**
 * `draft`: valid, waiting for a supervisor. `invalid`: the validator refused
 * the model's output; only the issue codes are kept and the supervisor
 * writes the report by hand. `approved` / `rejected`: decided once.
 */
export type DraftStatus = "draft" | "invalid" | "approved" | "rejected";

export interface DraftDecision {
  decision: "approve" | "reject";
  by: string;
  note: string | null;
  /** Whether the approved content differs from the model's. */
  edited: boolean;
  /** SHA-256 of the approved content, or of the rejection note. */
  digest: string;
}

/** A stored `orgs/{org}/ai_drafts/{draftId}` document, as the callables need it. */
export interface StoredDraft {
  draftId: string;
  inspectionId: string;
  status: DraftStatus;
  content: ReportDraftContent | null;
  factsDigest: string;
  decision: DraftDecision | null;
}

/** Everything a new draft document holds; the store adds `createdAt`. */
export interface NewDraft {
  draftId: string;
  inspectionId: string;
  kind: "report";
  label: string;
  status: "draft" | "invalid";
  content: ReportDraftContent | null;
  issues: DraftIssue[];
  model: string;
  promptVersion: string;
  promptHash: string;
  factsDigest: string;
  facts: ReportFacts;
  requestedBy: string;
  tokens: { input: number; output: number } | null;
  latencyMs: number;
}

/** What a decision writes; the store adds `decidedAt`. */
export interface DraftUpdate {
  status: "approved" | "rejected";
  decision: DraftDecision;
  approvedContent: ReportDraftContent | null;
}

export interface ReviewTx {
  draft(): Promise<StoredDraft | null>;
  source(inspectionId: string): Promise<ReportSource | null>;
  decide(update: DraftUpdate): void;
}

/**
 * Data access for the report draft callables. `review` runs as a Firestore
 * transaction over the draft and the inspection, so two supervisors cannot
 * both decide.
 */
export interface ReportDraftStore {
  source(orgId: string, inspectionId: string): Promise<ReportSource | null>;
  draft(orgId: string, draftId: string): Promise<StoredDraft | null>;
  /** Creates the document unless one with the ID exists; false when it existed. */
  create(orgId: string, draft: NewDraft): Promise<boolean>;
  review<T>(orgId: string, draftId: string, fn: (tx: ReviewTx) => Promise<T>): Promise<T>;
  /**
   * Atomically counts one model call against the org's budget for `day`
   * unless `limit` calls were already counted (see budget.ts).
   */
  reserveModelCall(orgId: string, day: string, limit: number): Promise<BudgetReservation>;
}

export type DraftRefusal =
  | "inspection_not_found"
  | "inspection_not_submitted"
  | "facts_unavailable"
  | "ai_disabled"
  | "model_unavailable"
  | "ai_budget_exhausted"
  | "draft_not_found"
  | "draft_not_pending"
  | "draft_outdated"
  | "invalid_edit"
  | "draft_not_approved"
  | "already_approved";

export interface RequestReportDraftResponse {
  draftId: string;
  status: DraftStatus;
  /** Validator issues; empty for a valid draft. */
  issues: DraftIssue[];
  /** False when a draft for the same facts, model and prompt already existed. */
  created: boolean;
}

const DOC_ID_PATTERN = /^[A-Za-z0-9_-]{1,128}$/;
export const DRAFT_ID_PATTERN = /^rpt_[A-Za-z0-9_]{1,80}$/;

export function refuse(
  code: "not-found" | "failed-precondition" | "unavailable" | "invalid-argument" | "resource-exhausted",
  reason: DraftRefusal,
  message: string,
  extra: Record<string, unknown> = {},
): HttpsError {
  return new HttpsError(code, message, { reason, ...extra });
}

/** Supervisors and admins of the caller's org; returns the org ID. */
export function supervisorOrg(request: Pick<CallableRequest<unknown>, "auth">, what: string): string {
  if (request.auth == null) throw new HttpsError("unauthenticated", `Sign in to ${what}.`);
  const caller = readClaims(request.auth.token as Record<string, unknown>);
  if (caller === null || (caller.role !== "supervisor" && caller.role !== "admin")) {
    throw new HttpsError("permission-denied", `Only supervisors and admins can ${what}.`);
  }
  return caller.org_id;
}

function parseRequest(data: unknown): { inspectionId: string } {
  if (typeof data !== "object" || data === null || Array.isArray(data)) {
    throw new HttpsError("invalid-argument", "Expected an object.");
  }
  const record = data as Record<string, unknown>;
  const extra = Object.keys(record).filter((key) => key !== "inspectionId");
  if (extra.length > 0) throw new HttpsError("invalid-argument", `Unexpected field(s): ${extra.sort().join(", ")}.`);
  const { inspectionId } = record;
  if (typeof inspectionId !== "string" || !DOC_ID_PATTERN.test(inspectionId)) {
    throw new HttpsError("invalid-argument", "inspectionId must be a document ID.");
  }
  return { inspectionId };
}

/** Facts of a submitted inspection, or the matching refusal. */
export function submittedFacts(inspectionId: string, source: ReportSource | null): ReportFacts {
  if (source === null) throw refuse("not-found", "inspection_not_found", "No such inspection.");
  if (source.inspection.status !== "submitted") {
    throw refuse("failed-precondition", "inspection_not_submitted", "Only submitted inspections get a report.", {
      status: source.inspection.status,
    });
  }
  try {
    return factsFromSource(inspectionId, source);
  } catch (error) {
    if (error instanceof ReportFactsError || error instanceof TemplateValidationError) {
      throw refuse("failed-precondition", "facts_unavailable", "The inspection's stored result cannot be read.");
    }
    throw error;
  }
}

async function withTimeout<T>(promise: Promise<T>, ms: number): Promise<T> {
  let timer: NodeJS.Timeout | undefined;
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new Error("model timeout")), ms);
  });
  try {
    return await Promise.race([promise, timeout]);
  } finally {
    clearTimeout(timer);
  }
}

/** Valid drafts get an ID from what they were made of, so a repeat request finds them. */
export function draftIdFor(digest: string, model: ReportModel): string {
  const hash = createHash("sha256").update(`${digest}:${model.id}:${PROMPT_VERSION}`).digest("hex");
  return `rpt_${hash.slice(0, 40)}`;
}

/**
 * Asks the model for a report draft of a submitted inspection.
 *
 * Supervisors and admins of the caller's org. The facts are built on the
 * server from the submitted inspection; the model's JSON is checked by
 * `parseDraftContent` and `validateDraft`. A valid draft is stored as
 * `draft` for review; an invalid one as `invalid` with its issue codes only
 * (the supervisor then writes the report by hand). Nothing on the
 * inspection changes.
 *
 * Idempotent: the same facts, model and prompt version give the same
 * draft ID, and a repeat returns the stored draft (`created: false`).
 * With drafting off (`ai_disabled`) or the model down (`model_unavailable`)
 * nothing is stored.
 *
 * Each model call is first counted against the org's daily budget
 * (`dailyLimit`, UTC days); once it is used up the request is refused with
 * `ai_budget_exhausted` and no call is made. A stored draft found by a
 * repeat request costs nothing.
 */
export async function requestReportDraft(
  request: Pick<CallableRequest<unknown>, "auth" | "data">,
  store: ReportDraftStore,
  model: ReportModel | null,
  now: () => Date = () => new Date(),
  timeoutMs = MODEL_TIMEOUT_MS,
  dailyLimit = DEFAULT_DAILY_DRAFT_LIMIT,
): Promise<RequestReportDraftResponse> {
  const orgId = supervisorOrg(request, "request report drafts");
  const { inspectionId } = parseRequest(request.data);
  const facts = submittedFacts(inspectionId, await store.source(orgId, inspectionId));
  if (model === null) {
    throw refuse("failed-precondition", "ai_disabled", "Report drafting is off; write the report by hand.");
  }
  const digest = factsDigest(facts);
  const draftId = draftIdFor(digest, model);
  const existing = await store.draft(orgId, draftId);
  if (existing !== null) return { draftId, status: existing.status, issues: [], created: false };

  const day = budgetDay(now());
  const reservation = await store.reserveModelCall(orgId, day, dailyLimit);
  if (!reservation.allowed) {
    logger.warn("report draft budget exhausted", { orgId, inspectionId, day, limit: dailyLimit });
    throw refuse(
      "resource-exhausted",
      "ai_budget_exhausted",
      "Today's report drafting budget for your organization is used up; write the report by hand or try again tomorrow.",
      { limit: dailyLimit, resetsAt: budgetResetsAt(day) },
    );
  }

  const started = now().getTime();
  let reply: ModelReply;
  try {
    reply = await withTimeout(model.generate(buildPrompt(facts)), timeoutMs);
  } catch (error) {
    // The class only: provider errors can echo the prompt.
    logger.warn("report draft model unavailable", { orgId, inspectionId, error: (error as Error)?.name ?? "unknown" });
    throw refuse("unavailable", "model_unavailable", "The drafting model did not answer; try again or write the report by hand.");
  }
  const latencyMs = Math.max(0, now().getTime() - started);

  let content: ReportDraftContent | null = null;
  let issues: DraftIssue[];
  try {
    content = parseDraftContent(reply.output);
    issues = validateDraft(content, facts);
  } catch (error) {
    if (!(error instanceof DraftShapeError)) throw error;
    issues = error.issues;
  }
  const valid = issues.length === 0;
  const stored: NewDraft = {
    draftId: valid ? draftId : `rpt_inv_${newUlid(now())}`,
    inspectionId,
    kind: "report",
    label: DRAFT_LABEL,
    status: valid ? "draft" : "invalid",
    content: valid ? content : null,
    issues,
    model: model.id,
    promptVersion: PROMPT_VERSION,
    promptHash: promptHash(),
    factsDigest: digest,
    facts,
    requestedBy: request.auth!.uid,
    tokens: reply.tokens,
    latencyMs,
  };
  const created = await store.create(orgId, stored);
  return { draftId: stored.draftId, status: stored.status, issues, created };
}
