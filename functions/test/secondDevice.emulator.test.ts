import { readFileSync } from "node:fs";
import { join } from "node:path";

import { deleteApp, getApps } from "firebase-admin/app";
import { FieldValue, Timestamp, getFirestore, type DocumentReference, type Firestore } from "firebase-admin/firestore";
import { HttpsError } from "firebase-functions/v2/https";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { ensureAdminApp } from "../src/adminApp.js";
import { adminConflictStore } from "../src/conflicts/adminStore.js";
import { resolveConflict } from "../src/conflicts/resolveConflict.js";
import { newUlid } from "../src/conflicts/ulid.js";
import { adminFoldStore } from "../src/fold/adminStore.js";
import { foldInspection } from "../src/fold/foldInspection.js";

/**
 * Conflict semantics end to end on the Firestore emulator: scripted devices
 * write events the way the mobile app does (content + server timestamp,
 * `baseRevision` = the revision the device last saw), the real fold and
 * `resolveConflict` run against Firestore with their Admin SDK stores, and
 * every fold is called once per created event, as the trigger does.
 *
 * Runs only against the Firestore emulator: `npm run test:conflicts` from the
 * repo root. See docs/sync/conflicts.md for the scenarios in diagrams.
 */
const emulator = process.env.FIRESTORE_EMULATOR_HOST;

const ORG = "acme";
const template = {
  ...(JSON.parse(
    readFileSync(join(__dirname, "../../fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json"), "utf8"),
  ) as Record<string, unknown>),
  requiredPhotos: [],
};

interface Candidate {
  eventId: string;
  authorUid: string;
  deviceId: string | null;
  value: unknown;
}

interface ConflictDoc {
  questionId: string;
  status: string;
  digest: string;
  candidates: Candidate[];
  resolution?: { candidateEventId: string; value: unknown; authorUid: string };
  updatedAt: Timestamp;
}

/**
 * One technician's device. While online it sends each answer at once; while
 * offline it queues them with the revision it saw last, and `reconnect()`
 * sends the queue in creation order. The fold after each write stands in for
 * the `onEventCreated` trigger.
 */
class Device {
  seenRevision = 0;
  online = true;
  readonly queue: { id: string; content: Record<string, unknown> }[] = [];
  readonly sent: string[] = [];

  constructor(
    private readonly scenario: Scenario,
    readonly uid: string,
    readonly deviceId: string,
  ) {}

  /** What a listener on the inspection gives the device while online. */
  async refresh(): Promise<void> {
    this.seenRevision = await this.scenario.revision();
  }

  goOffline(): void {
    this.online = false;
  }

  async answer(questionId: string, value: unknown): Promise<string> {
    const id = newUlid(new Date());
    this.queue.push({
      id,
      content: {
        type: "answer",
        questionId,
        value,
        authorUid: this.uid,
        deviceId: this.deviceId,
        baseRevision: this.seenRevision,
        clientCreatedAt: Timestamp.now(),
      },
    });
    if (this.online) await this.flush();
    return id;
  }

  async reconnect(): Promise<void> {
    this.online = true;
    await this.flush();
  }

  private async flush(): Promise<void> {
    while (this.queue.length > 0) {
      const { id, content } = this.queue.shift()!;
      await this.scenario.events().doc(id).create({ ...content, receivedAt: FieldValue.serverTimestamp() });
      this.sent.push(id);
      await this.scenario.fold();
    }
    await this.refresh();
  }
}

class Scenario {
  readonly ref: DocumentReference;

  constructor(
    db: Firestore,
    readonly inspectionId: string,
    private readonly assignees: string[],
  ) {
    this.ref = db.doc(`orgs/${ORG}/inspections/${inspectionId}`);
  }

  async create(): Promise<void> {
    await this.ref.set({
      status: "assigned",
      templateId: "extinguisher-quarterly",
      templateVersion: 1,
      assetId: "asset_1",
      assignees: this.assignees,
      revision: 0,
    });
  }

  device(uid: string, deviceId = `${uid}-phone`): Device {
    return new Device(this, uid, deviceId);
  }

  events() {
    return this.ref.collection("events");
  }

  fold() {
    return foldInspection(adminFoldStore(), ORG, this.inspectionId);
  }

  async inspection(): Promise<Record<string, unknown>> {
    return (await this.ref.get()).data()!;
  }

  async revision(): Promise<number> {
    const revision = (await this.inspection())["revision"];
    return typeof revision === "number" ? revision : 0;
  }

  async conflicts(): Promise<Map<string, ConflictDoc>> {
    const snap = await this.ref.collection("conflicts").get();
    return new Map(snap.docs.map((doc) => [doc.id, doc.data() as ConflictDoc]));
  }

  resolve(conflictId: string, conflict: ConflictDoc, candidateEventId: string) {
    return resolveConflict(
      {
        auth: { uid: "priya", token: { org_id: ORG, role: "supervisor" } } as never,
        data: { inspectionId: this.inspectionId, conflictId, candidateEventId, conflictDigest: conflict.digest },
      },
      adminConflictStore(),
    );
  }
}

async function refusalReason(promise: Promise<unknown>): Promise<unknown> {
  try {
    await promise;
  } catch (error) {
    expect(error).toBeInstanceOf(HttpsError);
    return ((error as HttpsError).details as { reason?: unknown } | undefined)?.reason;
  }
  throw new Error("expected a refusal");
}

const answerOf = (inspection: Record<string, unknown>, questionId: string) =>
  (inspection["answers"] as Record<string, { value: unknown; authorUid: string; conflictId?: string }>)[questionId];

describe.skipIf(!emulator)("conflicts with a second device on the Firestore emulator", () => {
  let db: Firestore;
  const run = Date.now().toString(36);

  beforeAll(async () => {
    process.env.GCLOUD_PROJECT ??= "demo-fieldproof";
    ensureAdminApp();
    db = getFirestore();
    await db.doc(`orgs/${ORG}`).set({ name: "Acme Facilities", timezone: "Europe/Madrid" }, { merge: true });
    await db.doc(`orgs/${ORG}/templates/extinguisher-quarterly/versions/1`).set(template);
  });

  afterAll(async () => {
    await Promise.all(getApps().map((app) => deleteApp(app)));
  });

  it("opens a conflict for an offline answer that disagrees, then a supervisor resolves it", async () => {
    const scenario = new Scenario(db, `insp_two_${run}`, ["luis", "mara"]);
    await scenario.create();
    const luis = scenario.device("luis");
    const mara = scenario.device("mara");

    // Both online for the first three answers.
    await luis.answer("accessible", true);
    await luis.answer("pressure_bar", 12);
    await luis.answer("seal_condition", "intact");
    await mara.refresh();
    expect(mara.seenRevision).toBe(3);

    // Mara loses the connection in the plant room; Luis keeps going.
    mara.goOffline();
    const luisHose = await luis.answer("hose_ok", true);
    await luis.answer("label_readable", true);
    const maraHose = await mara.answer("hose_ok", false); // disagrees, never saw Luis's answer
    await mara.answer("pressure_bar", 12); // same value: never a conflict
    await mara.answer("label_readable", true); // same value
    expect(mara.queue).toHaveLength(3);
    expect(await scenario.revision()).toBe(5);

    await mara.reconnect();
    const blocked = await scenario.inspection();
    expect(blocked["revision"]).toBe(8);
    expect(blocked["openConflicts"]).toBe(1);
    expect(blocked["submitBlockers"]).toEqual(["open_conflicts", "incomplete"]);
    expect(blocked["result"]).toBe("incomplete");
    expect(answerOf(blocked, "hose_ok")).toMatchObject({ value: false, authorUid: "mara", conflictId: maraHose });

    const conflicts = await scenario.conflicts();
    expect([...conflicts.keys()]).toEqual([maraHose]);
    const conflict = conflicts.get(maraHose)!;
    expect(conflict.status).toBe("open");
    expect(conflict.candidates.map((c) => [c.eventId, c.authorUid, c.deviceId, c.value])).toEqual([
      [luisHose, "luis", "luis-phone", true],
      [maraHose, "mara", "mara-phone", false],
    ]);

    // A redelivered trigger writes nothing, not even the conflict's timestamp.
    expect((await scenario.fold()).outcome).toBe("unchanged");
    expect((await scenario.conflicts()).get(maraHose)!.updatedAt.isEqual(conflict.updatedAt)).toBe(true);

    // The supervisor picks Mara's answer; a retry returns the same event.
    const first = await scenario.resolve(maraHose, conflict, maraHose);
    expect(first).toMatchObject({ value: false, created: true });
    expect(await scenario.resolve(maraHose, conflict, maraHose)).toEqual({ ...first, created: false });
    await scenario.fold();

    const settled = await scenario.inspection();
    expect(settled["revision"]).toBe(9);
    expect(settled["openConflicts"]).toBe(0);
    expect(settled["submitBlockers"]).toEqual([]);
    expect(answerOf(settled, "hose_ok")).toMatchObject({ value: false, authorUid: "priya" });
    expect(answerOf(settled, "hose_ok")?.conflictId).toBeUndefined();
    expect((await scenario.conflicts()).get(maraHose)).toMatchObject({
      status: "resolved",
      resolution: { candidateEventId: maraHose, value: false, authorUid: "priya" },
    });
    expect(await refusalReason(scenario.resolve(maraHose, conflict, luisHose))).toBe("already_resolved");

    // Luis sees the decision and changes nothing; Mara confirms it again.
    await luis.refresh();
    await mara.answer("hose_ok", false);
    expect((await scenario.inspection())["openConflicts"]).toBe(0);
    expect((await scenario.events().get()).size).toBe(10);
  });

  it("handles three devices, concurrent reconnects, a stale resolver and a late tablet", async () => {
    const scenario = new Scenario(db, `insp_three_${run}`, ["luis", "mara", "ana"]);
    await scenario.create();
    const luis = scenario.device("luis");
    const mara = scenario.device("mara");
    const ana = scenario.device("ana");

    mara.goOffline(); // offline from the start: saw revision 0
    await luis.answer("accessible", true);
    await ana.refresh();
    ana.goOffline(); // saw revision 1
    await luis.answer("pressure_bar", 12);
    await luis.answer("seal_condition", "intact");
    await luis.answer("hose_ok", true);
    await mara.answer("pressure_bar", 6);
    await ana.answer("pressure_bar", 20);

    // Both reconnect at the same moment: their writes and folds interleave,
    // and the transactions retry until every fold has seen the whole log.
    await Promise.all([mara.reconnect(), ana.reconnect()]);
    expect((await scenario.fold()).outcome).toBe("unchanged");

    let conflicts = [...(await scenario.conflicts()).entries()];
    expect(conflicts).toHaveLength(1);
    let [conflictId, conflict] = conflicts[0]!;
    expect(conflict.status).toBe("open");
    expect(conflict.candidates.map((c) => [c.authorUid, c.value]).sort()).toEqual([
      ["ana", 20],
      ["luis", 12],
      ["mara", 6],
    ]);
    const shown = conflict;

    // Ana, still on the old revision, reads the gauge again: her candidate is
    // replaced, so the conflict the supervisor is looking at is out of date.
    ana.goOffline();
    await ana.answer("pressure_bar", 21);
    await ana.reconnect();
    conflict = (await scenario.conflicts()).get(conflictId)!;
    expect(conflict.digest).not.toBe(shown.digest);
    expect(conflict.candidates.find((c) => c.authorUid === "ana")?.value).toBe(21);
    const maraCandidate = shown.candidates.find((c) => c.authorUid === "mara")!.eventId;
    expect(await refusalReason(scenario.resolve(conflictId, shown, maraCandidate))).toBe("stale_conflict");

    // Luis's tablet went offline before the decision.
    const tablet = scenario.device("luis", "luis-tablet");
    await tablet.refresh();
    tablet.goOffline();

    expect((await scenario.resolve(conflictId, conflict, maraCandidate)).created).toBe(true);
    await scenario.fold();
    let inspection = await scenario.inspection();
    expect(inspection["openConflicts"]).toBe(0);
    expect(answerOf(inspection, "pressure_bar")).toMatchObject({ value: 6, authorUid: "priya" });
    expect(inspection["result"]).toBe("fail"); // 6 bar is below the critical limit

    // The tablet's answer never saw the decision and disagrees with it: a new
    // conflict, against the resolution, blocks the inspection again.
    const late = await tablet.answer("pressure_bar", 12);
    await tablet.reconnect();
    inspection = await scenario.inspection();
    expect(inspection["openConflicts"]).toBe(1);
    expect(inspection["submitBlockers"]).toContain("open_conflicts");
    conflicts = [...(await scenario.conflicts()).entries()];
    expect(conflicts.map(([id, c]) => [id, c.status]).sort()).toEqual(
      [
        [conflictId, "resolved"],
        [late, "open"],
      ].sort(),
    );
    expect(conflicts.find(([id]) => id === late)![1].candidates.map((c) => [c.authorUid, c.deviceId, c.value])).toEqual([
      ["priya", null, 6],
      ["luis", "luis-tablet", 12],
    ]);
  });
});
