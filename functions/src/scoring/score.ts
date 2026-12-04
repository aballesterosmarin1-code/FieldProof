/**
 * Authoritative inspection scoring.
 *
 * The Dart engine in `packages/fieldproof_core` (`scoreInspection`) is a
 * preview port of this file for offline use; both must produce the same JSON
 * for every fixture in `fixtures/scoring-golden/`. When they disagree, this
 * engine wins.
 */
import { addDays, parseLocalDate } from "./localDate.js";
import {
  isBoundedNumber,
  isObject,
  isText,
  SEVERITIES,
  type Question,
  type ScoringRule,
  type Severity,
  type TemplateVersion,
} from "./template.js";

export type InspectionResult = "pass" | "pass_with_findings" | "fail" | "incomplete";

/** Maximum length of a text answer, in UTF-16 code units. */
export const MAX_TEXT_ANSWER = 2000;

export interface ScoringInput {
  /** Folded answers by question ID. `null` means "not answered". */
  answers: Record<string, unknown>;
  /** IDs of questions that have at least one accepted photo. */
  photos: string[];
  /** Completion date in the org's timezone (`YYYY-MM-DD`). */
  completedOn: string;
}

export interface RuleFailure {
  ruleId: string;
  questionId: string;
  severity: Severity;
  action: string;
}

export interface InvalidAnswer {
  questionId: string;
  reason: "unknown_question" | "invalid_value";
}

export interface ScoreResult {
  result: InspectionResult;
  highestSeverity: Severity | null;
  /** In template rule order. */
  failedRules: RuleFailure[];
  /** Rules not evaluated because their question has no valid answer. */
  skippedRules: string[];
  missingRequired: string[];
  missingPhotos: string[];
  /** Sorted by question ID. */
  invalidAnswers: InvalidAnswer[];
  score: { passed: number; evaluated: number };
  /** Null while the inspection is incomplete. */
  reinspectionDue: string | null;
}

export class ScoringInputError extends Error {
  constructor(
    readonly code: "invalid_input" | "invalid_completed_on",
    message: string,
  ) {
    super(message);
    this.name = "ScoringInputError";
  }
}

/** Validates untrusted `{answers, photos, completedOn}`. */
export function parseScoringInput(json: unknown): ScoringInput {
  if (!isObject(json)) throw new ScoringInputError("invalid_input", "Expected an object.");
  const keys = Object.keys(json);
  const expected = ["answers", "photos", "completedOn"];
  if (keys.length !== expected.length || !keys.every((key) => expected.includes(key))) {
    throw new ScoringInputError("invalid_input", "Expected exactly answers, photos and completedOn.");
  }
  const { answers, photos, completedOn } = json;
  if (!isObject(answers)) {
    throw new ScoringInputError("invalid_input", "answers must be an object keyed by question ID.");
  }
  if (!Array.isArray(photos) || photos.some((photo) => typeof photo !== "string")) {
    throw new ScoringInputError("invalid_input", "photos must be a list of question IDs.");
  }
  if (typeof completedOn !== "string") {
    throw new ScoringInputError("invalid_completed_on", "completedOn must be a YYYY-MM-DD string.");
  }
  if (parseLocalDate(completedOn) === null) {
    throw new ScoringInputError("invalid_completed_on", "completedOn must be a real YYYY-MM-DD date.");
  }
  return { answers: { ...answers }, photos: [...(photos as string[])], completedOn };
}

/** Code-unit order, the same as Dart's `List<String>.sort()`. */
function compareStrings(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

/** Scores one inspection. `template` must come from `parseTemplate`. */
export function scoreInspection(template: TemplateVersion, input: ScoringInput): ScoreResult {
  const byId = new Map(template.questions.map((question) => [question.id, question]));
  const valid = new Map<string, boolean | number | string>();
  const invalidAnswers: InvalidAnswer[] = [];
  for (const id of Object.keys(input.answers).sort(compareStrings)) {
    const value = input.answers[id];
    const question = byId.get(id);
    if (question === undefined) invalidAnswers.push({ questionId: id, reason: "unknown_question" });
    else if (value === null) {
      // Cleared or never answered.
    } else if (!isValidAnswer(question, value)) invalidAnswers.push({ questionId: id, reason: "invalid_value" });
    else valid.set(id, value);
  }

  const missingRequired = template.questions.filter((q) => q.required && !valid.has(q.id)).map((q) => q.id);
  const photos = new Set(input.photos);
  const missingPhotos = template.requiredPhotos.filter((id) => !photos.has(id));

  const failedRules: RuleFailure[] = [];
  const skippedRules: string[] = [];
  let passed = 0;
  let highest: Severity | null = null;
  for (const rule of template.rules) {
    const answer = valid.get(rule.when.questionId);
    if (answer === undefined) skippedRules.push(rule.id);
    else if (conditionHolds(rule.when, answer)) {
      failedRules.push({
        ruleId: rule.id,
        questionId: rule.when.questionId,
        severity: rule.severity,
        action: rule.action,
      });
      if (highest === null || SEVERITIES.indexOf(rule.severity) > SEVERITIES.indexOf(highest)) {
        highest = rule.severity;
      }
    } else passed++;
  }

  let result: InspectionResult;
  if (missingRequired.length > 0 || missingPhotos.length > 0) result = "incomplete";
  else if (highest === "critical") result = "fail";
  else if (highest !== null) result = "pass_with_findings";
  else result = "pass";

  const days = template.reinspectionDays[highest ?? "pass"];
  return {
    result,
    highestSeverity: highest,
    failedRules,
    skippedRules,
    missingRequired,
    missingPhotos,
    invalidAnswers,
    score: { passed, evaluated: passed + failedRules.length },
    reinspectionDue: result === "incomplete" ? null : addDays(input.completedOn, days),
  };
}

/** Whether `value` is an acceptable answer to `question`. */
export function isValidAnswer(question: Question, value: unknown): value is boolean | number | string {
  switch (question.type) {
    case "yes_no":
      return typeof value === "boolean";
    case "choice":
      return typeof value === "string" && (question.options ?? []).some((option) => option.id === value);
    case "number":
      return (
        isBoundedNumber(value) &&
        (question.min === undefined || value >= question.min) &&
        (question.max === undefined || value <= question.max)
      );
    case "text":
      return isText(value, MAX_TEXT_ANSWER);
  }
}

/** Whether `condition` holds for a valid `answer`. */
export function conditionHolds(condition: ScoringRule["when"], answer: boolean | number | string): boolean {
  const expected = condition.value;
  switch (condition.operator) {
    case "eq":
      return answer === expected;
    case "neq":
      return answer !== expected;
    case "lt":
      return (answer as number) < (expected as number);
    case "lte":
      return (answer as number) <= (expected as number);
    case "gt":
      return (answer as number) > (expected as number);
    case "gte":
      return (answer as number) >= (expected as number);
    case "in":
      return (expected as string[]).includes(answer as string);
    case "not_in":
      return !(expected as string[]).includes(answer as string);
  }
}
