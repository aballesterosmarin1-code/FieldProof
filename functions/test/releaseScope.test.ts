// The frozen v1 scope (docs/release/v1-scope.md) must match what is deployed,
// and every package must carry the release version from the root VERSION file.

import { readFileSync } from "node:fs";
import { join } from "node:path";

import { describe, expect, it } from "vitest";

const ROOT = join(__dirname, "../..");
const read = (path: string) => readFileSync(join(ROOT, path), "utf8");

const VERSION = read("VERSION").trim();

/** First-column code names of the table between `<!-- name:start -->` and `<!-- name:end -->`. */
function scopeTable(name: string): string[] {
  const doc = read("docs/release/v1-scope.md");
  const start = doc.indexOf(`<!-- ${name}:start -->`);
  const end = doc.indexOf(`<!-- ${name}:end -->`);
  if (start === -1 || end === -1 || end < start) throw new Error(`markers for ${name} missing`);
  return doc
    .slice(start, end)
    .split("\n")
    .map((line) => /^\| `([A-Za-z]+)` \|/.exec(line)?.[1])
    .filter((n): n is string => n !== undefined)
    .sort();
}

type Endpoint = { callableTrigger?: unknown; eventTrigger?: unknown };

async function deployed(): Promise<{ callables: string[]; triggers: string[] }> {
  const mod = (await import("../src/index.js")) as Record<string, unknown>;
  const endpoints = Object.entries(mod)
    .map(([name, fn]) => [name, (fn as { __endpoint?: Endpoint } | undefined)?.__endpoint] as const)
    .filter((entry): entry is readonly [string, Endpoint] => entry[1] !== undefined);
  return {
    callables: endpoints.filter(([, e]) => e.callableTrigger !== undefined).map(([n]) => n).sort(),
    triggers: endpoints.filter(([, e]) => e.eventTrigger !== undefined).map(([n]) => n).sort(),
  };
}

describe("v1 scope", () => {
  it("lists exactly the deployed callables", async () => {
    const { callables } = await deployed();
    expect(callables.length).toBeGreaterThan(0);
    expect(scopeTable("callables")).toEqual(callables);
  });

  it("lists exactly the deployed triggers", async () => {
    const { triggers } = await deployed();
    expect(triggers.length).toBeGreaterThan(0);
    expect(scopeTable("triggers")).toEqual(triggers);
  });

  it("names the release version", () => {
    expect(read("docs/release/v1-scope.md")).toContain(`**${VERSION}**`);
  });
});

describe("release version", () => {
  it("is semantic", () => {
    expect(VERSION).toMatch(/^\d+\.\d+\.\d+(-rc\.\d+)?$/);
  });

  it.each(["package.json", "functions/package.json"])("matches %s", (path) => {
    expect((JSON.parse(read(path)) as { version: string }).version).toBe(VERSION);
  });

  it.each(["package-lock.json", "functions/package-lock.json"])("matches %s", (path) => {
    const lock = JSON.parse(read(path)) as { version: string; packages: Record<string, { version?: string }> };
    expect(lock.version).toBe(VERSION);
    expect(lock.packages[""]?.version).toBe(VERSION);
  });

  it.each([
    "apps/mobile/pubspec.yaml",
    "apps/console/pubspec.yaml",
    "packages/fieldproof_core/pubspec.yaml",
    "packages/fieldproof_auth/pubspec.yaml",
  ])("matches %s (build number aside)", (path) => {
    const version = /^version: (\S+)$/m.exec(read(path))?.[1];
    expect(version?.split("+")[0]).toBe(VERSION);
  });

  it("heads the changelog", () => {
    const heading = /^## (\S+)$/m.exec(read("CHANGELOG.md"))?.[1];
    expect(heading).toBe(VERSION);
  });
});
