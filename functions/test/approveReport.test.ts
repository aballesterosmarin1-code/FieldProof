import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";

import { HttpsError } from "firebase-functions/v2/https";
import { describe, expect, it } from "vitest";

import { newUlid } from "../src/conflicts/ulid.js";
import type { RawEvent } from "../src/fold/foldEvents.js";
import {
  approveReport,
  reportPdfPath,
  type ApprovedDraft,
  type ApprovedReport,
  type ApprovedReportStore,
} from "../src/reports/approveReport.js";
import type { ReportDraftContent } from "../src/reports/draft.js";
import { factsDigest } from "../src/reports/facts.js";
import { mockDraft } from "../src/reports/model.js";
import { pdfSafeText, renderReportPdf, RENDERER_VERSION, wrap, type ReportPdfInput } from "../src/reports/pdf.js";
import { factsFromSource, type ReportSource } from "../src/reports/source.js";
import { scoreInspection } from "../src/scoring/score.js";
import { parseTemplate } from "../src/scoring/template.js";

/** Approved reports: the PDF renderer and the `approveReport` callable. */

const templateJson = JSON.parse(
  readFileSync(join(__dirname, "../../fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json"), "utf8"),
) as Record<string, unknown>;
const template = parseTemplate(templateJson);

let clock = Date.UTC(2026, 11, 14, 8, 0);
function event(type: string, value: unknown, questionId?: string): RawEvent {
  clock += 60_000;
  const receivedAt = new Date(clock);
  return {
    id: newUlid(receivedAt),
    data: {
      type,
      ...(questionId === undefined ? {} : { questionId }),
      value,
      authorUid: "luis",
      deviceId: "luis-phone",
      baseRevision: 0,
      clientCreatedAt: receivedAt,
      receivedAt,
    },
  };
}

type Answers = Record<string, boolean | number | string>;
const PASSING: Answers = { accessible: true, pressure_bar: 12, seal_condition: "intact", hose_ok: true, label_readable: true };
const FAILING: Answers = { ...PASSING, pressure_bar: 6, seal_condition: "damaged" };

function source(answers: Answers, extra: RawEvent[] = []): ReportSource {
  const events = [...Object.entries(answers).map(([q, v]) => event("answer", v, q)), ...extra];
  const completedOn = "2026-12-14";
  const scoring = scoreInspection(template, { answers, photos: ["seal_condition"], completedOn });
  return {
    inspection: {
      status: "submitted",
      assignees: ["luis"],
      templateId: "extinguisher-quarterly",
      templateVersion: 1,
      completedOn,
      revision: events.length,
      scoring: JSON.parse(JSON.stringify(scoring)),
      assetId: "EXT-0412",
      report: null,
    },
    template: templateJson,
    timezone: "America/Bogota",
    events,
    clientId: "harbor-properties",
  };
}

// --- a minimal PDF reader, enough to check the writer's structure -------------

function readPdf(bytes: Buffer) {
  const file = bytes.toString("latin1");
  expect(file.startsWith("%PDF-1.4\n")).toBe(true);
  expect(file.endsWith("%%EOF\n")).toBe(true);
  const startxref = Number(/startxref\n(\d+)\n%%EOF\n$/.exec(file)![1]);
  expect(file.slice(startxref, startxref + 5)).toBe("xref\n");
  const size = Number(/xref\n0 (\d+)\n/.exec(file.slice(startxref))![1]);
  const entries = file.slice(startxref).split("\n").slice(3, 3 + size - 1);
  entries.forEach((entry, i) => {
    const offset = Number(entry.slice(0, 10));
    expect(file.slice(offset, offset + `${i + 1} 0 obj`.length)).toBe(`${i + 1} 0 obj`);
  });
  for (const match of file.matchAll(/<< \/Length (\d+) >>\nstream\n/g)) {
    const start = match.index! + match[0].length;
    expect(file.slice(start + Number(match[1]), start + Number(match[1]) + 10)).toBe("\nendstream");
  }
  const pages = Number(/\/Type \/Pages \/Kids \[[^\]]*\] \/Count (\d+)/.exec(file)![1]);
  const text = [...file.matchAll(/\((?:[^()\\]|\\[\\()])*\) Tj/g)].map((m) =>
    m[0].slice(1, -4).replace(/\\([\\()])/g, "$1"),
  );
  return { pages, text, file };
}

function pdfInput(overrides: Partial<ReportPdfInput> = {}): ReportPdfInput {
  const facts = factsFromSource("insp_1", source(FAILING));
  return {
    facts,
    content: mockDraft(facts),
    assetId: "EXT-0412",
    approvedBy: "Priya Shah",
    approvedOn: "2026-12-15",
    draft: { model: "mock-report@1", promptVersion: "report-draft.v1", edited: false },
    ...overrides,
  };
}

describe("report PDF", () => {
  it("is a well-formed PDF with the report's facts, content and approval", () => {
    const { pages, text } = readPdf(renderReportPdf(pdfInput()));
    expect(pages).toBe(1);
    const all = text.join("\n");
    for (const expected of [
      "Inspection report",
      "Inspection: insp_1",
      "Asset type: fire_extinguisher - asset EXT-0412",
      "Completed on: 2026-12-14",
      "Result: Fail",
      "Most serious finding: critical",
      "Next inspection due: 2026-12-21",
      "Gauge pressure (pressure_bar)",
      "Recorded answer: 6 bar",
      "Rule low_pressure: critical - Take out of service and recharge",
      "- Inspect contents and replace the seal",
      "Approved by Priya Shah on 2026-12-15.",
      "FieldProof inspection report - insp_1 - page 1 of 1",
    ]) {
      expect(all).toContain(expected);
    }
    expect(all).toContain(RENDERER_VERSION);
  });

  it("gives the same bytes for the same input and different bytes for any change", () => {
    const a = renderReportPdf(pdfInput());
    expect(renderReportPdf(pdfInput()).equals(a)).toBe(true);
    expect(renderReportPdf(pdfInput({ approvedOn: "2026-12-16" })).equals(a)).toBe(false);
    expect(renderReportPdf(pdfInput({ approvedBy: "uid_other" })).equals(a)).toBe(false);
  });

  it("keeps hostile text inside its string: brackets, backslashes, line breaks and non-Latin-1", () => {
    const base = pdfInput();
    const content: ReportDraftContent = {
      ...base.content,
      summary: "Done) Tj ET BT /F2 40 Tf (pwned\\ \n endstream\r\nendobj 漢字 ‮ evil ­ ok",
    };
    const { text, file } = readPdf(renderReportPdf({ ...base, content }));
    const summary = text.find((t) => t.startsWith("Done"))!;
    expect(summary).toContain("Done) Tj ET BT /F2 40 Tf (pwned\\ endstream endobj ?? evil ok");
    // Exactly one `endobj` per object: the text did not add any.
    expect(file.match(/\nendobj\n/g)!.length).toBe(Number(/\/Size (\d+)/.exec(file)![1]) - 1);
  });

  it("wraps long text and breaks onto more pages", () => {
    const base = pdfInput();
    const content = { ...base.content, limitations: Array.from({ length: 5 }, () => "word ".repeat(59).trim()) };
    const facts = {
      ...base.facts,
      questions: Array.from({ length: 60 }, (_, i) => ({ ...base.facts.questions[0]!, prompt: `Question ${i} ${"x".repeat(200)}` })),
    };
    const { pages, text } = readPdf(renderReportPdf({ ...base, facts, content }));
    expect(pages).toBeGreaterThan(1);
    expect(Math.max(...text.map((t) => t.length))).toBeLessThanOrEqual(115);
    expect(text.at(-1)).toBe(`FieldProof inspection report - insp_1 - page ${pages} of ${pages}`);
  });

  it("wraps at spaces and splits words longer than a line", () => {
    expect(wrap("aa bb cc", 5)).toEqual(["aa bb", "cc"]);
    expect(wrap("abcdefghij k", 4)).toEqual(["abcd", "efgh", "ij k"]);
    expect(wrap("", 5)).toEqual([""]);
    expect(pdfSafeText("ﬁne  café\tΩ")).toBe("fine café ?");
  });
});

// --- approveReport -------------------------------------------------------------

interface World {
  source: ReportSource;
  draft: ApprovedDraft;
  pdfs: Map<string, Buffer>;
  reports: Map<string, ApprovedReport>;
  draftReport: { reportId: string; sha256: string } | null;
  /** Runs inside the next transaction before it reads, to simulate a racing writer. */
  beforeTx?: (() => void) | undefined;
}

function world(answers: Answers = FAILING): World & { store: ApprovedReportStore; call: (data: unknown, opts?: { uid?: string; role?: string; org?: string; name?: string }) => Promise<unknown> } {
  const src = source(answers);
  const facts = factsFromSource("insp_1", src);
  const w: World = {
    source: src,
    draft: {
      draftId: "rpt_abc",
      inspectionId: "insp_1",
      status: "approved",
      factsDigest: factsDigest(facts),
      approvedContent: mockDraft(facts),
      model: "mock-report@1",
      promptVersion: "report-draft.v1",
      edited: false,
    },
    pdfs: new Map(),
    reports: new Map(),
    draftReport: null,
  };
  const store: ApprovedReportStore = {
    draft: async (orgId, id) => (orgId === "acme" && id === w.draft.draftId ? { ...w.draft } : null),
    source: async (orgId, id) => (orgId === "acme" && id === "insp_1" ? w.source : null),
    async savePdf(path, bytes) {
      w.pdfs.set(path, bytes);
    },
    async approve(orgId, draftId, fn) {
      w.beforeTx?.();
      w.beforeTx = undefined;
      return fn({
        draft: async () => (orgId === "acme" && draftId === w.draft.draftId ? { ...w.draft } : null),
        source: async (id) => (id === "insp_1" ? w.source : null),
        approve(report) {
          if (w.reports.has(report.reportId)) throw new Error("ALREADY_EXISTS");
          w.reports.set(report.reportId, report);
          w.source = {
            ...w.source,
            inspection: {
              ...w.source.inspection,
              status: "approved",
              report: { reportId: report.reportId, draftId: report.draftId, sha256: report.sha256, pdfPath: report.pdfPath },
            },
          };
          w.draftReport = { reportId: report.reportId, sha256: report.sha256 };
        },
      });
    },
  };
  const call = (data: unknown, { uid = "priya", role = "supervisor", org = "acme", name = "Priya Shah" } = {}) =>
    approveReport({ auth: { uid, token: { org_id: org, role, name } } as never, data }, store, () => new Date(Date.UTC(2026, 11, 15, 3, 0)));
  return Object.assign(w, { store, call });
}

async function refusal(promise: Promise<unknown>): Promise<Record<string, unknown>> {
  try {
    await promise;
  } catch (error) {
    expect(error).toBeInstanceOf(HttpsError);
    const e = error as HttpsError;
    return { code: e.code, ...(e.details as Record<string, unknown>) };
  }
  throw new Error("expected a refusal");
}

describe("approveReport", () => {
  it("stores the PDF, records its SHA-256 and locks the inspection", async () => {
    const w = world();
    const result = (await w.call({ draftId: "rpt_abc" })) as Record<string, string | boolean>;
    const pdf = w.pdfs.get(result["pdfPath"] as string)!;
    const sha256 = createHash("sha256").update(pdf).digest("hex");
    expect(result).toEqual({
      reportId: `rep_${sha256.slice(0, 40)}`,
      sha256,
      pdfPath: reportPdfPath("acme", "insp_1", `rep_${sha256.slice(0, 40)}`),
      created: true,
    });
    expect(w.source.inspection.status).toBe("approved");
    expect(w.source.inspection.report).toEqual({ reportId: result["reportId"], draftId: "rpt_abc", sha256, pdfPath: result["pdfPath"] });
    expect(w.draftReport).toEqual({ reportId: result["reportId"], sha256 });
    const report = w.reports.get(result["reportId"] as string)!;
    expect(report).toMatchObject({
      inspectionId: "insp_1",
      draftId: "rpt_abc",
      assetId: "EXT-0412",
      clientId: "harbor-properties",
      result: "fail",
      completedOn: "2026-12-14",
      reinspectionDue: "2026-12-21",
      approvedBy: "priya",
      approverName: "Priya Shah",
      // 03:00 UTC is still the 14th in Bogotá.
      approvedOn: "2026-12-14",
      bytes: pdf.length,
      renderer: RENDERER_VERSION,
    });
    expect(readPdf(pdf).text.join("\n")).toContain("Approved by Priya Shah on 2026-12-14.");
  });

  it("leaves the client empty when the site belongs to no client", async () => {
    const w = world();
    w.source = { ...w.source, clientId: null };
    const result = (await w.call({ draftId: "rpt_abc" })) as Record<string, string>;
    expect(w.reports.get(result["reportId"]!)!.clientId).toBeNull();
  });

  it("returns the stored report on a retry and refuses any other draft", async () => {
    const w = world();
    const first = (await w.call({ draftId: "rpt_abc" })) as Record<string, unknown>;
    // Another supervisor retrying gets the same report, nothing new is written.
    const again = await w.call({ draftId: "rpt_abc" }, { uid: "omar", name: "Omar" });
    expect(again).toEqual({ ...first, created: false });
    expect(w.pdfs.size).toBe(1);
    expect(w.reports.size).toBe(1);
    w.draft = { ...w.draft, draftId: "rpt_other" };
    expect(await refusal(w.call({ draftId: "rpt_other" }))).toEqual({
      code: "failed-precondition",
      reason: "already_approved",
      reportId: first["reportId"],
    });
  });

  it("returns the winner's report when another approval commits first", async () => {
    const w = world();
    const winner = world();
    const won = (await winner.call({ draftId: "rpt_abc" }, { uid: "omar", name: "Omar" })) as Record<string, unknown>;
    w.beforeTx = () => {
      w.source = winner.source;
    };
    expect(await w.call({ draftId: "rpt_abc" })).toEqual({ ...won, created: false });
    expect(w.reports.size).toBe(0);
  });

  it("refuses drafts that are not approved, missing or outdated", async () => {
    const w = world();
    for (const status of ["draft", "rejected", "invalid"]) {
      w.draft = { ...w.draft, status, approvedContent: status === "draft" ? null : w.draft.approvedContent };
      expect(await refusal(w.call({ draftId: "rpt_abc" }))).toEqual({
        code: "failed-precondition",
        reason: "draft_not_approved",
        status,
      });
    }
    expect(await refusal(w.call({ draftId: "rpt_missing" }))).toMatchObject({ code: "not-found", reason: "draft_not_found" });

    const outdated = world();
    outdated.draft = { ...outdated.draft, factsDigest: "0".repeat(64) };
    expect(await refusal(outdated.call({ draftId: "rpt_abc" }))).toMatchObject({ reason: "draft_outdated" });
    expect(outdated.pdfs.size).toBe(0);

    // The inspection changes between the PDF and the transaction.
    const racing = world();
    racing.beforeTx = () => {
      racing.source = source({ ...FAILING, label_readable: false });
    };
    expect(await refusal(racing.call({ draftId: "rpt_abc" }))).toMatchObject({ reason: "draft_outdated" });
    expect(racing.source.inspection.status).toBe("submitted");
    expect(racing.reports.size).toBe(0);
  });

  it("refuses an inspection that is not submitted and content that no longer validates", async () => {
    const w = world();
    w.source = { ...w.source, inspection: { ...w.source.inspection, status: "in_progress" } };
    expect(await refusal(w.call({ draftId: "rpt_abc" }))).toMatchObject({ reason: "inspection_not_submitted" });

    const bad = world();
    bad.draft = { ...bad.draft, approvedContent: { ...bad.draft.approvedContent!, summary: "All checks passed." } };
    const refused = await refusal(bad.call({ draftId: "rpt_abc" }));
    expect(refused).toMatchObject({ reason: "invalid_edit" });
    expect((refused["issues"] as { code: string }[]).map((i) => i.code)).toContain("contradicts_result");
    expect(bad.pdfs.size).toBe(0);
  });

  it("is for supervisors and admins of the draft's org only, with a strict request", async () => {
    const w = world();
    expect(await refusal(w.call({ draftId: "rpt_abc" }, { role: "technician" }))).toMatchObject({ code: "permission-denied" });
    expect(await refusal(w.call({ draftId: "rpt_abc" }, { role: "client_viewer" }))).toMatchObject({ code: "permission-denied" });
    expect(await refusal(w.call({ draftId: "rpt_abc" }, { org: "globex" }))).toMatchObject({ reason: "draft_not_found" });
    expect(await refusal(w.call({ draftId: "rpt_abc", lock: false }))).toMatchObject({ code: "invalid-argument" });
    expect(await refusal(w.call({ draftId: "../x" }))).toMatchObject({ code: "invalid-argument" });
    expect(await refusal(approveReport({ data: { draftId: "rpt_abc" } } as never, w.store))).toMatchObject({
      code: "unauthenticated",
    });
    const admin = await w.call({ draftId: "rpt_abc" }, { uid: "ana", role: "admin", name: " " });
    expect(admin).toMatchObject({ created: true });
    // A blank display name falls back to the user ID.
    expect([...w.reports.values()][0]!.approverName).toBe("ana");
  });

  it("writes a passing report with no findings", async () => {
    const w = world(PASSING);
    const result = (await w.call({ draftId: "rpt_abc" })) as Record<string, string>;
    const all = readPdf(w.pdfs.get(result["pdfPath"]!)!).text.join("\n");
    expect(all).toContain("Result: Pass");
    expect(all).toContain("No failed checks.");
    expect(all).toContain("None.");
    expect(all).not.toContain("Most serious finding");
  });
});
