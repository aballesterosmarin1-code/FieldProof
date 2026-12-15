/**
 * Security audit of the callables.
 *
 * 1. The "Callables" table of docs/security/role-matrix.md is executable:
 *    every cell is replayed against the handler with an empty payload and a
 *    store that records being reached. A ❌ cell must be refused by the role
 *    gate (`unauthenticated` signed out, else `permission-denied`) before any
 *    data is read; ✅ cells and ❌ cells refused later for a documented
 *    reason (`not-found`, own org only, …) must get past the gate.
 * 2. Every deployed callable is in that table, so a new callable cannot ship
 *    without a row.
 * 3. With `FIELDPROOF_ENFORCE_APP_CHECK=true` every callable except `health`
 *    refuses a request without an App Check token before its handler runs.
 */
import { readFileSync } from "node:fs";
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import type { AddressInfo } from "node:net";
import { join } from "node:path";

import { HttpsError } from "firebase-functions/v2/https";
import { afterEach, describe, expect, it, vi } from "vitest";

import { setUserRole } from "../src/claims/setUserRole.js";
import { resolveConflict } from "../src/conflicts/resolveConflict.js";
import { buildHealth } from "../src/health.js";
import { assignInspection } from "../src/inspections/assignInspection.js";
import { submitInspection } from "../src/inspections/submitInspection.js";
import { approveReport } from "../src/reports/approveReport.js";
import { MockReportModel } from "../src/reports/model.js";
import { requestReportDraft } from "../src/reports/requestReportDraft.js";
import { reviewReportDraft } from "../src/reports/reviewReportDraft.js";
import { publishTemplateVersion } from "../src/templates/publishTemplateVersion.js";

const COLUMNS = ["technician", "supervisor", "client_viewer", "admin", "other-org admin", "no claims", "signed out"] as const;
type Column = (typeof COLUMNS)[number];

interface Row {
  action: string;
  callable: string;
  cells: Record<Column, string>;
}

function matrixRows(): Row[] {
  const doc = readFileSync(join(__dirname, "../../docs/security/role-matrix.md"), "utf8");
  const section = doc.slice(doc.indexOf("## Callables"), doc.indexOf("## App navigation"));
  const lines = section.split("\n").filter((line) => line.startsWith("| `"));
  return lines.map((line) => {
    const cols = line
      .split("|")
      .slice(1, -1)
      .map((c) => c.trim());
    expect(cols).toHaveLength(COLUMNS.length + 1);
    const callable = /^`([A-Za-z]+)`/.exec(cols[0]!)![1]!;
    const cells = Object.fromEntries(COLUMNS.map((c, i) => [c, cols[i + 1]!])) as Record<Column, string>;
    return { action: cols[0]!, callable, cells };
  });
}

/** Raised by every store method: the handler got past its role gate. */
class StoreReached extends Error {}

const store = new Proxy(
  {},
  {
    get: () => () => {
      throw new StoreReached();
    },
  },
) as never;

const handlers: Record<string, (request: { auth: unknown; data: unknown }) => unknown> = {
  health: (request) => buildHealth(request as never),
  setUserRole: (request) => setUserRole(request as never, store),
  publishTemplateVersion: (request) => publishTemplateVersion(request as never, store),
  assignInspection: (request) => assignInspection(request as never, store),
  resolveConflict: (request) => resolveConflict(request as never, store),
  submitInspection: (request) => submitInspection(request as never, store),
  requestReportDraft: (request) => requestReportDraft(request as never, store, new MockReportModel()),
  reviewReportDraft: (request) => reviewReportDraft(request as never, store),
  approveReport: (request) => approveReport(request as never, store),
};

function authFor(column: Column): unknown {
  const token = (role: string, org = "acme") => ({ uid: `u-${role}`, token: { org_id: org, role, ...(role === "client_viewer" ? { client_id: "harbor-properties" } : {}) } });
  switch (column) {
    case "signed out":
      return undefined;
    case "no claims":
      return { uid: "u-new", token: {} };
    case "other-org admin":
      return token("admin", "globex");
    default:
      return token(column);
  }
}

/** `gate`: refused for the caller's role; `passed`: got further (any other outcome). */
async function outcome(callable: string, column: Column): Promise<"gate" | "passed"> {
  try {
    await handlers[callable]!({ auth: authFor(column), data: {} });
    return "passed";
  } catch (error) {
    if (error instanceof StoreReached) return "passed";
    if (!(error instanceof HttpsError)) throw error;
    const expected = column === "signed out" ? "unauthenticated" : "permission-denied";
    if (error.code === "unauthenticated" || error.code === "permission-denied") {
      expect(error.code, `${callable} / ${column}`).toBe(expected);
      return "gate";
    }
    return "passed";
  }
}

describe("callables against the role matrix", () => {
  const rows = matrixRows();

  it("documents every callable it checks", () => {
    expect(new Set(rows.map((r) => r.callable))).toEqual(new Set(Object.keys(handlers)));
  });

  for (const row of rows) {
    for (const column of COLUMNS) {
      const cell = row.cells[column];
      // A plain ❌ is the role gate; an annotated ❌ is refused later for the
      // documented reason, so the gate must let it through.
      const expected = cell === "❌" ? "gate" : "passed";
      it(`${row.callable}: ${column} → ${cell} (${row.action.slice(0, 60)})`, async () => {
        expect(await outcome(row.callable, column)).toBe(expected);
      });
    }
  }
});

describe("deployed callables", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.resetModules();
  });

  async function loadIndex(enforce: string): Promise<Record<string, unknown>> {
    vi.stubEnv("FIELDPROOF_ENFORCE_APP_CHECK", enforce);
    vi.resetModules();
    return (await import("../src/index.js")) as Record<string, unknown>;
  }

  const callableNames = (mod: Record<string, unknown>) =>
    Object.entries(mod)
      .filter(([, fn]) => (fn as { __endpoint?: { callableTrigger?: unknown } }).__endpoint?.callableTrigger !== undefined)
      .map(([name]) => name)
      .sort();

  it("are exactly the callables of the role matrix", async () => {
    const mod = await loadIndex("false");
    expect(callableNames(mod)).toEqual([...new Set(matrixRows().map((r) => r.callable))].sort());
  });

  /** Calls a deployed function over HTTP with no auth and no App Check token. */
  async function callWithoutTokens(fn: unknown): Promise<{ status: number; body: { error?: { status?: string; message?: string } } }> {
    const handler = fn as (req: IncomingMessage, res: ServerResponse) => Promise<void>;
    const server: Server = createServer((req, res) => {
      let raw = "";
      req.on("data", (chunk) => (raw += chunk));
      req.on("end", () => {
        const r = req as IncomingMessage & { body: unknown; header(name: string): string | undefined };
        r.body = JSON.parse(raw);
        r.header = (name) => req.headers[name.toLowerCase()] as string | undefined;
        const s = res as ServerResponse & { status(code: number): unknown; send(body: unknown): void };
        s.status = (code) => {
          res.statusCode = code;
          return s;
        };
        s.send = (body) => res.end(typeof body === "string" ? body : JSON.stringify(body));
        void handler(r, s);
      });
    });
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    try {
      const { port } = server.address() as AddressInfo;
      const response = await fetch(`http://127.0.0.1:${port}/`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ data: {} }),
      });
      return { status: response.status, body: (await response.json()) as never };
    } finally {
      server.close();
    }
  }

  it("refuse requests without an App Check token when enforcement is on, except health", async () => {
    const mod = await loadIndex("true");
    for (const name of callableNames(mod)) {
      const { status, body } = await callWithoutTokens(mod[name]);
      if (name === "health") {
        expect(status, name).toBe(200);
      } else {
        // The framework's own refusal: the handler (which says "Sign in to …") never ran.
        expect({ name, status, error: body.error }).toEqual({
          name,
          status: 401,
          error: { status: "UNAUTHENTICATED", message: "Unauthenticated" },
        });
      }
    }
  });

  it("reach the handler without App Check in monitoring mode", async () => {
    const mod = await loadIndex("false");
    const { status, body } = await callWithoutTokens(mod["submitInspection"]);
    expect(status).toBe(401);
    expect(body.error?.message).toMatch(/^Sign in/);
  });
});
