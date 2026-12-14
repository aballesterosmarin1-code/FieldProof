import { createHash } from "node:crypto";

import { HttpsError, type CallableRequest } from "firebase-functions/v2/https";

import { localDateIn } from "../scoring/localDate.js";
import { validateDraft, type ReportDraftContent } from "./draft.js";
import { factsDigest } from "./facts.js";
import { renderReportPdf, RENDERER_VERSION } from "./pdf.js";
import { DRAFT_ID_PATTERN, refuse, submittedFacts, supervisorOrg } from "./requestReportDraft.js";
import type { ReportSource } from "./source.js";

/** An approved draft, as `approveReport` needs it. */
export interface ApprovedDraft {
  draftId: string;
  inspectionId: string;
  status: string;
  factsDigest: string;
  /** The content the supervisor approved; null unless `status` is `approved`. */
  approvedContent: ReportDraftContent | null;
  model: string;
  promptVersion: string;
  edited: boolean;
}

/** Everything `orgs/{org}/reports/{reportId}` holds; the store adds `approvedAt`. */
export interface ApprovedReport {
  reportId: string;
  inspectionId: string;
  draftId: string;
  assetId: string | null;
  /**
   * The client of the asset's site when the report was approved; client
   * viewers of that client read the report. Null: staff only.
   */
  clientId: string | null;
  templateId: string;
  templateVersion: number;
  result: string;
  completedOn: string;
  reinspectionDue: string;
  content: ReportDraftContent;
  factsDigest: string;
  approvedBy: string;
  approverName: string;
  approvedOn: string;
  pdfPath: string;
  sha256: string;
  bytes: number;
  renderer: string;
}

export interface ApprovalTx {
  draft(): Promise<ApprovedDraft | null>;
  source(inspectionId: string): Promise<ReportSource | null>;
  /**
   * Creates the report document, sets the inspection to `approved` with a
   * pointer to the report, and records the report on the draft.
   */
  approve(report: ApprovedReport): void;
}

/** Data access for `approveReport`; the Admin SDK version is in `adminStore.ts`. */
export interface ApprovedReportStore {
  draft(orgId: string, draftId: string): Promise<ApprovedDraft | null>;
  source(orgId: string, inspectionId: string): Promise<ReportSource | null>;
  /** Writes the PDF; writing the same bytes to the same path again is harmless. */
  savePdf(path: string, bytes: Buffer): Promise<void>;
  /** Runs `fn` in a Firestore transaction over the draft and the inspection. */
  approve<T>(orgId: string, draftId: string, fn: (tx: ApprovalTx) => Promise<T>): Promise<T>;
}

export interface ApproveReportResponse {
  reportId: string;
  sha256: string;
  pdfPath: string;
  /** False when the inspection was already approved with this draft (a retry). */
  created: boolean;
}

/** Where a report's PDF is stored, under the inspection's folder in the photo bucket. */
export function reportPdfPath(orgId: string, inspectionId: string, reportId: string): string {
  return `orgs/${orgId}/inspections/${inspectionId}/reports/${reportId}.pdf`;
}

function parseRequest(data: unknown): { draftId: string } {
  if (typeof data !== "object" || data === null || Array.isArray(data)) {
    throw new HttpsError("invalid-argument", "Expected an object.");
  }
  const record = data as Record<string, unknown>;
  const extra = Object.keys(record).filter((key) => key !== "draftId");
  if (extra.length > 0) throw new HttpsError("invalid-argument", `Unexpected field(s): ${extra.sort().join(", ")}.`);
  const { draftId } = record;
  if (typeof draftId !== "string" || !DRAFT_ID_PATTERN.test(draftId)) {
    throw new HttpsError("invalid-argument", "draftId must be a report draft ID.");
  }
  return { draftId };
}

/** The approver as shown in the PDF: the token's display name when it has a usable one. */
function approverName(token: Record<string, unknown>, uid: string): string {
  const name = token["name"];
  return typeof name === "string" && name.trim().length > 0 && name.length <= 100 ? name.trim() : uid;
}

function approvedDraft(draft: ApprovedDraft | null): ApprovedDraft & { approvedContent: ReportDraftContent } {
  if (draft === null) throw refuse("not-found", "draft_not_found", "No such report draft.");
  if (draft.status !== "approved" || draft.approvedContent === null) {
    throw refuse("failed-precondition", "draft_not_approved", "Approve the draft before approving the report.", {
      status: draft.status,
    });
  }
  return draft as ApprovedDraft & { approvedContent: ReportDraftContent };
}

/**
 * The existing report when the inspection was already approved: the same
 * one for a retry with this draft, `already_approved` for any other draft.
 */
function existing(source: ReportSource | null, draftId: string): ApproveReportResponse | null {
  const report = source?.inspection.report;
  if (source === null || report == null) return null;
  if (report.draftId !== draftId) {
    throw refuse("failed-precondition", "already_approved", "This inspection already has an approved report.", {
      reportId: report.reportId,
    });
  }
  return { reportId: report.reportId, sha256: report.sha256, pdfPath: report.pdfPath, created: false };
}

/**
 * Turns an approved draft into the inspection's report and locks the
 * inspection.
 *
 * Supervisors and admins of the caller's org. The draft must be approved
 * and the inspection still submitted with the facts the draft was made
 * from (`draft_outdated`); the approved content is validated once more.
 * The PDF is rendered on the server from the approved content and the
 * facts, stored, and its SHA-256 recorded; then, in one transaction, the
 * report document is created and the inspection moves to `approved`, after
 * which no event, photo, conflict resolution or new draft is accepted.
 *
 * Idempotent per inspection: a retry with the same draft returns the
 * stored report (`created: false`), another draft gets `already_approved`.
 */
export async function approveReport(
  request: Pick<CallableRequest<unknown>, "auth" | "data">,
  store: ApprovedReportStore,
  now: () => Date = () => new Date(),
): Promise<ApproveReportResponse> {
  const orgId = supervisorOrg(request, "approve reports");
  const { draftId } = parseRequest(request.data);
  const uid = request.auth!.uid;
  const name = approverName(request.auth!.token as Record<string, unknown>, uid);

  const draft = approvedDraft(await store.draft(orgId, draftId));
  const source = await store.source(orgId, draft.inspectionId);
  const retry = existing(source, draftId);
  if (retry !== null) return retry;
  const facts = submittedFacts(draft.inspectionId, source);
  if (factsDigest(facts) !== draft.factsDigest) {
    throw refuse("failed-precondition", "draft_outdated", "The inspection changed since this draft was made.");
  }
  const issues = validateDraft(draft.approvedContent, facts);
  if (issues.length > 0) {
    throw refuse("failed-precondition", "invalid_edit", "The approved report contradicts the inspection.", { issues });
  }

  const approvedOn = localDateIn(now(), source!.timezone ?? "UTC");
  const assetId = source!.inspection.assetId ?? null;
  const clientId = source!.clientId ?? null;
  const pdf = renderReportPdf({
    facts,
    content: draft.approvedContent,
    assetId,
    approvedBy: name,
    approvedOn,
    draft: { model: draft.model, promptVersion: draft.promptVersion, edited: draft.edited },
  });
  const sha256 = createHash("sha256").update(pdf).digest("hex");
  const reportId = `rep_${sha256.slice(0, 40)}`;
  const pdfPath = reportPdfPath(orgId, draft.inspectionId, reportId);
  // Stored first: the inspection only points at a PDF that exists. If the
  // transaction below loses, the file stays unreferenced (see docs).
  await store.savePdf(pdfPath, pdf);

  return store.approve(orgId, draftId, async (tx) => {
    const current = approvedDraft(await tx.draft());
    const fresh = await tx.source(current.inspectionId);
    const retried = existing(fresh, draftId);
    if (retried !== null) return retried;
    const freshFacts = submittedFacts(current.inspectionId, fresh);
    if (factsDigest(freshFacts) !== draft.factsDigest || current.factsDigest !== draft.factsDigest) {
      throw refuse("failed-precondition", "draft_outdated", "The inspection changed since this draft was made.");
    }
    tx.approve({
      reportId,
      inspectionId: draft.inspectionId,
      draftId,
      assetId,
      clientId,
      templateId: facts.templateId,
      templateVersion: facts.templateVersion,
      result: facts.result,
      completedOn: facts.completedOn,
      reinspectionDue: facts.reinspectionDue,
      content: draft.approvedContent,
      factsDigest: draft.factsDigest,
      approvedBy: uid,
      approverName: name,
      approvedOn,
      pdfPath,
      sha256,
      bytes: pdf.length,
      renderer: RENDERER_VERSION,
    });
    return { reportId, sha256, pdfPath, created: true };
  });
}
