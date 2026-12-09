import { readFileSync } from "node:fs";
import { join } from "node:path";

import { describe, expect, it } from "vitest";

import type { RawEvent } from "../src/fold/foldEvents.js";
import { foldInspection, type FoldStore, type StoredInspection } from "../src/fold/foldInspection.js";

/**
 * Measures the Firestore documents the fold reads and writes, as billed:
 * every document returned is one read, a lookup of a missing document or a
 * query returning nothing is still one read, and each committed `update`
 * is one write. The measured scenarios are the table in
 * `docs/sync/cost-model.md`, so the page cannot drift from the code.
 */

const template = JSON.parse(
  readFileSync(join(__dirname, "../../fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json"), "utf8"),
) as Record<string, unknown>;

let counter = 0;
function ulid(): string {
  counter++;
  return `01JF${String(counter).padStart(22, "0")}`;
}

function event(type: string, questionId: string | null, value: unknown, receivedAt: Date): RawEvent {
  return {
    id: ulid(),
    data: {
      type,
      ...(questionId === null ? {} : { questionId }),
      value,
      authorUid: "luis",
      deviceId: "inst-cost",
      baseRevision: 0,
      clientCreatedAt: receivedAt,
      receivedAt,
    },
  };
}

/** A run of `count` events on the extinguisher template: answers, then notes, then one signature. */
function run(count: number): RawEvent[] {
  const answers: [string, unknown][] = [
    ["accessible", true],
    ["pressure_bar", 12],
    ["seal_condition", "intact"],
    ["hose_ok", true],
    ["label_readable", true],
  ];
  const start = Date.UTC(2026, 11, 8, 9);
  return Array.from({ length: count }, (_, i) => {
    const at = new Date(start + i * 60_000);
    if (i === count - 1) return event("signature", null, "10,10 20,25;30,30 40,45", at);
    const answer = answers[i];
    return answer === undefined
      ? event("note", null, `Note ${i}`, at)
      : event("answer", answer[0], answer[1], at);
  });
}

/** In-memory Firestore that counts billed reads and writes of every fold transaction. */
class CountingStore implements FoldStore {
  inspection: StoredInspection = {
    status: "assigned",
    templateId: "extinguisher-quarterly",
    templateVersion: 1,
    assignees: ["luis"],
    foldDigest: null,
    conflictDigests: {},
  };
  /** Events the server has stored so far. */
  log: RawEvent[] = [];
  reads = 0;
  writes = 0;
  runs = 0;

  async transaction<T>(_orgId: string, _inspectionId: string, fn: Parameters<FoldStore["transaction"]>[2]) {
    this.runs++;
    let digest: string | undefined;
    const result = await fn({
      inspection: async () => {
        this.reads++;
        return { ...this.inspection };
      },
      templateVersion: async () => {
        this.reads++;
        return structuredClone(template);
      },
      orgTimezone: async () => {
        this.reads++;
        return "Europe/Madrid";
      },
      events: async () => {
        this.reads += Math.max(1, this.log.length);
        return structuredClone(this.log);
      },
      write: (state) => {
        digest = state.digest;
      },
      writeConflict: () => {
        this.writes++;
      },
      withdrawConflict: () => {
        this.writes++;
      },
    });
    if (digest !== undefined) {
      this.writes++;
      this.inspection = { ...this.inspection, foldDigest: digest };
    }
    return result as T;
  }

  fold() {
    return foldInspection(this, "acme", "insp_cost");
  }
}

/** How the events of an inspection reach the server and its triggers, per row of the doc table. */
const scenarios: Record<string, (store: CountingStore, events: RawEvent[]) => Promise<void>> = {
  // Each event is stored, then its trigger folds before the next arrives.
  online: async (store, events) => {
    for (const e of events) {
      store.log.push(e);
      await store.fold();
    }
  },
  // As online, but every trigger is delivered twice (at-least-once).
  redelivered: async (store, events) => {
    for (const e of events) {
      store.log.push(e);
      await store.fold();
      await store.fold();
    }
  },
  // A device back online flushes its queue: every event is stored before
  // the first trigger runs, so all triggers fold the same complete log.
  offline: async (store, events) => {
    store.log.push(...events);
    for (let i = 0; i < events.length; i++) await store.fold();
  },
};

interface Row {
  scenario: string;
  events: number;
  folds: number;
  reads: number;
  writes: number;
}

/** The measured table between the `fold-cost` markers of the cost model page. */
function documentedRows(): Row[] {
  const page = readFileSync(join(__dirname, "../../docs/sync/cost-model.md"), "utf8");
  const match = /<!-- fold-cost:start -->([\s\S]*?)<!-- fold-cost:end -->/.exec(page);
  if (match === null) throw new Error("fold-cost markers missing");
  const lines = match[1]!.split("\n").filter((line) => line.startsWith("|"));
  return lines.slice(2).map((line) => {
    const cells = line.split("|").slice(1, -1).map((cell) => cell.trim());
    const [scenario, events, folds, reads, writes] = cells;
    const key = /`(\w+)`/.exec(scenario ?? "")?.[1];
    if (key === undefined) throw new Error(`no scenario key in: ${line}`);
    return { scenario: key, events: Number(events), folds: Number(folds), reads: Number(reads), writes: Number(writes) };
  });
}

async function measure(scenario: string, count: number) {
  const play = scenarios[scenario];
  if (play === undefined) throw new Error(`unknown scenario ${scenario}`);
  const store = new CountingStore();
  await play(store, run(count));
  return store;
}

describe("fold cost", () => {
  const rows = documentedRows();

  it("documents every scenario", () => {
    expect(rows.length).toBeGreaterThanOrEqual(Object.keys(scenarios).length);
    expect(new Set(rows.map((r) => r.scenario))).toEqual(new Set(Object.keys(scenarios)));
  });

  it.each(rows.map((row) => [`${row.scenario}, ${row.events} events`, row] as const))(
    "matches the documented reads and writes: %s",
    async (_name, row) => {
      const store = await measure(row.scenario, row.events);
      expect({ folds: store.runs, reads: store.reads, writes: store.writes }).toEqual({
        folds: row.folds,
        reads: row.reads,
        writes: row.writes,
      });
    },
  );

  it("follows the documented formulas for 1 to 60 events", async () => {
    for (let n = 1; n <= 60; n++) {
      const online = await measure("online", n);
      expect(online.reads).toBe(3 * n + (n * (n + 1)) / 2);
      expect(online.writes).toBe(n);

      const offline = await measure("offline", n);
      expect(offline.reads).toBe(n * (3 + n));
      expect(offline.writes).toBe(1);
    }
  });

  it("a fold of a log that did not change reads but never writes", async () => {
    const store = await measure("online", 6);
    const before = { reads: store.reads, writes: store.writes };
    expect((await store.fold()).outcome).toBe("unchanged");
    expect(store.reads - before.reads).toBe(3 + 6);
    expect(store.writes).toBe(before.writes);
  });
});
