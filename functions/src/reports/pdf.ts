/**
 * Renders an approved inspection report as a PDF.
 *
 * A small hand-written PDF 1.4 writer: A4 pages, the standard Helvetica
 * fonts (no embedded fonts), text only. The output depends on its input
 * alone (no creation date, no random IDs), so the same approved report
 * always gives the same bytes and the same SHA-256.
 *
 * Text is written in WinAnsi (Latin-1) after NFKC; characters outside it
 * become `?`, and control or invisible characters are dropped, so nothing a
 * technician typed can change the PDF's structure.
 */
import type { ReportDraftContent } from "./draft.js";
import type { ReportFacts } from "./facts.js";

/** Stored with every report; bumped whenever the layout or wording changes. */
export const RENDERER_VERSION = "fieldproof-pdf.v1";

export interface ReportPdfInput {
  facts: ReportFacts;
  content: ReportDraftContent;
  assetId: string | null;
  /** Shown as the approver: the supervisor's display name, else their user ID. */
  approvedBy: string;
  /** Org-local approval date, `YYYY-MM-DD`. */
  approvedOn: string;
  /** Model and prompt the draft came from, and whether the supervisor edited it. */
  draft: { model: string; promptVersion: string; edited: boolean };
}

const PAGE_WIDTH = 595;
const PAGE_HEIGHT = 842;
const MARGIN = 50;
const FOOTER_Y = 30;

type Style = "title" | "heading" | "bold" | "body" | "small";

const STYLES: Record<Style, { font: "F1" | "F2"; size: number; leading: number; chars: number }> = {
  title: { font: "F2", size: 18, leading: 26, chars: 45 },
  heading: { font: "F2", size: 12, leading: 20, chars: 70 },
  bold: { font: "F2", size: 10, leading: 14, chars: 85 },
  body: { font: "F1", size: 10, leading: 14, chars: 90 },
  small: { font: "F1", size: 8, leading: 11, chars: 115 },
};

interface Line {
  style: Style;
  text: string;
  indent: number;
}

const RESULT_WORDS: Record<ReportFacts["result"], string> = {
  pass: "Pass",
  pass_with_findings: "Pass with findings",
  fail: "Fail",
};

/**
 * Text as Latin-1 characters: NFKC, line breaks and tabs become spaces,
 * other control/invisible characters are dropped, anything outside Latin-1
 * (and the C1 range) becomes `?`.
 */
export function pdfSafeText(text: string): string {
  let out = "";
  for (const char of text.normalize("NFKC").replace(/[\r\n\t\u2028\u2029]+/g, " ")) {
    const code = char.codePointAt(0)!;
    if (/[\p{Cc}\p{Cf}]/u.test(char)) continue;
    out += code < 0x20 || (code >= 0x7f && code < 0xa0) || code > 0xff ? "?" : char;
  }
  return out.replace(/ {2,}/g, " ").trim();
}

/** Escapes a Latin-1 string for a PDF literal string. */
function literal(text: string): string {
  return `(${text.replace(/[\\()]/g, (c) => `\\${c}`)})`;
}

/** Splits text into lines of at most `max` characters, at spaces where possible. */
export function wrap(text: string, max: number): string[] {
  const words = text.split(" ").filter((w) => w.length > 0);
  const lines: string[] = [];
  let current = "";
  for (let word of words) {
    while (word.length > max) {
      if (current.length > 0) {
        lines.push(current);
        current = "";
      }
      lines.push(word.slice(0, max));
      word = word.slice(max);
    }
    if (current.length === 0) current = word;
    else if (current.length + 1 + word.length <= max) current += ` ${word}`;
    else {
      lines.push(current);
      current = word;
    }
  }
  if (current.length > 0) lines.push(current);
  return lines.length > 0 ? lines : [""];
}

function lines(style: Style, text: string, indent = 0): Line[] {
  const chars = STYLES[style].chars - Math.ceil(indent / 5);
  return wrap(pdfSafeText(text), chars).map((part) => ({ style, text: part, indent }));
}

/** The report as lines of text, before pagination. */
export function reportLines(input: ReportPdfInput): Line[] {
  const { facts, content } = input;
  const prompts = new Map(facts.questions.map((q) => [q.questionId, q]));
  const out: Line[] = [];
  const gap = () => out.push({ style: "body", text: "", indent: 0 });

  out.push(...lines("title", "Inspection report"));
  out.push(...lines("body", `${facts.templateTitle} (template ${facts.templateId}, version ${facts.templateVersion})`));
  out.push(...lines("body", `Asset type: ${facts.assetType}${input.assetId === null ? "" : ` - asset ${input.assetId}`}`));
  out.push(...lines("body", `Inspection: ${facts.inspectionId}`));
  out.push(...lines("body", `Completed on: ${facts.completedOn}`));
  out.push(...lines("bold", `Result: ${RESULT_WORDS[facts.result]}`));
  if (facts.highestSeverity !== null) out.push(...lines("body", `Most serious finding: ${facts.highestSeverity}`));
  out.push(...lines("bold", `Next inspection due: ${facts.reinspectionDue}`));
  gap();

  out.push(...lines("heading", "Summary"));
  out.push(...lines("body", content.summary));
  gap();

  out.push(...lines("heading", "Findings"));
  if (content.findings.length === 0) out.push(...lines("body", "No failed checks."));
  for (const finding of content.findings) {
    const question = prompts.get(finding.questionId);
    out.push(...lines("bold", `${question?.prompt ?? finding.questionId} (${finding.questionId})`));
    out.push(...lines("body", finding.text, 12));
    out.push(...lines("body", `Recorded answer: ${question?.answer ?? "none"}`, 12));
    for (const rule of question?.failedRules ?? []) {
      out.push(...lines("small", `Rule ${rule.ruleId}: ${rule.severity} - ${rule.action}`, 12));
    }
  }
  gap();

  out.push(...lines("heading", "Next steps"));
  if (content.nextSteps.length === 0) out.push(...lines("body", "None."));
  for (const step of content.nextSteps) out.push(...lines("body", `- ${step}`, 6));
  gap();

  if (content.limitations.length > 0) {
    out.push(...lines("heading", "Limitations"));
    for (const item of content.limitations) out.push(...lines("body", `- ${item}`, 6));
    gap();
  }

  out.push(...lines("heading", "Recorded answers"));
  for (const question of facts.questions) {
    out.push(...lines("body", `${question.prompt}: ${question.answer ?? "not answered"}`));
  }
  gap();

  out.push(...lines("heading", "Approval"));
  out.push(...lines("body", `Approved by ${input.approvedBy} on ${input.approvedOn}.`));
  out.push(
    ...lines(
      "small",
      `Drafted by ${input.draft.model} (${input.draft.promptVersion}) from the recorded answers and rule results, ` +
        `${input.draft.edited ? "edited and " : ""}checked against them and approved by the supervisor. ` +
        `Rendered with ${RENDERER_VERSION}.`,
    ),
  );
  return out;
}

/** Splits lines into pages that fit between the top margin and the footer. */
function paginate(all: Line[]): Line[][] {
  const pages: Line[][] = [];
  let page: Line[] = [];
  let used = 0;
  const room = PAGE_HEIGHT - 2 * MARGIN - 10;
  for (const line of all) {
    const height = STYLES[line.style].leading;
    if (used + height > room && page.length > 0) {
      pages.push(page);
      page = [];
      used = 0;
    }
    // A blank line at the top of a page adds nothing.
    if (page.length === 0 && line.text === "") continue;
    page.push(line);
    used += height;
  }
  if (page.length > 0 || pages.length === 0) pages.push(page);
  return pages;
}

function pageStream(page: Line[], number: number, total: number, inspectionId: string): string {
  const ops: string[] = [];
  let y = PAGE_HEIGHT - MARGIN;
  for (const line of page) {
    const style = STYLES[line.style];
    y -= style.leading;
    if (line.text === "") continue;
    ops.push(`BT /${style.font} ${style.size} Tf ${MARGIN + line.indent} ${y} Td ${literal(line.text)} Tj ET`);
  }
  const footer = pdfSafeText(`FieldProof inspection report - ${inspectionId} - page ${number} of ${total}`);
  ops.push(`BT /F1 8 Tf ${MARGIN} ${FOOTER_Y} Td ${literal(footer)} Tj ET`);
  return ops.join("\n");
}

/** The PDF bytes of an approved report. Same input, same bytes. */
export function renderReportPdf(input: ReportPdfInput): Buffer {
  const pages = paginate(reportLines(input));
  // Objects 1-5 are fixed; each page then takes a page object and its content stream.
  const objects: string[] = [];
  const pageIds = pages.map((_, i) => 6 + 2 * i);
  objects[1] = "<< /Type /Catalog /Pages 2 0 R >>";
  objects[2] = `<< /Type /Pages /Kids [${pageIds.map((id) => `${id} 0 R`).join(" ")}] /Count ${pages.length} >>`;
  objects[3] = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>";
  objects[4] = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>";
  objects[5] = `<< /Title ${literal(pdfSafeText(`Inspection report ${input.facts.inspectionId}`))} /Producer ${literal(RENDERER_VERSION)} >>`;
  pages.forEach((page, i) => {
    const stream = pageStream(page, i + 1, pages.length, input.facts.inspectionId);
    objects[pageIds[i]!] =
      `<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${PAGE_WIDTH} ${PAGE_HEIGHT}] ` +
      `/Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> /Contents ${pageIds[i]! + 1} 0 R >>`;
    objects[pageIds[i]! + 1] = `<< /Length ${stream.length} >>\nstream\n${stream}\nendstream`;
  });

  // Every character is Latin-1, so string length = byte length.
  let file = "%PDF-1.4\n%\xe2\xe3\xcf\xd3\n";
  const offsets: number[] = [];
  for (let id = 1; id < objects.length; id++) {
    offsets[id] = file.length;
    file += `${id} 0 obj\n${objects[id]}\nendobj\n`;
  }
  const xref = file.length;
  file += `xref\n0 ${objects.length}\n0000000000 65535 f \n`;
  for (let id = 1; id < objects.length; id++) file += `${String(offsets[id]).padStart(10, "0")} 00000 n \n`;
  file += `trailer\n<< /Size ${objects.length} /Root 1 0 R /Info 5 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
  return Buffer.from(file, "latin1");
}
