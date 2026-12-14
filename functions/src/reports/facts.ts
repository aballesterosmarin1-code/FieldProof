/**
 * Facts a report draft is written from.
 *
 * Built on the server from the submitted inspection only: the folded
 * answers, the authoritative scoring stored by `submitInspection`, the
 * template version and the technicians' notes. Free text (notes and text
 * answers) is data, never instructions: e-mail addresses and phone numbers
 * are masked here, and the prompt passes the facts as quoted JSON.
 */
import { createHash } from "node:crypto";

import type { RuleFailure, ScoreResult } from "../scoring/score.js";
import { canonicalJson } from "../templates/publishTemplateVersion.js";
import type { Question, Severity, TemplateVersion } from "../scoring/template.js";

/** Bumped when the facts change shape or content for the same inspection. */
export const FACTS_VERSION = 1;

/** Most notes passed to the model; later ones are counted, not sent. */
export const MAX_NOTES = 40;

export interface ReportFactQuestion {
  questionId: string;
  type: Question["type"];
  prompt: string;
  /** Answer in words (`yes`, an option label, `6 bar`), null when unanswered. */
  answer: string | null;
  /** Rules this answer failed, in template order. */
  failedRules: { ruleId: string; severity: Severity; action: string }[];
}

export interface ReportFacts {
  factsVersion: number;
  inspectionId: string;
  templateId: string;
  templateVersion: number;
  templateTitle: string;
  assetType: string;
  /** Authoritative result; never `incomplete` for a submitted inspection. */
  result: "pass" | "pass_with_findings" | "fail";
  highestSeverity: Severity | null;
  /** Org-local completion date (`YYYY-MM-DD`). */
  completedOn: string;
  reinspectionDue: string;
  /** Every template question, in template order. */
  questions: ReportFactQuestion[];
  /** IDs of questions with at least one failed rule, in template order. */
  failedQuestionIds: string[];
  /** The failed rules' actions, unique, in rule order: the only allowed next steps. */
  allowedActions: string[];
  /** Masked technician notes, in server order. */
  notes: { questionId: string | null; text: string }[];
  /** Notes beyond `MAX_NOTES`. */
  notesOmitted: number;
}

export interface ReportFactsInput {
  inspectionId: string;
  template: TemplateVersion;
  /** Folded answer values by question ID. */
  answers: Record<string, boolean | number | string>;
  scoring: ScoreResult;
  completedOn: string;
  /** Valid note events, in server order. */
  notes: { questionId: string | null; text: string }[];
}

export class ReportFactsError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "ReportFactsError";
  }
}

const EMAIL = /[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/g;
// A digit, then digits and separators, ending in a digit. Masked only when
// the run has seven or more digits and is not an ISO date, so quantities
// and dates stay readable.
const DIGIT_RUN = /\+?\(?\d[\d\s().\/-]*\d/g;

/** Replaces e-mail addresses with `[email]` and phone-like digit runs (≥ 7 digits) with `[phone]`. */
export function maskContacts(text: string): string {
  return text
    .replace(EMAIL, "[email]")
    .replace(DIGIT_RUN, (run) =>
      (run.match(/\d/g) ?? []).length >= 7 && !/^\d{4}-\d{2}-\d{2}$/.test(run) ? "[phone]" : run,
    );
}

function answerText(question: Question, value: boolean | number | string | undefined): string | null {
  if (value === undefined) return null;
  switch (question.type) {
    case "yes_no":
      return value === true ? "yes" : "no";
    case "choice":
      return question.options?.find((option) => option.id === value)?.label ?? String(value);
    case "number":
      return question.unit === undefined ? String(value) : `${value} ${question.unit}`;
    case "text":
      return maskContacts(String(value));
  }
}

/** Builds the facts; throws `ReportFactsError` for an unscored or incomplete inspection. */
export function buildReportFacts(input: ReportFactsInput): ReportFacts {
  const { template, scoring } = input;
  if (scoring.result === "incomplete" || scoring.reinspectionDue === null) {
    throw new ReportFactsError("The inspection has no final result.");
  }
  const failuresByQuestion = new Map<string, RuleFailure[]>();
  for (const failure of scoring.failedRules) {
    failuresByQuestion.set(failure.questionId, [...(failuresByQuestion.get(failure.questionId) ?? []), failure]);
  }
  const questions = template.questions.map((question) => ({
    questionId: question.id,
    type: question.type,
    prompt: question.prompt,
    answer: answerText(question, input.answers[question.id]),
    failedRules: (failuresByQuestion.get(question.id) ?? []).map(({ ruleId, severity, action }) => ({
      ruleId,
      severity,
      action,
    })),
  }));
  const allowedActions = [...new Set(scoring.failedRules.map((failure) => failure.action))];
  return {
    factsVersion: FACTS_VERSION,
    inspectionId: input.inspectionId,
    templateId: template.templateId,
    templateVersion: template.version,
    templateTitle: template.title,
    assetType: template.assetType,
    result: scoring.result,
    highestSeverity: scoring.highestSeverity,
    completedOn: input.completedOn,
    reinspectionDue: scoring.reinspectionDue,
    questions,
    failedQuestionIds: questions.filter((q) => q.failedRules.length > 0).map((q) => q.questionId),
    allowedActions,
    notes: input.notes.slice(0, MAX_NOTES).map((note) => ({
      questionId: note.questionId,
      text: maskContacts(note.text),
    })),
    notesOmitted: Math.max(0, input.notes.length - MAX_NOTES),
  };
}

/** SHA-256 of the canonical facts. Same inspection state → same digest. */
export function factsDigest(facts: ReportFacts): string {
  return createHash("sha256").update(canonicalJson(facts)).digest("hex");
}
