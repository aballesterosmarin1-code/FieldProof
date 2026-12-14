/**
 * Facts from a stored, submitted inspection.
 *
 * The answers come from folding the event log again (the fold is a pure
 * function of the log), the result and dates from the scoring that
 * `submitInspection` stored. Nothing a client wrote outside the event log
 * is read.
 */
import { foldEvents, serverOrder, type RawEvent } from "../fold/foldEvents.js";
import type { RuleFailure, ScoreResult } from "../scoring/score.js";
import { isText, parseTemplate, SEVERITIES, type Severity } from "../scoring/template.js";
import { buildReportFacts, ReportFactsError, type ReportFacts } from "./facts.js";

const MAX_NOTE = 2000;
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const RESULTS = ["pass", "pass_with_findings", "fail"];

/** The stored inspection fields report drafting reads. */
export interface ReportInspection {
  status: string;
  assignees: string[];
  templateId: string;
  templateVersion: number;
  /** `submission.completedOn`, null before submission. */
  completedOn: string | null;
  /** `submission.revision`: how many events (in server order) were submitted. */
  revision: number | null;
  /** The stored `scoring` map, unchecked. */
  scoring: unknown;
  assetId?: string | null;
  /** Set by `approveReport` when the inspection was approved and locked. */
  report?: { reportId: string; draftId: string; sha256: string; pdfPath: string } | null;
}

export interface ReportSource {
  inspection: ReportInspection;
  /** The template version without server fields, unchecked. */
  template: unknown;
  timezone: string | null;
  events: RawEvent[];
  /**
   * `clientId` of the inspected asset's site, read when the report is
   * approved; null (or absent) when the site belongs to no client.
   */
  clientId?: string | null;
}

function isSeverity(value: unknown): value is Severity {
  return (SEVERITIES as readonly unknown[]).includes(value);
}

/** Reads the parts of the stored scoring that reports use; throws when it is not a final result. */
export function parseStoredScoring(value: unknown): ScoreResult {
  const bad = () => new ReportFactsError("The stored scoring is not a final result.");
  if (typeof value !== "object" || value === null) throw bad();
  const scoring = value as Record<string, unknown>;
  const result = scoring["result"];
  const due = scoring["reinspectionDue"];
  const highest = scoring["highestSeverity"];
  const failedRules = scoring["failedRules"];
  if (typeof result !== "string" || !RESULTS.includes(result)) throw bad();
  if (typeof due !== "string" || !DATE.test(due)) throw bad();
  if (highest !== null && !isSeverity(highest)) throw bad();
  if (!Array.isArray(failedRules)) throw bad();
  const failures: RuleFailure[] = failedRules.map((item) => {
    const rule = item as Record<string, unknown>;
    if (
      typeof rule !== "object" ||
      rule === null ||
      typeof rule["ruleId"] !== "string" ||
      typeof rule["questionId"] !== "string" ||
      !isSeverity(rule["severity"]) ||
      typeof rule["action"] !== "string"
    ) {
      throw bad();
    }
    return {
      ruleId: rule["ruleId"],
      questionId: rule["questionId"],
      severity: rule["severity"],
      action: rule["action"],
    };
  });
  return {
    result: result as ScoreResult["result"],
    highestSeverity: highest,
    failedRules: failures,
    skippedRules: [],
    missingRequired: [],
    missingPhotos: [],
    invalidAnswers: [],
    score: { passed: 0, evaluated: 0 },
    reinspectionDue: due,
  };
}

/**
 * Builds the report facts of a submitted inspection. Throws
 * `ReportFactsError` or `TemplateValidationError` when the stored data
 * cannot be used.
 */
export function factsFromSource(inspectionId: string, source: ReportSource): ReportFacts {
  const { inspection } = source;
  if (inspection.completedOn === null || !DATE.test(inspection.completedOn)) {
    throw new ReportFactsError("The inspection has no completion date.");
  }
  const { revision } = inspection;
  if (revision === null || !Number.isInteger(revision) || revision < 0) {
    throw new ReportFactsError("The inspection has no submitted revision.");
  }
  const template = parseTemplate(source.template);
  // Exactly the log that was submitted: anything after it is not part of the report.
  const submitted = serverOrder(source.events).ordered.slice(0, revision);
  const folded = foldEvents(inspection, template, source.timezone ?? "UTC", submitted);
  const ignored = new Set(folded.ignoredEvents.map((event) => event.eventId));
  const assignees = new Set(inspection.assignees);
  const notes = submitted
    .filter(
      (event) =>
        !ignored.has(event.id) &&
        event.data["type"] === "note" &&
        assignees.has(String(event.data["authorUid"])) &&
        isText(event.data["value"], MAX_NOTE),
    )
    .map((event) => ({
      questionId: typeof event.data["questionId"] === "string" ? event.data["questionId"] : null,
      text: String(event.data["value"]),
    }));
  return buildReportFacts({
    inspectionId,
    template,
    answers: Object.fromEntries(Object.entries(folded.answers).map(([id, answer]) => [id, answer.value])),
    scoring: parseStoredScoring(inspection.scoring),
    completedOn: inspection.completedOn,
    notes,
  });
}
