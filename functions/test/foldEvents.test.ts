import { readFileSync } from "node:fs";
import { join } from "node:path";

import { beforeEach, describe, expect, it } from "vitest";

import {
  foldEvents,
  serverOrder,
  type FoldedConflict,
  type FoldedState,
  type RawEvent,
} from "../src/fold/foldEvents.js";
import { foldInspection, type FoldStore, type StoredInspection } from "../src/fold/foldInspection.js";
import { parseTemplate, type TemplateVersion } from "../src/scoring/template.js";

const stored = JSON.parse(
  readFileSync(join(__dirname, "../../fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json"), "utf8"),
) as Record<string, unknown>;
const template = parseTemplate(stored);
/** The same checklist without required photos, so a complete run gets a result and a date. */
const noPhotos: TemplateVersion = parseTemplate({ ...stored, requiredPhotos: [] });

const open = { status: "assigned", assignees: ["luis", "mara"] };

// ULIDs: 26 Crockford base32 characters, first one 0-7.
let counter = 0;
function ulid(): string {
  counter++;
  return `01JE${String(counter).padStart(22, "0")}`;
}

function at(iso: string): Date {
  return new Date(iso);
}

function answer(
  authorUid: string,
  questionId: string,
  value: unknown,
  receivedAt: string,
  id = ulid(),
  baseRevision = 0,
): RawEvent {
  return {
    id,
    data: {
      type: "answer",
      questionId,
      value,
      authorUid,
      deviceId: `${authorUid}-phone`,
      baseRevision,
      clientCreatedAt: at(receivedAt),
      receivedAt: at(receivedAt),
    },
  };
}

function event(type: string, authorUid: string, value: unknown, receivedAt: string, extra: Record<string, unknown> = {}): RawEvent {
  return {
    id: ulid(),
    data: { type, value, authorUid, deviceId: "d", baseRevision: 0, clientCreatedAt: at(receivedAt), receivedAt: at(receivedAt), ...extra },
  };
}

/** Every answer the extinguisher template needs, all passing. */
function completeRun(author = "luis", day = "2026-12-04"): RawEvent[] {
  return [
    answer(author, "accessible", true, `${day}T09:00:00Z`),
    answer(author, "pressure_bar", 12, `${day}T09:01:00Z`),
    answer(author, "seal_condition", "intact", `${day}T09:02:00Z`),
    answer(author, "hose_ok", true, `${day}T09:03:00Z`),
    answer(author, "label_readable", true, `${day}T09:04:00Z`),
  ];
}

function shuffled<T>(items: readonly T[], seed: number): T[] {
  const copy = [...items];
  let state = seed;
  for (let i = copy.length - 1; i > 0; i--) {
    state = (state * 1103515245 + 12345) % 2147483648;
    const j = state % (i + 1);
    [copy[i], copy[j]] = [copy[j]!, copy[i]!];
  }
  return copy;
}

describe("foldEvents", () => {
  it("leaves an inspection without events assigned and unscored", () => {
    const state = foldEvents(open, template, "Europe/Madrid", []);
    expect(state).toMatchObject({
      status: "assigned",
      revision: 0,
      answers: {},
      noteCount: 0,
      signature: null,
      result: null,
      score: null,
      scoring: null,
      ignoredEvents: [],
      lastEventId: null,
    });
    expect(state.digest).toMatch(/^[0-9a-f]{64}$/);
  });

  it("applies answers in server order and records where each came from", () => {
    const events = completeRun();
    const state = foldEvents(open, noPhotos, "Europe/Madrid", events);
    expect(state.status).toBe("in_progress");
    expect(state.revision).toBe(5);
    expect(state.answers["pressure_bar"]).toEqual({ value: 12, eventId: events[1]!.id, authorUid: "luis", revision: 2 });
    expect(state.lastEventId).toBe(events[4]!.id);
    expect(state.result).toBe("pass");
    expect(state.score).toEqual({ passed: 6, evaluated: 6 });
    expect(state.scoring?.reinspectionDue).toBe("2027-03-04");
  });

  it("gives the same state and digest whatever order the events are read in", () => {
    const events = [
      ...completeRun(),
      answer("mara", "pressure_bar", 6, "2026-12-04T09:05:00Z"),
      event("note", "mara", "Gauge needle sticks", "2026-12-04T09:05:00Z"),
    ];
    const reference = foldEvents(open, noPhotos, "Europe/Madrid", events);
    for (let seed = 1; seed <= 20; seed++) {
      expect(foldEvents(open, noPhotos, "Europe/Madrid", shuffled(events, seed))).toEqual(reference);
    }
  });

  it("lets the last valid answer win, by receipt time and then by event ID", () => {
    const first = answer("luis", "pressure_bar", 12, "2026-12-04T09:00:00Z", "01JE0000000000000000000010");
    const sameTimeLowerId = answer("mara", "pressure_bar", 6, "2026-12-04T09:10:00Z", "01JE0000000000000000000020");
    const sameTimeHigherId = answer("luis", "pressure_bar", 14, "2026-12-04T09:10:00Z", "01JE0000000000000000000030");
    // Created later on the device, but received earlier: server time decides.
    const earlierReceipt = answer("mara", "pressure_bar", 20, "2026-12-04T09:05:00Z", "01JE0000000000000000000090");
    const state = foldEvents(open, template, "UTC", [sameTimeHigherId, earlierReceipt, first, sameTimeLowerId]);
    expect(state.answers["pressure_bar"]).toMatchObject({ value: 14, eventId: sameTimeHigherId.id, revision: 4 });
  });

  it("ignores invalid answers without dropping the last valid one", () => {
    const events = [
      answer("luis", "pressure_bar", 12, "2026-12-04T09:00:00Z"),
      answer("luis", "pressure_bar", 31, "2026-12-04T09:01:00Z"),
      answer("luis", "pressure_bar", "12", "2026-12-04T09:02:00Z"),
      answer("luis", "seal_condition", "cracked", "2026-12-04T09:03:00Z"),
      answer("luis", "no_such_question", true, "2026-12-04T09:04:00Z"),
      event("answer", "luis", true, "2026-12-04T09:05:00Z"),
    ];
    const state = foldEvents(open, template, "UTC", events);
    expect(state.answers).toEqual({
      pressure_bar: { value: 12, eventId: events[0]!.id, authorUid: "luis", revision: 1 },
    });
    expect(state.ignoredEvents).toEqual([
      { eventId: events[1]!.id, reason: "invalid_value" },
      { eventId: events[2]!.id, reason: "invalid_value" },
      { eventId: events[3]!.id, reason: "invalid_value" },
      { eventId: events[4]!.id, reason: "unknown_question" },
      { eventId: events[5]!.id, reason: "unknown_question" },
    ]);
    // Ignored events still count: the revision is the length of the log.
    expect(state.revision).toBe(6);
  });

  it("ignores events from users who are not assigned, such as a removed assignee", () => {
    const events = [answer("sofia", "hose_ok", false, "2026-12-04T09:00:00Z")];
    const state = foldEvents(open, template, "UTC", events);
    expect(state.answers).toEqual({});
    expect(state.status).toBe("assigned");
    expect(state.result).toBeNull();
    expect(state.ignoredEvents).toEqual([{ eventId: events[0]!.id, reason: "not_assignee" }]);
  });

  it("counts notes, keeps the latest signature and checks both like the rules", () => {
    const signature = "10,10 20,20 30,30;40,40 50,50";
    const events = [
      event("note", "luis", "Cabinet door is stiff", "2026-12-04T09:00:00Z", { questionId: "accessible" }),
      event("note", "mara", "", "2026-12-04T09:01:00Z"),
      event("signature", "luis", "1,1", "2026-12-04T09:02:00Z"),
      event("signature", "mara", signature, "2026-12-04T09:03:00Z"),
      event("signature", "luis", "not a signature", "2026-12-04T09:04:00Z"),
      event("signature", "luis", signature, "2026-12-04T09:05:00Z", { questionId: "accessible" }),
    ];
    const state = foldEvents(open, template, "UTC", events);
    expect(state.noteCount).toBe(1);
    expect(state.signature).toEqual({ eventId: events[3]!.id, authorUid: "mara", revision: 4 });
    expect(state.ignoredEvents.map((e) => e.reason)).toEqual(["invalid_value", "invalid_value", "invalid_value"]);
  });

  it("does not fold photo references or submissions yet", () => {
    const events = [
      event("photo_ref", "luis", "photo-1", "2026-12-04T09:00:00Z", { questionId: "seal_condition" }),
      event("submit", "luis", true, "2026-12-04T09:01:00Z"),
    ];
    const state = foldEvents(open, template, "UTC", events);
    expect(state.status).toBe("assigned");
    expect(state.ignoredEvents.map((e) => e.reason)).toEqual(["unsupported_type", "unsupported_type"]);
  });

  it("puts events without a server receipt time or a ULID last, as malformed", () => {
    const noTime = answer("luis", "hose_ok", true, "2026-12-04T09:00:00Z");
    delete noTime.data["receivedAt"];
    const badId = answer("luis", "hose_ok", false, "2026-12-04T09:00:00Z", "not-a-ulid");
    const fine = answer("luis", "accessible", true, "2026-12-04T09:01:00Z");
    const missingValue = answer("luis", "accessible", false, "2026-12-04T09:02:00Z");
    delete missingValue.data["value"];
    const state = foldEvents(open, template, "UTC", [noTime, badId, fine, missingValue]);
    expect(serverOrder([noTime, badId, fine]).ordered.map((e) => e.id)).toEqual([fine.id]);
    expect(state.revision).toBe(2);
    expect(state.answers).toEqual({ accessible: { value: true, eventId: fine.id, authorUid: "luis", revision: 1 } });
    expect(state.ignoredEvents).toEqual([
      { eventId: missingValue.id, reason: "malformed" },
      { eventId: noTime.id, reason: "malformed" },
      { eventId: badId.id, reason: "malformed" },
    ]);
  });

  it("scores with the authoritative engine and dates the preview in the org's timezone", () => {
    // 23:30 UTC on 31 December is already 1 January in Madrid, still 31 December in Bogotá.
    const events = [
      ...completeRun("luis", "2026-12-31").slice(0, 4),
      // Mara had seen Luis's answers, so hers replaces his without a conflict.
      answer("mara", "hose_ok", false, "2026-12-31T23:30:00Z", ulid(), 4),
    ];
    const madrid = foldEvents(open, noPhotos, "Europe/Madrid", events);
    expect(madrid.result).toBe("fail");
    expect(madrid.scoring?.failedRules.map((r) => r.ruleId)).toEqual(["hose_damaged"]);
    expect(madrid.scoring?.reinspectionDue).toBe("2027-01-08");
    expect(foldEvents(open, noPhotos, "America/Bogota", events).scoring?.reinspectionDue).toBe("2027-01-07");
    // An unknown zone falls back to UTC instead of failing the fold.
    expect(foldEvents(open, noPhotos, "Mars/Olympus", events).scoring?.reinspectionDue).toBe("2027-01-07");
  });

  it("keeps the required-photo rule: the preview stays incomplete until photos are folded", () => {
    const state = foldEvents(open, template, "UTC", completeRun());
    expect(state.result).toBe("incomplete");
    expect(state.scoring?.missingPhotos).toEqual(["seal_condition"]);
    expect(state.scoring?.reinspectionDue).toBeNull();
  });

  it("never changes the status of a submitted or approved inspection", () => {
    for (const status of ["submitted", "approved"]) {
      expect(foldEvents({ ...open, status }, template, "UTC", completeRun()).status).toBe(status);
    }
  });

  it("changes the digest when the log changes and only then", () => {
    const events = completeRun();
    const before = foldEvents(open, template, "UTC", events);
    expect(foldEvents(open, template, "UTC", structuredClone(events)).digest).toBe(before.digest);
    const after = foldEvents(open, template, "UTC", [
      ...events,
      answer("mara", "hose_ok", true, "2026-12-04T10:00:00Z"),
    ]);
    expect(after.digest).not.toBe(before.digest);
    expect(after.revision).toBe(before.revision + 1);
  });
});

/** In-memory Firestore: one inspection, its events and the org. Writes apply only when `fn` succeeds. */
class FakeStore implements FoldStore {
  inspection: (StoredInspection & { state?: FoldedState }) | null = {
    status: "assigned",
    templateId: "extinguisher-quarterly",
    templateVersion: 1,
    assignees: ["luis", "mara"],
    foldDigest: null,
    conflictDigests: {},
  };
  conflictDocs = new Map<string, FoldedConflict | { status: "withdrawn" }>();
  conflictWrites = 0;
  templates = new Map<string, unknown>([["extinguisher-quarterly/1", stored]]);
  timezone: string | null = "Europe/Madrid";
  events: RawEvent[] = [];
  writes = 0;

  async transaction<T>(_orgId: string, _inspectionId: string, fn: Parameters<FoldStore["transaction"]>[2]) {
    let written: FoldedState | undefined;
    const conflictDocs = new Map(this.conflictDocs);
    let conflictWrites = 0;
    const result = await fn({
      inspection: async () => (this.inspection === null ? null : { ...this.inspection }),
      templateVersion: async (id, version) => structuredClone(this.templates.get(`${id}/${version}`) ?? null),
      orgTimezone: async () => this.timezone,
      events: async () => structuredClone(this.events),
      write: (state) => {
        written = state;
      },
      writeConflict: (conflict) => {
        conflictDocs.set(conflict.conflictId, structuredClone(conflict));
        conflictWrites++;
      },
      withdrawConflict: (conflictId) => {
        conflictDocs.set(conflictId, { status: "withdrawn" });
        conflictWrites++;
      },
    });
    if (written !== undefined && this.inspection !== null) {
      this.writes++;
      this.conflictWrites += conflictWrites;
      this.conflictDocs = conflictDocs;
      this.inspection = {
        ...this.inspection,
        status: written.status,
        foldDigest: written.digest,
        conflictDigests: Object.fromEntries(written.conflicts.map((c) => [c.conflictId, c.digest])),
        state: written,
      };
    }
    return result as T;
  }
}

describe("foldInspection", () => {
  let store: FakeStore;

  beforeEach(() => {
    store = new FakeStore();
  });

  it("writes the folded state once and nothing on a redelivered trigger", async () => {
    store.events = completeRun();
    const first = await foldInspection(store, "acme", "insp_1");
    expect(first).toMatchObject({ outcome: "folded", revision: 5 });
    expect(store.inspection?.state?.answers["hose_ok"]?.value).toBe(true);
    const { conflictWrites: _none, ...rest } = first as Extract<typeof first, { outcome: "folded" }>;
    for (let i = 0; i < 3; i++) {
      expect(await foldInspection(store, "acme", "insp_1")).toEqual({ ...rest, outcome: "unchanged" });
    }
    expect(store.writes).toBe(1);
  });

  it("folds a later event on top, keeping the revision monotonic", async () => {
    store.events = completeRun();
    await foldInspection(store, "acme", "insp_1");
    store.events.push(answer("mara", "pressure_bar", 6, "2026-12-04T10:00:00Z"));
    const second = await foldInspection(store, "acme", "insp_1");
    expect(second).toMatchObject({ outcome: "folded", revision: 6 });
    expect(store.inspection?.state?.answers["pressure_bar"]).toMatchObject({ value: 6, authorUid: "mara", revision: 6 });
    expect(store.writes).toBe(2);
  });

  it("gives the same result when triggers for earlier events arrive after later ones", async () => {
    const events = completeRun();
    // The trigger of event 5 runs first and already sees all five events;
    // triggers of events 1–4 arriving later fold the same log.
    store.events = events;
    const last = await foldInspection(store, "acme", "insp_1");
    for (let i = 0; i < 4; i++) expect((await foldInspection(store, "acme", "insp_1")).outcome).toBe("unchanged");
    expect(store.writes).toBe(1);
    expect(last).toMatchObject({ outcome: "folded", revision: 5 });
  });

  it("does nothing for a missing inspection or an unpublished template", async () => {
    store.events = completeRun();
    store.templates.clear();
    expect(await foldInspection(store, "acme", "insp_1")).toEqual({
      outcome: "template_unavailable",
      templateId: "extinguisher-quarterly",
      templateVersion: 1,
    });
    store.inspection = null;
    expect(await foldInspection(store, "acme", "insp_1")).toEqual({ outcome: "inspection_not_found" });
    expect(store.writes).toBe(0);
  });

  it("uses UTC when the org has no timezone", async () => {
    store.templates.set("extinguisher-quarterly/1", { ...stored, requiredPhotos: [] });
    store.timezone = null;
    store.events = completeRun("luis", "2026-12-31").map((e) => ({
      ...e,
      data: { ...e.data, receivedAt: at("2026-12-31T23:30:00Z") },
    }));
    await foldInspection(store, "acme", "insp_1");
    expect(store.inspection?.state?.scoring?.reinspectionDue).toBe("2027-03-31");
  });
});
