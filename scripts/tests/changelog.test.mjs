// Unit tests for scripts/changelog.mjs. Run with `npm run test:scripts`.

import assert from "node:assert/strict";
import { describe, it } from "node:test";

import { buildChangelog, commitType, escapeMarkdown, parseLog } from "../changelog.mjs";

const F = "\x1f";
const R = "\x1e";

const commit = (hash, parents, date, subject) => ({ hash, parents, date, subject });

describe("parseLog", () => {
  it("reads hash, parents, day and subject per record", () => {
    const raw = `aaa${F}bbb ccc${F}2026-12-14T10:00:00+01:00${F}Merge branch 'feat/x'${R}\nbbb${F}${F}2026-11-18T09:00:00Z${F}docs: add README${R}\n`;
    assert.deepEqual(parseLog(raw), [
      commit("aaa", ["bbb", "ccc"], "2026-12-14", "Merge branch 'feat/x'"),
      commit("bbb", [], "2026-11-18", "docs: add README"),
    ]);
  });

  it("refuses a record without a subject", () => {
    assert.throws(() => parseLog(`aaa${F}bbb${R}`), /Malformed/);
  });
});

describe("commitType", () => {
  it("reads Conventional Commit types with and without scope or bang", () => {
    assert.equal(commitType("feat(api): add x"), "feat");
    assert.equal(commitType("fix: y"), "fix");
    assert.equal(commitType("feat(ui)!: z"), "feat");
  });

  it("puts anything else under other", () => {
    assert.equal(commitType("Update README"), "other");
    assert.equal(commitType("wip(x): nope"), "other");
    assert.equal(commitType("feat:missing space"), "other");
  });
});

describe("escapeMarkdown", () => {
  it("escapes characters Markdown would format", () => {
    assert.equal(escapeMarkdown("add `x` <b> [y] a_b *c* |d|"), "add \\`x\\` \\<b\\> \\[y\\] a\\_b \\*c\\* \\|d\\|");
  });
});

describe("buildChangelog", () => {
  const firstParent = [
    commit("p2", ["p1"], "2026-12-15", "test(security): second"),
    commit("p1", ["m2"], "2026-12-15", "fix(security): first"),
    commit("m2", ["m1", "b2"], "2026-12-14", "Merge branch 'feat/reports'"),
    commit("m1", ["r0", "a1"], "2026-11-25", "Merge branch 'chore/bootstrap'"),
    commit("r0", [], "2026-11-18", "docs: add project README"),
  ];
  const branches = {
    m2: [commit("b1aaaaaaaa", ["m1"], "", "test(reports): cover x"), commit("b2bbbbbbbb", ["b1"], "", "feat(reports): add y")],
    m1: [commit("a1cccccccc", ["r0"], "", "chore(setup): add workspace")],
  };
  const text = buildChangelog({ version: "1.0.0-rc.1", firstParent, branchCommits: (m) => branches[m.hash] });

  it("starts with the version from VERSION", () => {
    assert.match(text, /^# Changelog\n[\s\S]*\n## 1\.0\.0-rc\.1\n/);
  });

  it("lists one section per merge, newest first, then the root", () => {
    const headings = text.split("\n").filter((l) => l.startsWith("### "));
    assert.deepEqual(headings, [
      "### Not merged yet",
      "### 2026-12-14 · `feat/reports`",
      "### 2026-11-25 · `chore/bootstrap`",
      "### 2026-11-18 · project start",
    ]);
  });

  it("lists unmerged commits oldest first", () => {
    const section = text.split("### Not merged yet")[1].split("###")[0];
    assert.ok(section.indexOf("fix(security): first") < section.indexOf("test(security): second"));
  });

  it("groups a branch's commits by type with short hashes", () => {
    const section = text.split("`feat/reports`")[1].split("###")[0].trim();
    assert.equal(section, "- feat(reports): add y (b2bbbbb)\n- test(reports): cover x (b1aaaaa)");
  });

  it("ends with exactly one newline and is stable", () => {
    assert.ok(text.endsWith(")\n") && !text.endsWith("\n\n"));
    const again = buildChangelog({ version: "1.0.0-rc.1", firstParent, branchCommits: (m) => branches[m.hash] });
    assert.equal(again, text);
  });

  it("has no pending section when HEAD is a merge", () => {
    const merged = buildChangelog({ version: "1.0.0", firstParent: firstParent.slice(2), branchCommits: (m) => branches[m.hash] });
    assert.ok(!merged.includes("Not merged yet"));
  });
});
