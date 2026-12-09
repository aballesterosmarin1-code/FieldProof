import { readFileSync } from "node:fs";
import { join } from "node:path";

import { HttpsError } from "firebase-functions/v2/https";
import { describe, expect, it } from "vitest";

import {
  parseResolveRequest,
  resolveConflict,
  type ConflictStore,
  type ResolutionEvent,
  type StoredResolution,
} from "../src/conflicts/resolveConflict.js";
import { newUlid } from "../src/conflicts/ulid.js";
import { foldEvents, type FoldedConflict, type RawEvent } from "../src/fold/foldEvents.js";
import { foldInspection, type FoldStore, type StoredInspection } from "../src/fold/foldInspection.js";
import { parseTemplate } from "../src/scoring/template.js";

/**
 * Supervisor resolution of answer conflicts: the `resolveConflict` callable
 * appends a `resolution` event and the fold applies it.
 */

const stored = JSON.parse(
  readFileSync(join(__dirname, "../../fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json"), "utf8"),
) as Record<string, unknown>;
const templateJson = { ...stored, requiredPhotos: [] };
const template = parseTemplate(templateJson);
const crew = { status: "in_progress", assignees: ["luis", "mara", "ana"] };

/** Increasing receipt times and ULIDs; server order = creation order below. */
let clock = Date.UTC(2026, 11, 9, 9, 0);
function tick(): Date {
  clock += 60_000;
  return new Date(clock);
}

function answer(authorUid: string, questionId: string, value: unknown, baseRevision: number): RawEvent {
  const receivedAt = tick();
  return {
    id: newUlid(receivedAt),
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

function resolution(conflict: FoldedConflict, candidateIndex: number, overrides: Record<string, unknown> = {}): RawEvent {
  const candidate = conflict.candidates[candidateIndex]!;
  const receivedAt = tick();
  return {
    id: newUlid(receivedAt),
    data: {
      type: "resolution",
      questionId: conflict.questionId,
      conflictId: conflict.conflictId,
      candidateEventId: candidate.eventId,
      value: candidate.value,
      authorUid: "priya",
      deviceId: null,
      baseRevision: 0,
      clientCreatedAt: receivedAt,
      receivedAt,
      ...overrides,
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

const fold = (events: RawEvent[]) => foldEvents(crew, template, "Europe/Madrid", events);

describe("folding resolution events", () => {
  it("settles a two-way conflict with the chosen value and unblocks scoring", () => {
    const log = [...luisRun(), answer("mara", "hose_ok", false, 0)];
    const [conflict] = fold(log).conflicts;
    const decision = resolution(conflict!, 1); // Mara: the hose is damaged
    const state = fold([...log, decision]);

    expect(state.conflicts).toHaveLength(1);
    expect(state.conflicts[0]).toMatchObject({
      conflictId: conflict!.conflictId,
      status: "resolved",
      resolution: {
        eventId: decision.id,
        authorUid: "priya",
        candidateEventId: conflict!.candidates[1]!.eventId,
        value: false,
        revision: 7,
      },
    });
    expect(state.conflicts[0]!.digest).not.toBe(conflict!.digest);
    expect(state.answers["hose_ok"]).toEqual({ value: false, eventId: decision.id, authorUid: "priya", revision: 7 });
    expect(state.openConflicts).toBe(0);
    expect(state.submitBlockers).toEqual([]);
    expect(state.result).toBe("fail");
    expect(state.ignoredEvents).toEqual([]);
  });

  it("settles a three-way conflict with any candidate, including the first answer", () => {
    const log = [...luisRun(), answer("mara", "pressure_bar", 6, 0), answer("ana", "pressure_bar", 20, 1)];
    const [conflict] = fold(log).conflicts;
    expect(conflict!.candidates.map((c) => c.value)).toEqual([12, 6, 20]);
    const state = fold([...log, resolution(conflict!, 0)]);
    expect(state.conflicts[0]!.status).toBe("resolved");
    expect(state.answers["pressure_bar"]?.value).toBe(12);
    expect(state.result).toBe("pass");
  });

  it("ignores a resolution of a conflict that is agreed, already resolved or unknown", () => {
    const log = [...luisRun(), answer("mara", "hose_ok", false, 0)];
    const [conflict] = fold(log).conflicts;
    const first = resolution(conflict!, 1);
    const second = resolution(conflict!, 0);
    const unknown = resolution({ ...conflict!, conflictId: newUlid(new Date(0)) }, 0);
    const state = fold([...log, first, second, unknown]);
    expect(state.ignoredEvents).toEqual([
      { eventId: second.id, reason: "conflict_not_open" },
      { eventId: unknown.id, reason: "conflict_not_open" },
    ]);
    expect(state.answers["hose_ok"]?.value).toBe(false);

    // Both sides came round to "true" before the supervisor decided.
    const agreedLog = [...log, answer("mara", "hose_ok", true, 6)];
    const [agreed] = fold(agreedLog).conflicts;
    expect(agreed!.status).toBe("agreed");
    const late = resolution(agreed!, 0);
    expect(fold([...agreedLog, late]).ignoredEvents).toEqual([{ eventId: late.id, reason: "conflict_not_open" }]);
  });

  it("ignores a resolution whose value does not match the candidate it names", () => {
    const log = [...luisRun(), answer("mara", "hose_ok", false, 0)];
    const [conflict] = fold(log).conflicts;
    const forged = resolution(conflict!, 1, { value: true });
    const outsider = resolution(conflict!, 1, { candidateEventId: log[0]!.id, value: true });
    const invalid = resolution(conflict!, 1, { value: "maybe" });
    const malformed = resolution(conflict!, 1, { conflictId: 7 });
    const state = fold([...log, forged, outsider, invalid, malformed]);
    expect(state.ignoredEvents.map((e) => e.reason)).toEqual([
      "conflict_not_open",
      "conflict_not_open",
      "invalid_value",
      "malformed",
    ]);
    expect(state.conflicts[0]!.status).toBe("open");
  });

  it("lets a technician change the answer after seeing the resolution", () => {
    const log = [...luisRun(), answer("mara", "hose_ok", false, 0)];
    const [conflict] = fold(log).conflicts;
    const state = fold([...log, resolution(conflict!, 1), answer("luis", "hose_ok", true, 7)]);
    expect(state.conflicts.map((c) => c.status)).toEqual(["resolved"]);
    expect(state.answers["hose_ok"]).toMatchObject({ value: true, authorUid: "luis" });
  });

  it("opens a new conflict when a late offline answer disagrees with the resolution", () => {
    const log = [...luisRun(), answer("mara", "hose_ok", false, 0)];
    const [conflict] = fold(log).conflicts;
    const decision = resolution(conflict!, 1);
    const ana = answer("ana", "hose_ok", true, 2); // offline since revision 2
    const state = fold([...log, decision, ana]);
    expect(state.conflicts.map((c) => [c.conflictId, c.status])).toEqual([
      [conflict!.conflictId, "resolved"],
      [ana.id, "open"],
    ]);
    expect(state.conflicts[1]!.candidates.map((c) => [c.authorUid, c.value])).toEqual([
      ["priya", false],
      ["ana", true],
    ]);
    expect(state.submitBlockers).toContain("open_conflicts");
    // An offline answer that agrees with the decision changes nothing.
    expect(fold([...log, decision, answer("ana", "hose_ok", false, 2)]).conflicts).toHaveLength(1);
  });

  it("folds the same log with a resolution to the same digest", () => {
    const log = [...luisRun(), answer("mara", "hose_ok", false, 0)];
    const [conflict] = fold(log).conflicts;
    const full = [...log, resolution(conflict!, 0)];
    expect(fold([...full].reverse()).digest).toBe(fold(full).digest);
  });
});

/**
 * One inspection in memory, with both the callable's store and the fold's
 * store, so a resolution goes through the whole path: callable → event →
 * fold → conflict document.
 */
class World {
  inspection: StoredInspection & { revision: number } = {
    status: "in_progress",
    templateId: "extinguisher-quarterly",
    templateVersion: 1,
    assignees: crew.assignees,
    foldDigest: null,
    conflictDigests: {},
    revision: 0,
  };
  exists = true;
  log: RawEvent[] = [];
  conflicts = new Map<string, Record<string, unknown>>();
  resolutions = new Map<string, StoredResolution>();
  created: { eventId: string; event: ResolutionEvent }[] = [];

  readonly foldStore: FoldStore = {
    transaction: async (_org, _id, fn) => {
      const pending: [string, Record<string, unknown>][] = [];
      let written: ReturnType<typeof foldEvents> | undefined;
      const result = await fn({
        inspection: async () => structuredClone(this.inspection),
        templateVersion: async () => templateJson,
        orgTimezone: async () => "Europe/Madrid",
        events: async () => structuredClone(this.log),
        write: (state) => (written = state),
        writeConflict: (c) => pending.push([c.conflictId, structuredClone({ ...c })]),
        withdrawConflict: (id) => pending.push([id, { ...this.conflicts.get(id), status: "withdrawn" }]),
      });
      if (written !== undefined) {
        for (const [id, doc] of pending) this.conflicts.set(id, doc);
        this.inspection = {
          ...this.inspection,
          status: written.status,
          revision: written.revision,
          foldDigest: written.digest,
          conflictDigests: Object.fromEntries(written.conflicts.map((c) => [c.conflictId, c.digest])),
        };
      }
      return result;
    },
  };

  readonly conflictStore: ConflictStore = {
    transaction: async (orgId, _inspectionId, conflictId, fn) => {
      const pending: { eventId: string; event: ResolutionEvent; marker: StoredResolution }[] = [];
      const result = await fn({
        inspection: async () =>
          this.exists && orgId === "acme" ? { status: this.inspection.status, revision: this.inspection.revision } : null,
        conflict: async () => {
          const doc = this.conflicts.get(conflictId);
          return doc === undefined ? null : (structuredClone(doc) as never);
        },
        resolution: async () => structuredClone(this.resolutions.get(conflictId) ?? null),
        create: (eventId, event, marker) => pending.push({ eventId, event, marker }),
      });
      for (const { eventId, event, marker } of pending) {
        if (this.resolutions.has(conflictId)) throw new Error("ALREADY_EXISTS");
        this.resolutions.set(conflictId, marker);
        this.created.push({ eventId, event });
        const receivedAt = tick();
        this.log.push({ id: eventId, data: { ...event, clientCreatedAt: receivedAt, receivedAt } });
      }
      return result;
    },
  };

  async append(...events: RawEvent[]) {
    for (const event of events) {
      this.log.push(event);
      await foldInspection(this.foldStore, "acme", "insp_1");
    }
  }

  conflict(id: string) {
    return this.conflicts.get(id) as unknown as FoldedConflict;
  }

  resolve(data: Record<string, unknown>, role = "supervisor", orgId = "acme") {
    return resolveConflict(
      { auth: { uid: "priya", token: { org_id: orgId, role } } as never, data },
      this.conflictStore,
      () => tick(),
    );
  }
}

async function worldWithConflict() {
  const world = new World();
  const luis = luisRun();
  const mara = answer("mara", "hose_ok", false, 0);
  await world.append(...luis, mara);
  const conflict = world.conflict(mara.id);
  const request = (candidateIndex: number) => ({
    inspectionId: "insp_1",
    conflictId: conflict.conflictId,
    candidateEventId: conflict.candidates[candidateIndex]!.eventId,
    conflictDigest: conflict.digest,
  });
  return { world, conflict, request };
}

async function refusal(promise: Promise<unknown>): Promise<{ code: string; reason: unknown; details: unknown }> {
  try {
    await promise;
  } catch (error) {
    expect(error).toBeInstanceOf(HttpsError);
    const e = error as HttpsError;
    return { code: e.code, reason: (e.details as { reason?: unknown } | undefined)?.reason, details: e.details };
  }
  throw new Error("expected a refusal");
}

describe("resolveConflict", () => {
  it("appends a resolution event that the fold applies", async () => {
    const { world, conflict, request } = await worldWithConflict();
    const response = await world.resolve(request(1));
    expect(response).toMatchObject({ value: false, created: true });
    expect(response.eventId).toMatch(/^[0-7][0-9A-HJKMNP-TV-Z]{25}$/);
    expect(world.created[0]!.event).toEqual({
      type: "resolution",
      questionId: "hose_ok",
      conflictId: conflict.conflictId,
      candidateEventId: conflict.candidates[1]!.eventId,
      value: false,
      authorUid: "priya",
      deviceId: null,
      baseRevision: 6,
    });

    await foldInspection(world.foldStore, "acme", "insp_1");
    expect(world.conflict(conflict.conflictId)).toMatchObject({ status: "resolved", resolution: { value: false } });
    expect(world.inspection.revision).toBe(7);
  });

  it("returns the first event on a retry, before and after the fold, and refuses a different choice", async () => {
    const { world, request } = await worldWithConflict();
    const first = await world.resolve(request(1));
    expect(await world.resolve(request(1))).toEqual({ ...first, created: false });
    await foldInspection(world.foldStore, "acme", "insp_1");
    expect(await world.resolve(request(1))).toEqual({ ...first, created: false });
    expect(await refusal(world.resolve(request(0)))).toMatchObject({
      code: "failed-precondition",
      reason: "already_resolved",
    });
    expect(world.created).toHaveLength(1);
  });

  it("refuses a resolver that showed an older version of the conflict", async () => {
    const { world, conflict, request } = await worldWithConflict();
    // Ana joins after the supervisor opened the conflict.
    await world.append(answer("ana", "hose_ok", true, 1));
    const result = await refusal(world.resolve(request(1)));
    expect(result).toMatchObject({ code: "failed-precondition", reason: "stale_conflict" });
    expect((result.details as { conflictDigest: string }).conflictDigest).toBe(
      world.conflict(conflict.conflictId).digest,
    );
    expect(world.created).toEqual([]);
  });

  it("refuses conflicts that are not open, unknown candidates and closed inspections", async () => {
    const { world, conflict, request } = await worldWithConflict();
    expect(await refusal(world.resolve({ ...request(1), candidateEventId: newUlid(new Date(1)) }))).toMatchObject({
      code: "invalid-argument",
      reason: "unknown_candidate",
    });
    expect(await refusal(world.resolve({ ...request(1), conflictId: newUlid(new Date(1)) }))).toMatchObject({
      code: "not-found",
      reason: "conflict_not_found",
    });

    await world.append(answer("mara", "hose_ok", true, 6)); // now agreed
    const agreed = world.conflict(conflict.conflictId);
    expect(
      await refusal(world.resolve({ ...request(0), conflictDigest: agreed.digest })),
    ).toMatchObject({ reason: "conflict_not_open", details: { status: "agreed" } });

    world.inspection.status = "submitted";
    expect(await refusal(world.resolve(request(0)))).toMatchObject({ reason: "inspection_closed" });
    world.exists = false;
    expect(await refusal(world.resolve(request(0)))).toMatchObject({ code: "not-found", reason: "inspection_not_found" });
    expect(world.created).toEqual([]);
  });

  it("only lets supervisors and admins of the inspection's org resolve", async () => {
    const { world, request } = await worldWithConflict();
    for (const role of ["technician", "client_viewer"]) {
      expect((await refusal(world.resolve(request(1), role))).code).toBe("permission-denied");
    }
    expect((await refusal(world.resolve(request(1), "admin", "globex"))).reason).toBe("inspection_not_found");
    await expect(
      resolveConflict({ data: request(1) }, world.conflictStore),
    ).rejects.toMatchObject({ code: "unauthenticated" });
    expect((await world.resolve(request(1), "admin")).created).toBe(true);
  });

  it("validates the payload", () => {
    const ok = {
      inspectionId: "insp_1",
      conflictId: newUlid(new Date(1)),
      candidateEventId: newUlid(new Date(2)),
      conflictDigest: "a".repeat(64),
    };
    expect(parseResolveRequest(ok)).toEqual(ok);
    for (const bad of [
      null,
      [],
      { ...ok, extra: 1 },
      { ...ok, inspectionId: "../x" },
      { ...ok, conflictId: "not-a-ulid" },
      { ...ok, candidateEventId: 5 },
      { ...ok, conflictDigest: "A".repeat(64) },
    ]) {
      expect(() => parseResolveRequest(bad)).toThrow(HttpsError);
    }
  });
});

describe("newUlid", () => {
  it("encodes time first so IDs sort by time, and matches the event ID pattern", () => {
    const a = newUlid(new Date(Date.UTC(2026, 11, 9)), new Uint8Array(10).fill(255));
    const b = newUlid(new Date(Date.UTC(2026, 11, 9) + 1), new Uint8Array(10));
    expect(a).toMatch(/^[0-7][0-9A-HJKMNP-TV-Z]{25}$/);
    expect(a.endsWith("Z".repeat(16))).toBe(true);
    expect(b.endsWith("0".repeat(16))).toBe(true);
    expect(a < b).toBe(true);
    expect(newUlid(new Date(0), new Uint8Array(10))).toBe("0".repeat(26));
  });
});
