/**
 * Checklist template versions: types and validation.
 *
 * The JSON shape, issue codes and paths are identical to the Dart model in
 * `packages/fieldproof_core/lib/src/templates/`. The shared fixtures in
 * `fixtures/scoring-golden/invalid-templates/` check that both validators
 * report the same issues.
 */

export const QUESTION_TYPES = ["yes_no", "choice", "number", "text"] as const;
export type QuestionType = (typeof QUESTION_TYPES)[number];

export const RULE_OPERATORS = ["eq", "neq", "lt", "lte", "gt", "gte", "in", "not_in"] as const;
export type RuleOperator = (typeof RULE_OPERATORS)[number];

/** Least to most serious. Any critical failure fails the inspection. */
export const SEVERITIES = ["minor", "major", "critical"] as const;
export type Severity = (typeof SEVERITIES)[number];

/** Operators that may test answers to each question type. */
export const OPERATORS_BY_TYPE: Readonly<Record<QuestionType, readonly RuleOperator[]>> = {
  yes_no: ["eq", "neq"],
  choice: ["eq", "neq", "in", "not_in"],
  number: ["eq", "neq", "lt", "lte", "gt", "gte"],
  text: [],
};

export interface ChoiceOption {
  id: string;
  label: string;
}

export interface Question {
  id: string;
  type: QuestionType;
  prompt: string;
  required: boolean;
  options?: ChoiceOption[];
  min?: number;
  max?: number;
  unit?: string;
}

export type RuleValue = boolean | number | string | string[];

export interface ScoringRule {
  id: string;
  /** The rule fails when this condition holds. */
  when: { questionId: string; operator: RuleOperator; value: RuleValue };
  severity: Severity;
  action: string;
}

export interface ReinspectionDays {
  pass: number;
  minor: number;
  major: number;
  critical: number;
}

/** One version of a checklist template (`orgs/{o}/templates/{t}/versions/{v}`). */
export interface TemplateVersion {
  templateId: string;
  version: number;
  title: string;
  assetType: string;
  questions: Question[];
  rules: ScoringRule[];
  /** IDs of questions that need at least one accepted photo. */
  requiredPhotos: string[];
  reinspectionDays: ReinspectionDays;
}

export interface TemplateIssue {
  code: string;
  /** Location such as `rules[2].when.value`, or `$` for the whole document. */
  path: string;
}

export class TemplateValidationError extends Error {
  constructor(readonly issues: readonly TemplateIssue[]) {
    super(`Invalid template version: ${issues.map((i) => `${i.code} at ${i.path}`).join("; ")}`);
    this.name = "TemplateValidationError";
  }
}

/** Template IDs: lowercase slugs of 3–40 characters (like org IDs). */
export const TEMPLATE_ID_PATTERN = /^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/;
/** Question, option, rule and asset type IDs: snake_case, 1–40 characters. */
export const ITEM_ID_PATTERN = /^[a-z][a-z0-9_]{0,39}$/;

/** Limits shared with the Dart validator (`TemplateLimits`). */
export const LIMITS = {
  maxVersion: 9999,
  maxQuestions: 200,
  maxRules: 200,
  minOptions: 2,
  maxOptions: 50,
  maxTitle: 120,
  maxPrompt: 300,
  maxLabel: 80,
  maxAction: 200,
  maxUnit: 16,
  maxAbsNumber: 1e9,
  maxDays: 3650,
} as const;

const BLANK = /^\s*$/;

type Json = Record<string, unknown>;

export function isObject(value: unknown): value is Json {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/** A JSON number with no fractional part (`2` or `2.0`). */
export function isJsonInteger(value: unknown): value is number {
  return typeof value === "number" && Number.isInteger(value);
}

/** A finite number within ±`LIMITS.maxAbsNumber`. */
export function isBoundedNumber(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value) && Math.abs(value) <= LIMITS.maxAbsNumber;
}

/** A non-blank string of at most `max` UTF-16 code units. */
export function isText(value: unknown, max: number): value is string {
  return typeof value === "string" && !BLANK.test(value) && value.length <= max;
}

const TOP_LEVEL_KEYS = [
  "templateId",
  "version",
  "title",
  "assetType",
  "questions",
  "rules",
  "requiredPhotos",
  "reinspectionDays",
];
const QUESTION_KEYS = ["id", "type", "prompt", "required"];
const QUESTION_TYPE_KEYS: Record<QuestionType, string[]> = {
  yes_no: [],
  choice: ["options"],
  number: ["min", "max", "unit"],
  text: [],
};
const RULE_KEYS = ["id", "when", "severity", "action"];
const WHEN_KEYS = ["questionId", "operator", "value"];
const DAY_KEYS = ["pass", "minor", "major", "critical"] as const;

const has = (json: Json, key: string): boolean => Object.prototype.hasOwnProperty.call(json, key);

/** Code-unit order, the same as Dart's `String.compareTo`. */
function compareStrings(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

class Issues {
  private readonly list: TemplateIssue[] = [];

  add(code: string, path: string): void {
    this.list.push({ code, path });
  }

  checkKeys(json: Json, required: readonly string[], allowed: readonly string[], path: string): void {
    const at = (key: string) => (path === "" ? key : `${path}.${key}`);
    for (const key of required) if (!has(json, key)) this.add("missing_field", at(key));
    for (const key of Object.keys(json)) if (!allowed.includes(key)) this.add("unknown_field", at(key));
  }

  checkText(value: unknown, max: number, path: string): void {
    if (typeof value !== "string") this.add("invalid_type", path);
    else if (!isText(value, max)) this.add("invalid_text", path);
  }

  sorted(): TemplateIssue[] {
    return [...this.list].sort((a, b) => compareStrings(a.path, b.path) || compareStrings(a.code, b.code));
  }
}

interface QuestionInfo {
  id: string;
  type: QuestionType;
  optionIds: Set<string>;
}

/**
 * Checks a template version's JSON and returns every issue, sorted by path
 * then code. An empty list means `parseTemplate` will succeed.
 */
export function validateTemplate(json: unknown): TemplateIssue[] {
  const issues = new Issues();
  if (!isObject(json)) {
    issues.add("invalid_type", "$");
    return issues.sorted();
  }
  issues.checkKeys(json, TOP_LEVEL_KEYS, TOP_LEVEL_KEYS, "");

  if (has(json, "templateId")) {
    const templateId = json["templateId"];
    if (typeof templateId !== "string") issues.add("invalid_type", "templateId");
    else if (!TEMPLATE_ID_PATTERN.test(templateId)) issues.add("invalid_id", "templateId");
  }

  if (has(json, "version")) {
    const version = json["version"];
    if (typeof version !== "number") issues.add("invalid_type", "version");
    else if (!isJsonInteger(version) || version < 1 || version > LIMITS.maxVersion) {
      issues.add("invalid_version", "version");
    }
  }

  if (has(json, "title")) issues.checkText(json["title"], LIMITS.maxTitle, "title");

  if (has(json, "assetType")) {
    const assetType = json["assetType"];
    if (typeof assetType !== "string") issues.add("invalid_type", "assetType");
    else if (!ITEM_ID_PATTERN.test(assetType)) issues.add("invalid_id", "assetType");
  }

  // Usable rule and photo targets: valid ID (first occurrence wins), known type.
  const questions = new Map<string, QuestionInfo>();
  if (has(json, "questions")) {
    const list = json["questions"];
    if (!Array.isArray(list)) issues.add("invalid_type", "questions");
    else {
      if (list.length === 0) issues.add("too_few", "questions");
      if (list.length > LIMITS.maxQuestions) issues.add("too_many", "questions");
      const seen = new Set<string>();
      list.forEach((question: unknown, i) => {
        const info = checkQuestion(question, `questions[${i}]`, seen, issues);
        if (info !== null && !questions.has(info.id)) questions.set(info.id, info);
      });
    }
  }

  if (has(json, "rules")) {
    const list = json["rules"];
    if (!Array.isArray(list)) issues.add("invalid_type", "rules");
    else {
      if (list.length > LIMITS.maxRules) issues.add("too_many", "rules");
      const seen = new Set<string>();
      list.forEach((rule: unknown, i) => checkRule(rule, `rules[${i}]`, seen, questions, issues));
    }
  }

  if (has(json, "requiredPhotos")) {
    const list = json["requiredPhotos"];
    if (!Array.isArray(list)) issues.add("invalid_type", "requiredPhotos");
    else {
      const seen = new Set<string>();
      list.forEach((id: unknown, i) => {
        const path = `requiredPhotos[${i}]`;
        if (typeof id !== "string") issues.add("invalid_type", path);
        else if (!questions.has(id)) issues.add("unknown_question", path);
        else if (seen.has(id)) issues.add("duplicate_id", path);
        else seen.add(id);
      });
    }
  }

  if (has(json, "reinspectionDays")) checkDays(json["reinspectionDays"], issues);

  return issues.sorted();
}

function checkQuestion(json: unknown, path: string, seenIds: Set<string>, issues: Issues): QuestionInfo | null {
  if (!isObject(json)) {
    issues.add("invalid_type", path);
    return null;
  }

  let type: QuestionType | null = null;
  if (has(json, "type")) {
    const rawType = json["type"];
    if (typeof rawType !== "string") issues.add("invalid_type", `${path}.type`);
    else if (!(QUESTION_TYPES as readonly string[]).includes(rawType)) {
      issues.add("unknown_question_type", `${path}.type`);
    } else type = rawType as QuestionType;
  }
  // With an unknown type, accept any type-specific key rather than guess.
  const optional = type === null ? Object.values(QUESTION_TYPE_KEYS).flat() : QUESTION_TYPE_KEYS[type];
  issues.checkKeys(json, QUESTION_KEYS, [...QUESTION_KEYS, ...optional], path);

  let id: string | null = null;
  if (has(json, "id")) {
    const rawId = json["id"];
    if (typeof rawId !== "string") issues.add("invalid_type", `${path}.id`);
    else if (!ITEM_ID_PATTERN.test(rawId)) issues.add("invalid_id", `${path}.id`);
    else if (seenIds.has(rawId)) issues.add("duplicate_id", `${path}.id`);
    else {
      seenIds.add(rawId);
      id = rawId;
    }
  }

  if (has(json, "prompt")) issues.checkText(json["prompt"], LIMITS.maxPrompt, `${path}.prompt`);
  if (has(json, "required") && typeof json["required"] !== "boolean") {
    issues.add("invalid_type", `${path}.required`);
  }

  const optionIds = new Set<string>();
  if (type === "choice" && has(json, "options")) {
    const options = json["options"];
    if (!Array.isArray(options)) issues.add("invalid_type", `${path}.options`);
    else {
      if (options.length < LIMITS.minOptions) issues.add("too_few", `${path}.options`);
      if (options.length > LIMITS.maxOptions) issues.add("too_many", `${path}.options`);
      options.forEach((option: unknown, i) => {
        const optionPath = `${path}.options[${i}]`;
        if (!isObject(option)) {
          issues.add("invalid_type", optionPath);
          return;
        }
        issues.checkKeys(option, ["id", "label"], ["id", "label"], optionPath);
        if (has(option, "id")) {
          const optionId = option["id"];
          if (typeof optionId !== "string") issues.add("invalid_type", `${optionPath}.id`);
          else if (!ITEM_ID_PATTERN.test(optionId)) issues.add("invalid_id", `${optionPath}.id`);
          else if (optionIds.has(optionId)) issues.add("duplicate_id", `${optionPath}.id`);
          else optionIds.add(optionId);
        }
        if (has(option, "label")) issues.checkText(option["label"], LIMITS.maxLabel, `${optionPath}.label`);
      });
    }
  }

  if (type === "number") {
    for (const key of ["min", "max"]) {
      if (has(json, key) && !isBoundedNumber(json[key])) {
        issues.add(typeof json[key] === "number" ? "invalid_value" : "invalid_type", `${path}.${key}`);
      }
    }
    const min = json["min"];
    const max = json["max"];
    if (isBoundedNumber(min) && isBoundedNumber(max) && min > max) issues.add("invalid_bounds", path);
    if (has(json, "unit")) issues.checkText(json["unit"], LIMITS.maxUnit, `${path}.unit`);
  }

  return id === null || type === null ? null : { id, type, optionIds };
}

function checkRule(
  json: unknown,
  path: string,
  seenIds: Set<string>,
  questions: Map<string, QuestionInfo>,
  issues: Issues,
): void {
  if (!isObject(json)) {
    issues.add("invalid_type", path);
    return;
  }
  issues.checkKeys(json, RULE_KEYS, RULE_KEYS, path);

  if (has(json, "id")) {
    const id = json["id"];
    if (typeof id !== "string") issues.add("invalid_type", `${path}.id`);
    else if (!ITEM_ID_PATTERN.test(id)) issues.add("invalid_id", `${path}.id`);
    else if (seenIds.has(id)) issues.add("duplicate_id", `${path}.id`);
    else seenIds.add(id);
  }

  if (has(json, "severity")) {
    const severity = json["severity"];
    if (typeof severity !== "string") issues.add("invalid_type", `${path}.severity`);
    else if (!(SEVERITIES as readonly string[]).includes(severity)) issues.add("unknown_severity", `${path}.severity`);
  }

  if (has(json, "action")) issues.checkText(json["action"], LIMITS.maxAction, `${path}.action`);

  if (!has(json, "when")) return;
  const when = json["when"];
  const whenPath = `${path}.when`;
  if (!isObject(when)) {
    issues.add("invalid_type", whenPath);
    return;
  }
  issues.checkKeys(when, WHEN_KEYS, WHEN_KEYS, whenPath);

  let question: QuestionInfo | undefined;
  if (has(when, "questionId")) {
    const questionId = when["questionId"];
    if (typeof questionId !== "string") issues.add("invalid_type", `${whenPath}.questionId`);
    else {
      question = questions.get(questionId);
      if (question === undefined) issues.add("unknown_question", `${whenPath}.questionId`);
    }
  }

  let operator: RuleOperator | null = null;
  if (has(when, "operator")) {
    const rawOperator = when["operator"];
    if (typeof rawOperator !== "string") issues.add("invalid_type", `${whenPath}.operator`);
    else if (!(RULE_OPERATORS as readonly string[]).includes(rawOperator)) {
      issues.add("unknown_operator", `${whenPath}.operator`);
    } else {
      operator = rawOperator as RuleOperator;
      if (question !== undefined && !OPERATORS_BY_TYPE[question.type].includes(operator)) {
        issues.add("operator_not_allowed", `${whenPath}.operator`);
        operator = null;
      }
    }
  }

  // The value can only be judged against a known question and operator.
  if (question === undefined || operator === null || !has(when, "value")) return;
  const value = when["value"];
  const valuePath = `${whenPath}.value`;
  switch (question.type) {
    case "yes_no":
      if (typeof value !== "boolean") issues.add("invalid_value", valuePath);
      break;
    case "number":
      if (!isBoundedNumber(value)) issues.add("invalid_value", valuePath);
      break;
    case "choice":
      if (operator === "in" || operator === "not_in") {
        if (!Array.isArray(value) || value.length === 0) {
          issues.add("invalid_value", valuePath);
          return;
        }
        const seen = new Set<string>();
        value.forEach((item: unknown, i) => {
          if (typeof item !== "string") issues.add("invalid_value", `${valuePath}[${i}]`);
          else if (!question.optionIds.has(item)) issues.add("unknown_option", `${valuePath}[${i}]`);
          else if (seen.has(item)) issues.add("duplicate_id", `${valuePath}[${i}]`);
          else seen.add(item);
        });
      } else if (typeof value !== "string") issues.add("invalid_value", valuePath);
      else if (!question.optionIds.has(value)) issues.add("unknown_option", valuePath);
      break;
    case "text":
      // No operator is allowed for text, so this is unreachable.
      break;
  }
}

function checkDays(json: unknown, issues: Issues): void {
  const path = "reinspectionDays";
  if (!isObject(json)) {
    issues.add("invalid_type", path);
    return;
  }
  issues.checkKeys(json, DAY_KEYS, DAY_KEYS, path);
  const days: number[] = [];
  for (const key of DAY_KEYS) {
    if (!has(json, key)) continue;
    const value = json[key];
    if (typeof value !== "number") issues.add("invalid_type", `${path}.${key}`);
    else if (!isJsonInteger(value) || value < 1 || value > LIMITS.maxDays) issues.add("invalid_days", `${path}.${key}`);
    else days.push(value);
  }
  // Worse findings must not wait longer: pass ≥ minor ≥ major ≥ critical.
  if (days.length === DAY_KEYS.length) {
    for (let i = 1; i < days.length; i++) {
      if (days[i]! > days[i - 1]!) {
        issues.add("days_out_of_order", path);
        break;
      }
    }
  }
}

/**
 * Validates `json` and returns it as a typed template version (a deep copy
 * with only known fields). Throws `TemplateValidationError` listing every issue.
 */
export function parseTemplate(json: unknown): TemplateVersion {
  const issues = validateTemplate(json);
  if (issues.length > 0) throw new TemplateValidationError(issues);
  // Validated above; a JSON round trip gives an independent copy.
  return JSON.parse(JSON.stringify(json)) as TemplateVersion;
}
