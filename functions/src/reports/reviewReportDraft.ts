import { createHash } from "node:crypto";

import { HttpsError, type CallableRequest } from "firebase-functions/v2/https";

import { canonicalJson } from "../templates/publishTemplateVersion.js";
import { DraftShapeError, parseDraftContent, validateDraft, type ReportDraftContent } from "./draft.js";
import { factsDigest } from "./facts.js";
import {
  DRAFT_ID_PATTERN,
  refuse,
  submittedFacts,
  supervisorOrg,
  type DraftDecision,
  type ReportDraftStore,
} from "./requestReportDraft.js";

/** Longest rejection or approval note, in UTF-16 code units. */
export const MAX_NOTE = 1000;

export interface ReviewReportDraftRequest {
  draftId: string;
  decision: "approve" | "reject";
  /** Approve only: the supervisor's edited content; omitted = approve as drafted. */
  content?: unknown;
  /** Required to reject; optional when approving. */
  note?: string;
}

export interface ReviewReportDraftResponse {
  draftId: string;
  status: "approved" | "rejected";
  edited: boolean;
  /** False when this exact decision had already been recorded (a retry). */
  created: boolean;
}

const KEYS = ["draftId", "decision", "content", "note"];

export function parseReviewRequest(data: unknown): ReviewReportDraftRequest {
  if (typeof data !== "object" || data === null || Array.isArray(data)) {
    throw new HttpsError("invalid-argument", "Expected an object.");
  }
  const record = data as Record<string, unknown>;
  const extra = Object.keys(record).filter((key) => !KEYS.includes(key));
  if (extra.length > 0) throw new HttpsError("invalid-argument", `Unexpected field(s): ${extra.sort().join(", ")}.`);
  const { draftId, decision, content, note } = record;
  if (typeof draftId !== "string" || !DRAFT_ID_PATTERN.test(draftId)) {
    throw new HttpsError("invalid-argument", "draftId must be a report draft ID.");
  }
  if (decision !== "approve" && decision !== "reject") {
    throw new HttpsError("invalid-argument", 'decision must be "approve" or "reject".');
  }
  if (decision === "reject" && content !== undefined) {
    throw new HttpsError("invalid-argument", "Only an approval carries content.");
  }
  let trimmed: string | undefined;
  if (note !== undefined) {
    if (typeof note !== "string" || note.trim().length === 0 || note.length > MAX_NOTE) {
      throw new HttpsError("invalid-argument", `note must be 1–${MAX_NOTE} characters.`);
    }
    trimmed = note.trim();
  }
  if (decision === "reject" && trimmed === undefined) {
    throw new HttpsError("invalid-argument", "Say why the draft is rejected.");
  }
  return {
    draftId,
    decision,
    ...(content === undefined ? {} : { content }),
    ...(trimmed === undefined ? {} : { note: trimmed }),
  };
}

function sha256(text: string): string {
  return createHash("sha256").update(text).digest("hex");
}

/**
 * Approves (as drafted or edited) or rejects a report draft.
 *
 * Supervisors and admins of the caller's org, once per draft. The
 * inspection must still be submitted and its facts unchanged since the
 * draft was made (`draft_outdated`). An approval is validated again
 * against freshly built facts, edits included (`invalid_edit` with the
 * issues), so an edit cannot bring in a contradiction either. A retry of
 * the decision already recorded, by the same person, returns
 * `created: false`; any other decision on a decided draft is
 * `draft_not_pending`.
 */
export async function reviewReportDraft(
  request: Pick<CallableRequest<unknown>, "auth" | "data">,
  store: ReportDraftStore,
): Promise<ReviewReportDraftResponse> {
  const orgId = supervisorOrg(request, "review report drafts");
  const input = parseReviewRequest(request.data);
  const uid = request.auth!.uid;

  return store.review(orgId, input.draftId, async (tx) => {
    const draft = await tx.draft();
    if (draft === null) throw refuse("not-found", "draft_not_found", "No such report draft.");
    const facts = submittedFacts(draft.inspectionId, await tx.source(draft.inspectionId));
    const outdated = factsDigest(facts) !== draft.factsDigest;

    let final: ReportDraftContent | null = null;
    let decision: DraftDecision;
    if (input.decision === "approve") {
      if (draft.content === null) {
        throw refuse("failed-precondition", "draft_not_pending", "This draft has no content to approve.", {
          status: draft.status,
        });
      }
      try {
        final = input.content === undefined ? draft.content : parseDraftContent(input.content);
      } catch (error) {
        if (!(error instanceof DraftShapeError)) throw error;
        throw refuse("failed-precondition", "invalid_edit", "The edited report is not valid.", { issues: error.issues });
      }
      decision = {
        decision: "approve",
        by: uid,
        note: input.note ?? null,
        edited: canonicalJson(final) !== canonicalJson(draft.content),
        digest: sha256(canonicalJson(final)),
      };
    } else {
      decision = { decision: "reject", by: uid, note: input.note!, edited: false, digest: sha256(input.note!) };
    }

    if (draft.status !== "draft") {
      const previous = draft.decision;
      if (
        previous !== null &&
        previous.decision === decision.decision &&
        previous.by === decision.by &&
        previous.digest === decision.digest
      ) {
        return {
          draftId: input.draftId,
          status: draft.status === "approved" ? "approved" : "rejected",
          edited: previous.edited,
          created: false,
        };
      }
      throw refuse("failed-precondition", "draft_not_pending", "This draft was already decided.", {
        status: draft.status,
      });
    }
    if (outdated) {
      throw refuse("failed-precondition", "draft_outdated", "The inspection changed since this draft was made.");
    }
    if (final !== null) {
      const issues = validateDraft(final, facts);
      if (issues.length > 0) {
        throw refuse("failed-precondition", "invalid_edit", "The edited report contradicts the inspection.", { issues });
      }
    }
    const status = input.decision === "approve" ? "approved" : "rejected";
    tx.decide({ status, decision, approvedContent: final });
    return { draftId: input.draftId, status, edited: decision.edited, created: true };
  });
}
