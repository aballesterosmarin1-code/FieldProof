import { readFileSync } from "node:fs";
import { join } from "node:path";

import { HttpsError } from "firebase-functions/v2/https";
import { describe, expect, it } from "vitest";

import { newUlid } from "../src/conflicts/ulid.js";
import type { RawEvent } from "../src/fold/foldEvents.js";
import { foldInspection, type FoldStore } from "../src/fold/foldInspection.js";
import {
  parseSubmitRequest,
  submitInspection,
  type SubmissionRecord,
  type SubmissionStore,
  type SubmissionTarget,
} from "../src/inspections/submitInspection.js";

/** `submitInspection`: authoritative re-fold, photo and conflict checks, idempotency. */

const template = JSON.parse(
  readFileSync(join(__dirname, "../../fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json"), "utf8"),
) as Record<string, unknown>;

let clock = Date.UTC(2026, 11, 11, 8, 0);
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

/** Luis answers every required question online, all passing (revision 5). */
function luisRun(): RawEvent[] {
  return [
    answer("luis", "accessible", true, 0),
    answer("luis", "pressure_bar", 12, 1),
    answer("luis", "seal_condition", "intact", 2),
    answer("luis", "hose_ok", true, 3),
    answer("luis", "label_readable", true, 4),
  ];
}

interface Stored {
  status: string;
  assignees: string[];
  events: RawEvent[];
  photos: { photoId: string; questionId: string; status: "accepted" | "rejected" }[];
  record: SubmissionRecord | null;
  writes: number;
  timezone: string | null;
  template: unknown;
}

function world(overrides: Partial<Stored> = {}) {
  const state: Stored = {
    status: "in_progress",
    assignees: ["luis", "mara"],
    events: luisRun(),
    photos: [{ photoId: "01JPHOTO000000000000000001", questionId: "seal_condition", status: "accepted" }],
    record: null,
    writes: 0,
    timezone: "Europe/Madrid",
    template,
    ...overrides,
  };
  let exists = true;
  const target = (): SubmissionTarget => ({
    status: state.status,
    templateId: "extinguisher-quarterly",
    templateVersion: 1,
    assignees: state.assignees,
    submission:
      state.record === null
        ? null
        : {
            revision: state.record.revision,
            result: state.record.scoring.result,
            reinspectionDue: state.record.scoring.reinspectionDue,
          },
  });
  const store: SubmissionStore = {
    async transaction(orgId, _inspectionId, fn) {
      return fn({
        inspection: async () => (exists && orgId === "acme" ? target() : null),
        templateVersion: async () => state.template,
        orgTimezone: async () => state.timezone,
        events: async () => state.events,
        acceptedPhotos: async () =>
          state.photos.filter((p) => p.status === "accepted").map(({ photoId, questionId }) => ({ photoId, questionId })),
        submit(record) {
          state.record = record;
          state.status = "submitted";
          state.writes++;
        },
      });
    },
  };
  const submit = (
    data: unknown,
    { uid = "luis", role = "technician", org = "acme", at = new Date(Date.UTC(2026, 11, 11, 23, 30)) } = {},
  ) => submitInspection({ auth: { uid, token: { org_id: org, role } } as never, data }, store, () => at);
  return {
    state,
    store,
    submit,
    remove: () => {
      exists = false;
    },
  };
}

async function refusal(promise: Promise<unknown>): Promise<Record<string, unknown>> {
  try {
    await promise;
  } catch (error) {
    expect(error).toBeInstanceOf(HttpsError);
    const e = error as HttpsError;
    return { code: e.code, ...(e.details as Record<string, unknown>), details: e.details };
  }
  throw new Error("expected a refusal");
}

describe("submitInspection", () => {
  it("submits a complete inspection with the authoritative score dated in the org timezone", async () => {
    const w = world();
    const response = await w.submit({ inspectionId: "insp_1", revision: 5 });
    expect(response).toEqual({
      status: "submitted",
      revision: 5,
      result: "pass",
      // 23:30 UTC on 11 Dec is 00:30 on 12 Dec in Madrid; 90 days later.
      reinspectionDue: "2027-03-12",
      created: true,
    });
    expect(w.state.record).toMatchObject({
      submittedBy: "luis",
      revision: 5,
      completedOn: "2026-12-12",
      photoIds: ["01JPHOTO000000000000000001"],
      scoring: { result: "pass", missingPhotos: [], missingRequired: [] },
    });
    expect(w.state.record!.foldDigest).toMatch(/^[0-9a-f]{64}$/);
  });

  it("is idempotent per revision, for any assignee", async () => {
    const w = world();
    await w.submit({ inspectionId: "insp_1", revision: 5 });
    const retry = await w.submit({ inspectionId: "insp_1", revision: 5 });
    expect(retry).toMatchObject({ created: false, result: "pass", revision: 5, reinspectionDue: "2027-03-12" });
    expect((await w.submit({ inspectionId: "insp_1", revision: 5 }, { uid: "mara" })).created).toBe(false);
    expect(w.state.writes).toBe(1);
    expect(await refusal(w.submit({ inspectionId: "insp_1", revision: 4 }))).toMatchObject({
      code: "failed-precondition",
      reason: "already_submitted",
      revision: 5,
    });
  });

  it("refuses a stale revision with the current one", async () => {
    const w = world();
    w.state.events.push(answer("mara", "remarks", "Bracket loose", 5));
    expect(await refusal(w.submit({ inspectionId: "insp_1", revision: 5 }))).toMatchObject({
      reason: "stale_revision",
      revision: 6,
    });
    expect(w.state.writes).toBe(0);
    expect((await w.submit({ inspectionId: "insp_1", revision: 6 })).created).toBe(true);
  });

  it("refuses while a conflict is open", async () => {
    const w = world();
    w.state.events.push(answer("mara", "hose_ok", false, 0));
    expect(await refusal(w.submit({ inspectionId: "insp_1", revision: 6 }))).toMatchObject({
      reason: "open_conflicts",
      openConflicts: 1,
    });
    expect(w.state.writes).toBe(0);
  });

  it("refuses missing required answers and photos; rejected photos do not count", async () => {
    const w = world({
      events: luisRun().filter((e) => e.data["questionId"] !== "hose_ok"),
      photos: [{ photoId: "01JPHOTO000000000000000002", questionId: "seal_condition", status: "rejected" }],
    });
    expect(await refusal(w.submit({ inspectionId: "insp_1", revision: 4 }))).toMatchObject({
      reason: "incomplete",
      missingRequired: ["hose_ok"],
      missingPhotos: ["seal_condition"],
    });
    expect(w.state.writes).toBe(0);
  });

  it("counts a photo for its question only", async () => {
    const w = world({
      photos: [{ photoId: "01JPHOTO000000000000000003", questionId: "hose_ok", status: "accepted" }],
    });
    expect(await refusal(w.submit({ inspectionId: "insp_1", revision: 5 }))).toMatchObject({
      reason: "incomplete",
      missingRequired: [],
      missingPhotos: ["seal_condition"],
    });
  });

  it("submits a failing inspection: a failed result is still complete", async () => {
    const events = luisRun();
    events[3] = answer("luis", "hose_ok", false, 3);
    const w = world({ events });
    expect(await w.submit({ inspectionId: "insp_1", revision: 5 })).toMatchObject({
      result: "fail",
      reinspectionDue: "2026-12-19",
    });
  });

  it("ignores answers from non-assignees when scoring", async () => {
    const w = world();
    w.state.events.push(answer("intruder", "hose_ok", false, 5));
    const response = await w.submit({ inspectionId: "insp_1", revision: 6 });
    expect(response.result).toBe("pass");
  });

  it("only lets assigned technicians of the inspection's org submit", async () => {
    const w = world();
    for (const role of ["supervisor", "admin", "client_viewer"]) {
      expect((await refusal(w.submit({ inspectionId: "insp_1", revision: 5 }, { role }))).code).toBe("permission-denied");
    }
    expect(await refusal(w.submit({ inspectionId: "insp_1", revision: 5 }, { uid: "ana" }))).toMatchObject({
      code: "not-found",
      reason: "inspection_not_found",
    });
    expect(await refusal(w.submit({ inspectionId: "insp_1", revision: 5 }, { org: "globex" }))).toMatchObject({
      reason: "inspection_not_found",
    });
    await expect(submitInspection({ data: { inspectionId: "insp_1", revision: 5 } }, w.store)).rejects.toMatchObject({
      code: "unauthenticated",
    });
    w.remove();
    expect((await refusal(w.submit({ inspectionId: "insp_1", revision: 5 }))).reason).toBe("inspection_not_found");
    expect(w.state.writes).toBe(0);
  });

  it("refuses closed inspections and unusable templates", async () => {
    expect(
      await refusal(world({ status: "approved" }).submit({ inspectionId: "insp_1", revision: 5 })),
    ).toMatchObject({ reason: "inspection_closed", status: "approved" });
    expect(
      await refusal(world({ template: { nope: true } }).submit({ inspectionId: "insp_1", revision: 5 })),
    ).toMatchObject({ reason: "template_unavailable" });
  });

  it("falls back to UTC for a missing or invalid org timezone", async () => {
    for (const timezone of [null, "Mars/Olympus"]) {
      const w = world({ timezone });
      expect((await w.submit({ inspectionId: "insp_1", revision: 5 })).reinspectionDue).toBe("2027-03-11");
    }
  });

  it("validates the payload", () => {
    const bad: unknown[] = [
      null,
      [],
      "insp_1",
      {},
      { inspectionId: "insp_1" },
      { inspectionId: "insp/1", revision: 1 },
      { inspectionId: "", revision: 1 },
      { inspectionId: "insp_1", revision: 0 },
      { inspectionId: "insp_1", revision: 1.5 },
      { inspectionId: "insp_1", revision: "1" },
      { inspectionId: "insp_1", revision: 1_000_001 },
      { inspectionId: "insp_1", revision: 1, status: "submitted" },
    ];
    for (const data of bad) {
      expect(() => parseSubmitRequest(data), JSON.stringify(data)).toThrow(HttpsError);
    }
    expect(parseSubmitRequest({ inspectionId: "insp_1", revision: 3 })).toEqual({ inspectionId: "insp_1", revision: 3 });
  });
});

describe("folding after submission", () => {
  it("leaves submitted and approved inspections alone", async () => {
    for (const status of ["submitted", "approved"]) {
      let writes = 0;
      const store: FoldStore = {
        transaction: (_org, _id, fn) =>
          fn({
            inspection: async () => ({
              status,
              templateId: "extinguisher-quarterly",
              templateVersion: 1,
              assignees: ["luis"],
              foldDigest: "old",
              conflictDigests: {},
            }),
            templateVersion: async () => template,
            orgTimezone: async () => "Europe/Madrid",
            events: async () => luisRun(),
            write: () => void writes++,
            writeConflict: () => void writes++,
            withdrawConflict: () => void writes++,
          }),
      };
      expect(await foldInspection(store, "acme", "insp_1")).toEqual({ outcome: "closed", status });
      expect(writes).toBe(0);
    }
  });
});
