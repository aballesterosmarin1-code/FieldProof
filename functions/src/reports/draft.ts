/**
 * Report draft content and its validator.
 *
 * Whatever writes a draft (a model, or a supervisor editing one) is
 * untrusted: the content is accepted only when it agrees with the facts.
 * Every issue has a stable code and a path, sorted by path then code, so
 * the console can explain it and tests can compare it.
 */
import type { ReportFacts } from "./facts.js";

export interface ReportFinding {
  questionId: string;
  text: string;
}

export interface ReportDraftContent {
  summary: string;
  /** One per failed question. */
  findings: ReportFinding[];
  /** Chosen only from the failed rules' actions. */
  nextSteps: string[];
  limitations: string[];
  /** Must equal the computed re-inspection date. */
  reinspectionDue: string;
}

export type DraftIssueCode =
  | "invalid_shape"
  | "unexpected_field"
  | "too_long"
  | "too_many"
  | "unsafe_text"
  | "unknown_question"
  | "question_not_failed"
  | "duplicate_question"
  | "missing_finding"
  | "action_not_allowed"
  | "duplicate_action"
  | "reinspection_mismatch"
  | "date_not_in_facts"
  | "severity_not_in_results"
  | "contradicts_result";

export interface DraftIssue {
  code: DraftIssueCode;
  /** Such as `findings[1].questionId`, or `$` for the whole draft. */
  path: string;
  /** The question or value concerned, when the path alone does not say. */
  ref?: string;
}

export const LIMITS = {
  summary: 1000,
  findingText: 500,
  findings: 50,
  nextSteps: 20,
  limitation: 300,
  limitations: 5,
} as const;

const FIELDS = ["summary", "findings", "nextSteps", "limitations", "reinspectionDue"];
const DATE = /\b\d{4}-\d{2}-\d{2}\b/g;
const MONTH =
  "(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\\.?";
/**
 * Dates written any other way than `YYYY-MM-DD` (`21/12/2026`, `2026.12.21`,
 * `Dec 21`, `21 December`, `December 2026`). The facts only carry ISO dates,
 * so these can never be checked against them and are refused.
 */
const OTHER_DATE = new RegExp(
  [
    "\\b\\d{1,2}[./]\\d{1,2}[./]\\d{2,4}\\b",
    "\\b\\d{4}[./]\\d{1,2}[./]\\d{1,2}\\b",
    `\\b${MONTH}\\s+\\d{1,4}(?:st|nd|rd|th)?(?![\\w])`,
    `\\b\\d{1,2}(?:st|nd|rd|th)?\\s+(?:of\\s+)?${MONTH}(?![a-z])`,
  ].join("|"),
  "gi",
);
// Links, markup, invisible or control characters (other than a line break),
// line/paragraph separators and digits of other scripts. Checked on the text
// as written and after NFKC, so full-width look-alikes count too.
const UNSAFE =
  /https?:|www\.|mailto:|[<>`]|\[[^\]]*\]\(|[\p{Cf}\p{Zl}\p{Zp}]|[\u0000-\u0009\u000B-\u001F\u007F-\u009F]|(?![0-9])\p{Nd}/u;
const SEVERITY_WORDS = /\b(minor|major|critical)\b/gi;
const NEGATIVE = /\b(fail|fails|failed|failing|failure|failures)\b/i;
const POSITIVE = /\b(pass|passes|passed|passing)\b/i;
const CLEAN = /\b(no findings|no defects|no issues|no problems|all checks passed|fully compliant)\b/i;

export class DraftShapeError extends Error {
  constructor(readonly issues: DraftIssue[]) {
    super("The draft does not have the expected shape.");
    this.name = "DraftShapeError";
  }
}

function sortIssues(issues: DraftIssue[]): DraftIssue[] {
  const key = (issue: DraftIssue) => `${issue.path}\u0000${issue.code}\u0000${issue.ref ?? ""}`;
  return [...issues].sort((a, b) => (key(a) < key(b) ? -1 : key(a) > key(b) ? 1 : 0));
}

function isObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function text(value: unknown, path: string, max: number, issues: DraftIssue[]): string {
  if (typeof value !== "string" || value.trim().length === 0) {
    issues.push({ code: "invalid_shape", path });
    return "";
  }
  if (value.length > max) issues.push({ code: "too_long", path });
  if (UNSAFE.test(value) || UNSAFE.test(value.normalize("NFKC"))) issues.push({ code: "unsafe_text", path });
  return value.trim();
}

function list(value: unknown, path: string, max: number, issues: DraftIssue[]): unknown[] {
  if (!Array.isArray(value)) {
    issues.push({ code: "invalid_shape", path });
    return [];
  }
  if (value.length > max) {
    issues.push({ code: "too_many", path });
    return value.slice(0, max);
  }
  return value;
}

/**
 * Checks the shape of untrusted draft JSON (a model's output or an edit).
 * Throws `DraftShapeError` with every issue found; returns trimmed content.
 */
export function parseDraftContent(json: unknown): ReportDraftContent {
  const issues: DraftIssue[] = [];
  if (!isObject(json)) throw new DraftShapeError([{ code: "invalid_shape", path: "$" }]);
  for (const key of Object.keys(json).sort()) {
    if (!FIELDS.includes(key)) issues.push({ code: "unexpected_field", path: key });
  }
  const summary = text(json["summary"], "summary", LIMITS.summary, issues);
  const findings = list(json["findings"], "findings", LIMITS.findings, issues).map((item, i) => {
    const path = `findings[${i}]`;
    if (!isObject(item)) {
      issues.push({ code: "invalid_shape", path });
      return { questionId: "", text: "" };
    }
    for (const key of Object.keys(item).sort()) {
      if (key !== "questionId" && key !== "text") issues.push({ code: "unexpected_field", path: `${path}.${key}` });
    }
    const questionId = item["questionId"];
    if (typeof questionId !== "string" || questionId.length === 0 || questionId.length > 64) {
      issues.push({ code: "invalid_shape", path: `${path}.questionId` });
    }
    return {
      questionId: typeof questionId === "string" ? questionId : "",
      text: text(item["text"], `${path}.text`, LIMITS.findingText, issues),
    };
  });
  const nextSteps = list(json["nextSteps"], "nextSteps", LIMITS.nextSteps, issues).map((step, i) =>
    text(step, `nextSteps[${i}]`, LIMITS.limitation, issues),
  );
  const limitations = list(json["limitations"], "limitations", LIMITS.limitations, issues).map((item, i) =>
    text(item, `limitations[${i}]`, LIMITS.limitation, issues),
  );
  const due = json["reinspectionDue"];
  if (typeof due !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(due)) {
    issues.push({ code: "invalid_shape", path: "reinspectionDue" });
  }
  if (issues.length > 0) throw new DraftShapeError(sortIssues(issues));
  return { summary, findings, nextSteps, limitations, reinspectionDue: due as string };
}

function folded(text: string): string {
  return text.normalize("NFKC").toLowerCase();
}

function longestFirst(values: string[]): string[] {
  return [...new Set(values.map(folded))].sort((a, b) => b.length - a.length);
}

/**
 * Template text that may be quoted without it being a claim, longest first:
 * question prompts everywhere ("Does the valve pass the leak test?"), and a
 * question's answer label (not text answers, which technicians type) only
 * in that question's own finding. An answer label such as "Passed" in the
 * summary is a claim about the inspection, not a quote. Notes are never
 * removed: a note is technician free text and may carry instructions.
 */
function quotable(facts: ReportFacts, questionId: string | null): string[] {
  const prompts = facts.questions.map((q) => q.prompt);
  const question = facts.questions.find((q) => q.questionId === questionId);
  const answer =
    question !== undefined && question.type !== "text" && question.answer !== null && question.answer.length >= 3
      ? [question.answer]
      : [];
  return longestFirst([...prompts, ...answer]);
}

function withoutQuotes(text: string, quotes: string[]): string {
  let rest = folded(text);
  for (const quote of quotes) rest = rest.split(quote).join(" ");
  return rest;
}

/** Narrative fields whose wording must agree with the result. */
function narrative(content: ReportDraftContent): { path: string; text: string; questionId: string | null }[] {
  return [
    { path: "summary", text: content.summary, questionId: null },
    ...content.findings.map((finding, i) => ({ path: `findings[${i}].text`, text: finding.text, questionId: finding.questionId })),
    ...content.limitations.map((item, i) => ({ path: `limitations[${i}]`, text: item, questionId: null })),
  ];
}

/**
 * Checks well-formed content against the facts. Returns every issue,
 * sorted; an empty list means the draft may be shown for review.
 *
 * - every finding names a question that exists and failed, once, and every
 *   failed question has a finding;
 * - next steps are failed rules' actions, each once;
 * - the re-inspection date equals the computed one, and no other date than
 *   it or the completion date appears in the text, in any spelling;
 * - severity words name only severities of failed rules;
 * - the wording does not contradict the result (a conservative word list:
 *   see docs/reports/drafts.md).
 */
export function validateDraft(content: ReportDraftContent, facts: ReportFacts): DraftIssue[] {
  const issues: DraftIssue[] = [];
  const known = new Set(facts.questions.map((q) => q.questionId));
  const failed = new Set(facts.failedQuestionIds);
  const seen = new Set<string>();
  content.findings.forEach((finding, i) => {
    const path = `findings[${i}].questionId`;
    if (!known.has(finding.questionId)) issues.push({ code: "unknown_question", path, ref: finding.questionId });
    else if (!failed.has(finding.questionId)) issues.push({ code: "question_not_failed", path, ref: finding.questionId });
    else if (seen.has(finding.questionId)) issues.push({ code: "duplicate_question", path, ref: finding.questionId });
    seen.add(finding.questionId);
  });
  for (const questionId of facts.failedQuestionIds) {
    if (!seen.has(questionId)) issues.push({ code: "missing_finding", path: "findings", ref: questionId });
  }

  const allowed = new Set(facts.allowedActions);
  const steps = new Set<string>();
  content.nextSteps.forEach((step, i) => {
    if (!allowed.has(step)) issues.push({ code: "action_not_allowed", path: `nextSteps[${i}]` });
    else if (steps.has(step)) issues.push({ code: "duplicate_action", path: `nextSteps[${i}]` });
    steps.add(step);
  });

  if (content.reinspectionDue !== facts.reinspectionDue) {
    issues.push({ code: "reinspection_mismatch", path: "reinspectionDue" });
  }

  const dates = new Set([facts.reinspectionDue, facts.completedOn]);
  const severities = new Set(facts.questions.flatMap((q) => q.failedRules.map((rule) => rule.severity)));
  for (const { path, text: original, questionId } of narrative(content)) {
    const text = withoutQuotes(original, quotable(facts, questionId));
    for (const date of text.match(DATE) ?? []) {
      if (!dates.has(date)) issues.push({ code: "date_not_in_facts", path, ref: date });
    }
    for (const date of text.match(OTHER_DATE) ?? []) {
      issues.push({ code: "date_not_in_facts", path, ref: date.replace(/\.$/, "") });
    }
    for (const word of new Set((text.match(SEVERITY_WORDS) ?? []).map((w) => w.toLowerCase()))) {
      if (!severities.has(word as never)) issues.push({ code: "severity_not_in_results", path, ref: word });
    }
    const contradicts =
      facts.result === "pass"
        ? NEGATIVE.test(text)
        : facts.result === "pass_with_findings"
          ? NEGATIVE.test(text) || CLEAN.test(text)
          : POSITIVE.test(text) || CLEAN.test(text);
    if (contradicts) issues.push({ code: "contradicts_result", path, ref: facts.result });
  }
  return sortIssues(issues);
}
