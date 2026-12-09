import { readFileSync } from "node:fs";
import { join } from "node:path";

import { describe, expect, it } from "vitest";

import { foldEvents, isConcurrentDisagreement, type RawEvent } from "../src/fold/foldEvents.js";
import { foldInspection, type FoldStore, type StoredInspection } from "../src/fold/foldInspection.js";
import { parseTemplate } from "../src/scoring/template.js";

/**
 * Conflict detection during the fold (sync protocol, conflict rule): two
 * technicians answer the same question differently without having seen each
 * other's answer.
 */

const stored = JSON.parse(
  readFileSync(join(__dirname, "../../fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json"), "utf8"),
) as Record<string, unknown>;
const template = parseTemplate({ ...stored, requiredPhotos: [] });
const crew = { status: "assigned", assignees: ["luis", "mara", "ana"] };

let counter = 0;
/** Increasing ULIDs; all events below are received in this order. */
function nextId(): string {
  counter++;
  return `01JG${String(counter).padStart(22, "0")}`;
}

let minute = 0;
function answer(authorUid: string, questionId: string, value: unknown, baseRevision: number): RawEvent {
  minute++;
  const receivedAt = new Date(Date.UTC(2026, 11, 9, 9, minute));
  return {
    id: nextId(),
    data: {
      type: "answer",
      questionId,
      value,
      authorUid,
      deviceId: `${authorUid}-phone`,
      baseRevision,
      clientCreatedAt: receivedAt,
      receivedAt,
    },
  };
}

/** Luis answers everything online (revisions 1–5), all passing. */
function luisRun(): RawEvent[] {
  return [
    answer("luis", "accessible", true, 0),
    answer("luis", "pressure_bar", 12, 1),
    answer("luis", "seal_condition", "intact", 2),
    answer("luis", "hose_ok", true, 3),
    answer("luis", "label_readable", true, 4),
  ];
}

function fold(events: RawEvent[]) {
  return foldEvents(crew, template, "Europe/Madrid", events);
}

describe("conflict detection", () => {
  it("opens a conflict when two technicians answer differently without seeing each other", () => {
    const luis = luisRun();
    // Mara was offline since revision 0 and says the hose is damaged.
    const mara = answer("mara", "hose_ok", false, 0);
    const state = fold([...luis, mara]);

    expect(state.conflicts).toHaveLength(1);
    const [conflict] = state.conflicts;
    expect(conflict).toMatchObject({
      conflictId: mara.id,
      questionId: "hose_ok",
      status: "open",
      openedAtRevision: 6,
    });
    expect(conflict!.candidates).toEqual([
      {
        eventId: luis[3]!.id,
        authorUid: "luis",
        deviceId: "luis-phone",
        value: true,
        revision: 4,
        baseRevision: 3,
        receivedAt: "2026-12-09T09:04:00.000Z",
      },
      {
        eventId: mara.id,
        authorUid: "mara",
        deviceId: "mara-phone",
        value: false,
        revision: 6,
        baseRevision: 0,
        receivedAt: "2026-12-09T09:06:00.000Z",
      },
    ]);
    expect(conflict!.digest).toMatch(/^[0-9a-f]{64}$/);
    expect(state.openConflicts).toBe(1);
    // The later answer still shows, marked, but is not scored.
    expect(state.answers["hose_ok"]).toMatchObject({ value: false, authorUid: "mara", conflictId: mara.id });
    expect(state.result).toBe("incomplete");
    expect(state.scoring?.missingRequired).toEqual(["hose_ok"]);
    expect(state.submitBlockers).toEqual(["open_conflicts", "incomplete"]);
  });

  it("is not a conflict when both give the same value", () => {
    const state = fold([...luisRun(), answer("mara", "hose_ok", true, 0)]);
    expect(state.conflicts).toEqual([]);
    expect(state.result).toBe("pass");
    expect(state.submitBlockers).toEqual([]);
  });

  it("is not a conflict when the second technician had seen the first answer", () => {
    // Revision 4 is Luis's hose answer: Mara saw it and corrected it.
    const state = fold([...luisRun(), answer("mara", "hose_ok", false, 4)]);
    expect(state.conflicts).toEqual([]);
    expect(state.answers["hose_ok"]).toEqual(expect.not.objectContaining({ conflictId: expect.anything() }));
    expect(state.result).toBe("fail");
  });

  it("is not a conflict when one technician changes their own answer", () => {
    const state = fold([...luisRun(), answer("luis", "hose_ok", false, 0)]);
    expect(state.conflicts).toEqual([]);
    expect(state.answers["hose_ok"]?.value).toBe(false);
  });

  it("puts a third technician who also had not seen the others into the same conflict", () => {
    const luis = luisRun();
    const mara = answer("mara", "pressure_bar", 6, 0);
    const ana = answer("ana", "pressure_bar", 20, 1);
    const state = fold([...luis, mara, ana]);
    expect(state.conflicts).toHaveLength(1);
    expect(state.conflicts[0]!.conflictId).toBe(mara.id);
    expect(state.conflicts[0]!.candidates.map((c) => [c.authorUid, c.value])).toEqual([
      ["luis", 12],
      ["mara", 6],
      ["ana", 20],
    ]);
  });

  it("lets a third technician who agrees with one side join because they disagree with the other", () => {
    const luis = luisRun();
    const mara = answer("mara", "pressure_bar", 6, 0);
    const ana = answer("ana", "pressure_bar", 12, 0);
    const conflict = fold([...luis, mara, ana]).conflicts[0]!;
    expect(conflict.candidates.map((c) => c.authorUid)).toEqual(["luis", "mara", "ana"]);
    expect(conflict.status).toBe("open");
  });

  it("does not let an answer given after seeing every candidate join or close the conflict", () => {
    const luis = luisRun();
    const mara = answer("mara", "hose_ok", false, 0);
    // Ana saw revision 6, i.e. both answers, and gives her own.
    const ana = answer("ana", "hose_ok", true, 6);
    const state = fold([...luis, mara, ana]);
    expect(state.conflicts[0]!.candidates.map((c) => c.authorUid)).toEqual(["luis", "mara"]);
    expect(state.conflicts[0]!.status).toBe("open");
    expect(state.answers["hose_ok"]).toMatchObject({ authorUid: "ana", conflictId: mara.id });
    expect(state.submitBlockers).toContain("open_conflicts");
  });

  it("replaces a candidate with that technician's newer answer and settles when everybody agrees", () => {
    const luis = luisRun();
    const mara = answer("mara", "hose_ok", false, 0);
    const maraAgain = answer("mara", "hose_ok", true, 0);
    const state = fold([...luis, mara, maraAgain]);
    const [conflict] = state.conflicts;
    expect(conflict!.conflictId).toBe(mara.id);
    expect(conflict!.status).toBe("agreed");
    expect(conflict!.candidates.map((c) => c.eventId)).toEqual([luis[3]!.id, maraAgain.id]);
    expect(state.openConflicts).toBe(0);
    expect(state.answers["hose_ok"]).toEqual(expect.not.objectContaining({ conflictId: expect.anything() }));
    expect(state.result).toBe("pass");
    expect(state.submitBlockers).toEqual([]);
  });

  it("keeps conflicts on different questions apart, in the order they were opened", () => {
    const luis = luisRun();
    const seal = answer("mara", "seal_condition", "damaged", 0);
    const hose = answer("mara", "hose_ok", false, 0);
    const state = fold([...luis, seal, hose]);
    expect(state.conflicts.map((c) => [c.questionId, c.conflictId])).toEqual([
      ["seal_condition", seal.id],
      ["hose_ok", hose.id],
    ]);
    expect(state.openConflicts).toBe(2);
  });

  it("ignores invalid answers and other events for conflicts", () => {
    const luis = luisRun();
    const invalid = answer("mara", "pressure_bar", 999, 0);
    const outsider = answer("sofia", "pressure_bar", 6, 0);
    const state = fold([...luis, invalid, outsider]);
    expect(state.conflicts).toEqual([]);
  });

  it("detects the same conflicts whatever order the events are read in", () => {
    const events = [...luisRun(), answer("mara", "hose_ok", false, 0), answer("ana", "pressure_bar", 3, 1)];
    const reference = fold(events);
    expect(reference.conflicts).toHaveLength(2);
    for (let i = 0; i < events.length; i++) {
      const rotated = [...events.slice(i), ...events.slice(0, i)].reverse();
      expect(fold(rotated)).toEqual(reference);
    }
  });

  it("treats a missing or invalid baseRevision as having seen nothing", () => {
    const luis = luisRun();
    const mara = answer("mara", "hose_ok", false, 0);
    mara.data["baseRevision"] = "5";
    expect(fold([...luis, mara]).conflicts).toHaveLength(1);
  });

  it("states the rule on two answers", () => {
    const base = { eventId: "e", deviceId: null, receivedAt: "", revision: 3, baseRevision: 0 };
    const first = { ...base, authorUid: "luis", value: true, revision: 3 };
    expect(isConcurrentDisagreement({ ...base, authorUid: "mara", value: false, revision: 5, baseRevision: 2 }, first)).toBe(true);
    expect(isConcurrentDisagreement({ ...base, authorUid: "mara", value: false, revision: 5, baseRevision: 3 }, first)).toBe(false);
    expect(isConcurrentDisagreement({ ...base, authorUid: "mara", value: true, revision: 5, baseRevision: 0 }, first)).toBe(false);
    expect(isConcurrentDisagreement({ ...base, authorUid: "luis", value: false, revision: 5, baseRevision: 0 }, first)).toBe(false);
  });
});

/** Fold store that records conflict document writes like Firestore would. */
class ConflictStore implements FoldStore {
  inspection: StoredInspection = {
    status: "assigned",
    templateId: "extinguisher-quarterly",
    templateVersion: 1,
    assignees: crew.assignees,
    foldDigest: null,
    conflictDigests: {},
  };
  log: RawEvent[] = [];
  docs = new Map<string, Record<string, unknown>>();
  conflictWrites = 0;

  async transaction<T>(_orgId: string, _inspectionId: string, fn: Parameters<FoldStore["transaction"]>[2]) {
    const pending: [string, Record<string, unknown>][] = [];
    let written: { digest: string; conflicts: { conflictId: string; digest: string }[] } | undefined;
    const result = await fn({
      inspection: async () => structuredClone(this.inspection),
      templateVersion: async () => ({ ...stored, requiredPhotos: [] }),
      orgTimezone: async () => "Europe/Madrid",
      events: async () => structuredClone(this.log),
      write: (state) => {
        written = state;
      },
      writeConflict: (conflict) => pending.push([conflict.conflictId, structuredClone({ ...conflict })]),
      withdrawConflict: (id) => pending.push([id, { ...this.docs.get(id), status: "withdrawn" }]),
    });
    if (written !== undefined) {
      for (const [id, doc] of pending) this.docs.set(id, doc);
      this.conflictWrites += pending.length;
      this.inspection = {
        ...this.inspection,
        foldDigest: written.digest,
        conflictDigests: Object.fromEntries(written.conflicts.map((c) => [c.conflictId, c.digest])),
      };
    }
    return result as T;
  }

  fold() {
    return foldInspection(this, "acme", "insp_conflict");
  }
}

describe("foldInspection with conflicts", () => {
  it("writes a conflict document once and never again for later unrelated events", async () => {
    const store = new ConflictStore();
    const events = [...luisRun(), answer("mara", "hose_ok", false, 0), answer("mara", "accessible", true, 0)];
    const outcomes = [];
    for (const e of events) {
      store.log.push(e);
      outcomes.push(await store.fold());
      outcomes.push(await store.fold()); // redelivered trigger
    }
    expect(store.conflictWrites).toBe(1);
    expect([...store.docs.keys()]).toEqual([events[5]!.id]);
    expect(store.docs.get(events[5]!.id)).toMatchObject({ questionId: "hose_ok", status: "open" });
    expect(outcomes.at(-1)).toMatchObject({ outcome: "unchanged", openConflicts: 1 });
    expect(outcomes[10]).toMatchObject({ outcome: "folded", openConflicts: 1, conflictWrites: 1 });
  });

  it("rewrites a conflict document only when its content changes", async () => {
    const store = new ConflictStore();
    store.log.push(...luisRun(), answer("mara", "hose_ok", false, 0));
    await store.fold();
    store.log.push(answer("mara", "hose_ok", true, 0));
    expect(await store.fold()).toMatchObject({ outcome: "folded", openConflicts: 0, conflictWrites: 1 });
    expect(store.conflictWrites).toBe(2);
    expect([...store.docs.values()][0]).toMatchObject({ status: "agreed" });
  });

  it("withdraws a stored conflict the log no longer produces instead of deleting it", async () => {
    const store = new ConflictStore();
    const luis = luisRun();
    const mara = answer("mara", "hose_ok", false, 0);
    store.log.push(...luis, mara);
    await store.fold();
    // An event received before Mara's answer arrives late (receipt times of
    // concurrent writes can commit out of order): Luis's own correction now
    // sorts before Mara's answer and agrees with her.
    const late = answer("luis", "hose_ok", false, 4);
    late.data["receivedAt"] = new Date((mara.data["receivedAt"] as Date).getTime() - 30_000);
    store.log.push(late);
    const outcome = await store.fold();
    expect(outcome).toMatchObject({ outcome: "folded", openConflicts: 0, conflictWrites: 1 });
    expect(store.docs.get(mara.id)).toMatchObject({ status: "withdrawn", questionId: "hose_ok" });
  });
});
