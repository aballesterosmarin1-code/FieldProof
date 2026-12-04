import { describe, expect, it } from "vitest";

import {
  addDays,
  localDateIn,
  parseLocalDate,
  parseScoringInput,
  parseTemplate,
  QUESTION_TYPES,
  RULE_OPERATORS,
  scoreInspection,
  SEVERITIES,
  validateTemplate,
} from "../src/scoring/index.js";

const ladder = () => ({
  templateId: "ladder-monthly",
  version: 3,
  title: "Monthly ladder check",
  assetType: "ladder",
  questions: [{ id: "feet_ok", type: "yes_no", prompt: "Are the anti-slip feet intact?", required: true }],
  rules: [
    {
      id: "feet_worn",
      when: { questionId: "feet_ok", operator: "eq", value: false },
      severity: "critical",
      action: "Remove from use",
    },
  ],
  requiredPhotos: [] as string[],
  reinspectionDays: { pass: 30, minor: 30, major: 7, critical: 1 },
});

describe("wire names", () => {
  it("match the Dart model", () => {
    expect(QUESTION_TYPES).toEqual(["yes_no", "choice", "number", "text"]);
    expect(RULE_OPERATORS).toEqual(["eq", "neq", "lt", "lte", "gt", "gte", "in", "not_in"]);
    expect(SEVERITIES).toEqual(["minor", "major", "critical"]);
  });
});

describe("parseTemplate", () => {
  it("returns an independent copy", () => {
    const json = ladder();
    const template = parseTemplate(json);
    json.questions[0]!.prompt = "changed";
    expect(template.questions[0]!.prompt).toBe("Are the anti-slip feet intact?");
  });

  it("counts text length in UTF-16 code units like Dart", () => {
    expect(validateTemplate({ ...ladder(), title: "🧯".repeat(60) })).toEqual([]);
    expect(validateTemplate({ ...ladder(), title: `${"🧯".repeat(60)}x` })).toEqual([
      { code: "invalid_text", path: "title" },
    ]);
  });

  it("allows equal intervals but not a longer wait for a worse finding", () => {
    expect(
      validateTemplate({ ...ladder(), reinspectionDays: { pass: 30, minor: 30, major: 31, critical: 1 } }),
    ).toEqual([{ code: "days_out_of_order", path: "reinspectionDays" }]);
  });

  it("treats __proto__ as an ordinary unknown field", () => {
    const json = JSON.parse(`{"__proto__": {"x": 1}, ${JSON.stringify(ladder()).slice(1)}`) as unknown;
    expect(validateTemplate(json)).toEqual([{ code: "unknown_field", path: "__proto__" }]);
  });
});

describe("local dates", () => {
  it("parses only real zero-padded dates in 2000–2999", () => {
    expect(parseLocalDate("2028-02-29")).toEqual({ year: 2028, month: 2, day: 29 });
    for (const bad of ["2026-02-29", "2026-13-01", "2026-00-10", "2026-1-01", "1999-12-31", "3000-01-01", " 2026-12-03"]) {
      expect(parseLocalDate(bad), bad).toBeNull();
    }
  });

  it("adds calendar days", () => {
    expect(addDays("2026-12-03", 29)).toBe("2027-01-01");
    expect(addDays("2026-03-28", 3650)).toBe("2036-03-25");
    expect(() => addDays("2026-02-30", 1)).toThrow(RangeError);
  });

  it("takes the completion date in the org's timezone", () => {
    const lateEvening = new Date("2026-12-04T04:30:00Z");
    expect(localDateIn(lateEvening, "America/Bogota")).toBe("2026-12-03");
    expect(localDateIn(lateEvening, "Europe/Madrid")).toBe("2026-12-04");
    // 23:30 local on the last Sunday of March, after the clock change.
    expect(localDateIn(new Date("2026-03-29T21:30:00Z"), "Europe/Madrid")).toBe("2026-03-29");
    expect(() => localDateIn(new Date(Number.NaN), "Europe/Madrid")).toThrow(RangeError);
    expect(() => localDateIn(lateEvening, "Not/A_Zone")).toThrow(RangeError);
  });

  it("re-inspection follows the org-local completion date", () => {
    const template = parseTemplate(ladder());
    const completedOn = localDateIn(new Date("2026-12-31T23:30:00Z"), "America/Bogota");
    const result = scoreInspection(template, parseScoringInput({ answers: { feet_ok: false }, photos: [], completedOn }));
    expect(completedOn).toBe("2026-12-31");
    expect(result.reinspectionDue).toBe("2027-01-01");
    expect(result.result).toBe("fail");
  });
});
