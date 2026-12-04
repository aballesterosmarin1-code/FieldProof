// Runs the shared golden fixtures in `fixtures/scoring-golden/` against the
// authoritative TypeScript engine. `packages/fieldproof_core/test/
// scoring_golden_test.dart` runs the same files against the Dart preview
// engine, so a divergence between the two fails CI.
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

import { describe, expect, it } from "vitest";

import {
  parseScoringInput,
  parseTemplate,
  ScoringInputError,
  scoreInspection,
  TemplateValidationError,
  validateTemplate,
} from "../src/scoring/index.js";

const root = join(__dirname, "..", "..", "fixtures", "scoring-golden");

function jsonFiles(dir: string): string[] {
  return readdirSync(join(root, dir))
    .filter((name) => name.endsWith(".json"))
    .sort();
}

function readJson(dir: string, name: string): Record<string, unknown> {
  return JSON.parse(readFileSync(join(root, dir, name), "utf8")) as Record<string, unknown>;
}

const templates = new Map(jsonFiles("templates").map((name) => [name.replace(/\.json$/, ""), readJson("templates", name)]));

describe("golden templates", () => {
  it("fixture set is present", () => {
    expect(templates.size).toBeGreaterThanOrEqual(2);
  });

  for (const [name, json] of templates) {
    it(`${name} is valid and parses to the same JSON`, () => {
      expect(validateTemplate(json)).toEqual([]);
      expect(parseTemplate(json)).toEqual(json);
    });
  }
});

describe("golden scoring cases", () => {
  const files = jsonFiles("cases");

  it("fixture set is present", () => {
    expect(files.length).toBeGreaterThanOrEqual(20);
  });

  for (const file of files) {
    const fixture = readJson("cases", file);
    it(`${file}: ${String(fixture["description"])}`, () => {
      const template = parseTemplate(templates.get(String(fixture["template"])));
      if ("expectedError" in fixture) {
        let error: unknown;
        try {
          scoreInspection(template, parseScoringInput(fixture["input"]));
        } catch (caught) {
          error = caught;
        }
        expect(error).toBeInstanceOf(ScoringInputError);
        expect((error as ScoringInputError).code).toBe(fixture["expectedError"]);
      } else {
        expect(scoreInspection(template, parseScoringInput(fixture["input"]))).toEqual(fixture["expected"]);
      }
    });
  }
});

describe("golden invalid templates", () => {
  const files = jsonFiles("invalid-templates");

  it("fixture set is present", () => {
    expect(files.length).toBeGreaterThanOrEqual(5);
  });

  for (const file of files) {
    const fixture = readJson("invalid-templates", file);
    it(`${file}: ${String(fixture["description"])}`, () => {
      const issues = validateTemplate(fixture["template"]);
      expect(issues).toEqual(fixture["expectedIssues"]);
      expect(() => parseTemplate(fixture["template"])).toThrow(TemplateValidationError);
    });
  }
});
