// Inspections and their event log: who reads them, and which events an
// assigned technician may append.

import { assertFails, assertSucceeds, type RulesTestEnvironment } from "@firebase/rules-unit-testing";
import {
  Timestamp,
  collection,
  deleteDoc,
  doc,
  getDoc,
  getDocs,
  query,
  serverTimestamp,
  setDoc,
  updateDoc,
  where,
  type Firestore,
} from "firebase/firestore";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { claims, otherOrgClaims, startRulesEnv } from "./env.js";

const INSPECTIONS = "orgs/acme/inspections";
const OPEN = `${INSPECTIONS}/insp_open`;
const OTHER = `${INSPECTIONS}/insp_other`;
const SUBMITTED = `${INSPECTIONS}/insp_submitted`;

const inspection = (assignees: string[], status: string) => ({
  assetId: "acme-asset-001",
  siteId: "acme-harbor-a",
  templateId: "extinguisher-quarterly",
  templateVersion: 1,
  assignees,
  status,
  dueAt: Timestamp.fromDate(new Date("2026-12-10T16:00:00Z")),
  revision: 2,
  result: null,
  score: null,
  createdBy: "u-supervisor",
  requestHash: "x",
});

let env: RulesTestEnvironment;
let ulidCounter = 0;

/** A fresh ULID-shaped ID per call. */
function nextId(): string {
  ulidCounter += 1;
  return `01JF${String(ulidCounter).padStart(22, "0")}`;
}

beforeAll(async () => {
  env = await startRulesEnv();
});

afterAll(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await setDoc(doc(db, OPEN), inspection(["u-luis", "u-marta"], "in_progress"));
    await setDoc(doc(db, OTHER), inspection(["u-marta"], "assigned"));
    await setDoc(doc(db, SUBMITTED), inspection(["u-luis"], "submitted"));
    await setDoc(doc(db, `${OPEN}/events/01JF0000000000000000000000`), {
      type: "answer",
      questionId: "accessible",
      value: true,
      authorUid: "u-marta",
      deviceId: "dev-m",
      baseRevision: 0,
      clientCreatedAt: Timestamp.now(),
      receivedAt: Timestamp.now(),
    });
  });
});

const luis = () => env.authenticatedContext("u-luis", claims.technician).firestore();
const marta = () => env.authenticatedContext("u-marta", claims.technician).firestore();

function answer(overrides: Record<string, unknown> = {}) {
  return {
    type: "answer",
    questionId: "pressure_bar",
    value: 12,
    authorUid: "u-luis",
    deviceId: "pixel-7-luis",
    baseRevision: 2,
    clientCreatedAt: Timestamp.fromDate(new Date("2026-12-04T09:00:00Z")),
    receivedAt: serverTimestamp(),
    ...overrides,
  };
}

const append = (db: Firestore, data: Record<string, unknown>, path = OPEN, id = nextId()) =>
  setDoc(doc(db, `${path}/events/${id}`), data);

describe("reading inspections", () => {
  it("lets a technician read and list only their own assignments", async () => {
    await assertSucceeds(getDoc(doc(luis(), OPEN)));
    await assertFails(getDoc(doc(luis(), OTHER)));
    const mine = await assertSucceeds(
      getDocs(query(collection(luis(), INSPECTIONS), where("assignees", "array-contains", "u-luis"))),
    );
    expect(mine.docs.map((d) => d.id).sort()).toEqual(["insp_open", "insp_submitted"]);
    // An unfiltered list could include other technicians' work.
    await assertFails(getDocs(collection(luis(), INSPECTIONS)));
    await assertFails(
      getDocs(query(collection(luis(), INSPECTIONS), where("assignees", "array-contains", "u-marta"))),
    );
  });

  it("lets supervisors and admins read every inspection of their org only", async () => {
    for (const role of ["supervisor", "admin"] as const) {
      const db = env.authenticatedContext(`u-${role}`, claims[role]).firestore();
      await assertSucceeds(getDoc(doc(db, OTHER)));
      await assertSucceeds(getDocs(collection(db, INSPECTIONS)));
      await assertSucceeds(getDocs(collection(db, `${OPEN}/events`)));
    }
    const globex = env.authenticatedContext("u-globex", otherOrgClaims.admin).firestore();
    await assertFails(getDoc(doc(globex, OPEN)));
    await assertFails(getDocs(collection(globex, `${OPEN}/events`)));
  });

  it("gives client viewers, claimless users and visitors nothing", async () => {
    for (const db of [
      env.authenticatedContext("u-client", claims.clientViewer).firestore(),
      env.authenticatedContext("u-new", {}).firestore(),
      env.unauthenticatedContext().firestore(),
    ]) {
      await assertFails(getDoc(doc(db, OPEN)));
      await assertFails(getDocs(collection(db, `${OPEN}/events`)));
    }
  });

  it("shows an inspection's events to its assignees only", async () => {
    await assertSucceeds(getDocs(collection(luis(), `${OPEN}/events`)));
    await assertFails(getDocs(collection(luis(), `${OTHER}/events`)));
  });

  it("lets no client create, change or delete an inspection", async () => {
    for (const db of [luis(), env.authenticatedContext("u-admin", claims.admin).firestore()]) {
      await assertFails(setDoc(doc(db, `${INSPECTIONS}/insp_new`), inspection(["u-luis"], "assigned")));
      await assertFails(updateDoc(doc(db, OPEN), { status: "approved" }));
      await assertFails(updateDoc(doc(db, OPEN), { assignees: ["u-luis", "u-intruder"] }));
      await assertFails(deleteDoc(doc(db, OPEN)));
    }
  });
});

describe("conflicts", () => {
  const CONFLICT = `${OPEN}/conflicts/01JF0000000000000000000000`;

  beforeEach(async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await setDoc(doc(ctx.firestore(), CONFLICT), { questionId: "accessible", status: "open", candidates: [] });
    });
  });

  it("are read by supervisors and admins of the org, never by technicians, even assigned ones", async () => {
    for (const role of ["supervisor", "admin"] as const) {
      const db = env.authenticatedContext(`u-${role}`, claims[role]).firestore();
      await assertSucceeds(getDoc(doc(db, CONFLICT)));
      await assertSucceeds(getDocs(query(collection(db, `${OPEN}/conflicts`), where("status", "==", "open"))));
    }
    await assertFails(getDoc(doc(luis(), CONFLICT)));
    await assertFails(getDocs(collection(marta(), `${OPEN}/conflicts`)));
    const globex = env.authenticatedContext("u-globex", otherOrgClaims.admin).firestore();
    await assertFails(getDoc(doc(globex, CONFLICT)));
    await assertFails(getDoc(doc(env.authenticatedContext("u-client", claims.clientViewer).firestore(), CONFLICT)));
  });

  it("are never written by a client, and nobody can append a resolution event", async () => {
    const admin = env.authenticatedContext("u-admin", claims.admin).firestore();
    await assertFails(updateDoc(doc(admin, CONFLICT), { status: "resolved" }));
    await assertFails(setDoc(doc(admin, `${OPEN}/resolutions/01JF0000000000000000000000`), { eventId: "x" }));
    const resolution = answer({
      type: "resolution",
      questionId: "accessible",
      conflictId: "01JF0000000000000000000000",
      candidateEventId: "01JF0000000000000000000000",
      value: true,
    });
    // An assignee may append answers, but not decide a conflict.
    await assertFails(append(luis(), resolution));
    await assertFails(append(admin, { ...resolution, authorUid: "u-admin" }));
  });
});

describe("photo records", () => {
  const PHOTO = `${OPEN}/photos/01JFPH0T000000000000000001`;
  const record = { status: "accepted", questionId: "seal_condition", uploadedBy: "u-luis", reason: null };

  beforeEach(async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await setDoc(doc(ctx.firestore(), PHOTO), record);
      await setDoc(doc(ctx.firestore(), `${OTHER}/photos/01JFPH0T000000000000000002`), record);
    });
  });

  it("have the inspection's readers: its assignees, supervisors and admins of the org", async () => {
    await assertSucceeds(getDoc(doc(luis(), PHOTO)));
    await assertSucceeds(getDocs(collection(marta(), `${OPEN}/photos`)));
    await assertFails(getDocs(collection(luis(), `${OTHER}/photos`)));
    for (const role of ["supervisor", "admin"] as const) {
      const db = env.authenticatedContext(`u-${role}`, claims[role]).firestore();
      await assertSucceeds(getDocs(collection(db, `${OTHER}/photos`)));
    }
    for (const db of [
      env.authenticatedContext("u-globex", otherOrgClaims.admin).firestore(),
      env.authenticatedContext("u-client", claims.clientViewer).firestore(),
      env.unauthenticatedContext().firestore(),
    ]) {
      await assertFails(getDoc(doc(db, PHOTO)));
    }
  });

  it("are never written by a client, so an upload cannot be marked accepted", async () => {
    for (const db of [luis(), env.authenticatedContext("u-admin", claims.admin).firestore()]) {
      await assertFails(setDoc(doc(db, `${OPEN}/photos/01JFPH0T000000000000000003`), record));
      await assertFails(updateDoc(doc(db, PHOTO), { status: "rejected" }));
      await assertFails(deleteDoc(doc(db, PHOTO)));
    }
  });
});

describe("appending events", () => {
  it("accepts answers of every type, notes and signatures from an assignee", async () => {
    for (const value of [true, 12, 7.5, "intact"]) {
      await assertSucceeds(append(luis(), answer({ value })));
    }
    await assertSucceeds(append(luis(), answer({ type: "note", questionId: "hose_ok", value: "Kinked near the nozzle" })));
    const { questionId: _q, ...general } = answer({ type: "note", value: "Cabinet door sticks" });
    await assertSucceeds(append(luis(), general));
    const { questionId: _s, ...signature } = answer({ type: "signature", value: "0,0 10,12 20,30;40,40 41,45" });
    await assertSucceeds(append(luis(), signature));
  });

  it("refuses technicians who are not assigned, other roles and other orgs", async () => {
    await assertFails(append(luis(), answer(), OTHER));
    for (const [uid, token] of [
      ["u-luis", claims.supervisor],
      ["u-luis", claims.admin],
      ["u-luis", claims.clientViewer],
      ["u-luis", otherOrgClaims.technician],
      ["u-luis", {}],
    ] as const) {
      await assertFails(append(env.authenticatedContext(uid, token).firestore(), answer()));
    }
    await assertFails(append(env.unauthenticatedContext().firestore(), answer()));
  });

  it("refuses events once the inspection is submitted, or for a missing one", async () => {
    await assertFails(append(luis(), answer({ baseRevision: 0 }), SUBMITTED));
    await assertFails(append(luis(), answer({ baseRevision: 0 }), `${INSPECTIONS}/insp_missing`));
  });

  it("requires the caller as author and the server time as receipt time", async () => {
    await assertFails(append(luis(), answer({ authorUid: "u-marta" })));
    await assertFails(append(luis(), answer({ receivedAt: Timestamp.fromDate(new Date("2026-12-04T09:00:00Z")) })));
    const { receivedAt: _r, ...withoutReceipt } = answer();
    await assertFails(append(luis(), withoutReceipt));
    await assertFails(append(luis(), answer({ clientCreatedAt: "2026-12-04T09:00:00Z" })));
  });

  it("refuses a base revision the server has not reached", async () => {
    await assertSucceeds(append(luis(), answer({ baseRevision: 0 })));
    await assertFails(append(luis(), answer({ baseRevision: 3 })));
    await assertFails(append(luis(), answer({ baseRevision: -1 })));
    await assertFails(append(luis(), answer({ baseRevision: 1.5 })));
  });

  it("checks the ID, fields and values", async () => {
    await assertFails(append(luis(), answer(), OPEN, "not-a-ulid"));
    await assertFails(append(luis(), answer(), OPEN, "81JF0000000000000000000001"));
    await assertFails(append(luis(), answer({ status: "approved" })));
    await assertFails(append(luis(), answer({ score: 100 })));
    await assertFails(append(luis(), answer({ type: "submit" })));
    await assertFails(append(luis(), answer({ type: "photo_ref", value: "photo-1" })));
    await assertFails(append(luis(), answer({ value: null })));
    await assertFails(append(luis(), answer({ value: ["a"] })));
    await assertFails(append(luis(), answer({ value: "" })));
    await assertFails(append(luis(), answer({ value: "x".repeat(2001) })));
    const { questionId: _q, ...noQuestion } = answer();
    await assertFails(append(luis(), noQuestion));
    await assertFails(append(luis(), answer({ type: "note", value: "x".repeat(2001) })));
    await assertFails(append(luis(), answer({ type: "signature", value: "0,0 1,1" })));
    const { questionId: _s, ...signature } = answer({ type: "signature", value: "drawn by hand" });
    await assertFails(append(luis(), signature));
    await assertFails(append(luis(), answer({ deviceId: "" })));
  });

  it("never lets an event change or disappear", async () => {
    const existing = `${OPEN}/events/01JF0000000000000000000000`;
    await assertFails(updateDoc(doc(marta(), existing), { value: false }));
    await assertFails(setDoc(doc(marta(), existing), answer({ authorUid: "u-marta" })));
    await assertFails(deleteDoc(doc(marta(), existing)));
    const id = nextId();
    await assertSucceeds(append(luis(), answer(), OPEN, id));
    await assertFails(append(luis(), answer({ value: 13 }), OPEN, id));
  });
});

// docs/sync/protocol.md: a device that lost the acknowledgement of a write
// confirms it by rewriting the event's content with a merge. That is allowed
// only when nothing changes; a replay of the original `set` would move
// `receivedAt` and is refused.
describe("rewriting events (offline sync)", () => {
  const { receivedAt: _r, ...content } = answer();

  async function storedReceipt(id: string): Promise<unknown> {
    let receivedAt: unknown;
    await env.withSecurityRulesDisabled(async (ctx) => {
      receivedAt = (await getDoc(doc(ctx.firestore(), `${OPEN}/events/${id}`))).get("receivedAt");
    });
    return receivedAt;
  }

  it("lets the author rewrite an event identically, keeping its receipt time", async () => {
    const id = nextId();
    await assertSucceeds(append(luis(), answer(), OPEN, id));
    const first = await storedReceipt(id);
    const ref = doc(luis(), `${OPEN}/events/${id}`);
    await assertSucceeds(setDoc(ref, content, { merge: true }));
    await assertSucceeds(setDoc(ref, content, { merge: true }));
    await assertSucceeds(setDoc(ref, { ...content, receivedAt: first }));
    expect(await storedReceipt(id)).toEqual(first);
  });

  it("refuses a replayed create, which would move the event in server order", async () => {
    const id = nextId();
    await assertSucceeds(append(luis(), answer(), OPEN, id));
    await assertFails(append(luis(), answer(), OPEN, id));
    await assertFails(setDoc(doc(luis(), `${OPEN}/events/${id}`), { receivedAt: serverTimestamp() }, { merge: true }));
  });

  it("refuses a rewrite that changes, adds or drops anything", async () => {
    const id = nextId();
    await assertSucceeds(append(luis(), answer(), OPEN, id));
    const ref = doc(luis(), `${OPEN}/events/${id}`);
    for (const changed of [
      { ...content, value: 13 },
      { ...content, value: 12.5 },
      { ...content, baseRevision: 1 },
      { ...content, deviceId: "pixel-8-luis" },
      { ...content, clientCreatedAt: Timestamp.fromDate(new Date("2026-12-04T09:00:01Z")) },
      { ...content, status: "approved" },
    ]) {
      await assertFails(setDoc(ref, changed, { merge: true }));
    }
    await assertFails(setDoc(ref, content));
  });

  it("lets only the author confirm, and only while assigned", async () => {
    const existing = doc(marta(), `${OPEN}/events/01JF0000000000000000000000`);
    const martaContent = {
      type: "answer",
      questionId: "accessible",
      value: true,
      authorUid: "u-marta",
      deviceId: "dev-m",
      baseRevision: 0,
    };
    await assertSucceeds(setDoc(existing, martaContent, { merge: true }));
    await assertFails(setDoc(doc(luis(), `${OPEN}/events/01JF0000000000000000000000`), martaContent, { merge: true }));
    for (const token of [claims.supervisor, claims.admin, otherOrgClaims.technician, {}]) {
      const db = env.authenticatedContext("u-marta", token).firestore();
      await assertFails(setDoc(doc(db, `${OPEN}/events/01JF0000000000000000000000`), martaContent, { merge: true }));
    }
    await env.withSecurityRulesDisabled(async (ctx) => {
      await updateDoc(doc(ctx.firestore(), OPEN), { assignees: ["u-luis"] });
    });
    await assertFails(setDoc(existing, martaContent, { merge: true }));
  });

  it("still confirms the author's event after the inspection was submitted", async () => {
    const id = nextId();
    await assertSucceeds(append(luis(), answer(), OPEN, id));
    await env.withSecurityRulesDisabled(async (ctx) => {
      await updateDoc(doc(ctx.firestore(), OPEN), { status: "submitted" });
    });
    const ref = doc(luis(), `${OPEN}/events/${id}`);
    await assertSucceeds(setDoc(ref, content, { merge: true }));
    await assertFails(setDoc(ref, { ...content, value: 13 }, { merge: true }));
    await assertFails(append(luis(), answer()));
  });

  it("does not turn a rewrite of a missing event into a create", async () => {
    await assertFails(setDoc(doc(luis(), `${OPEN}/events/${nextId()}`), content, { merge: true }));
  });

  it("never allows deletion", async () => {
    const id = nextId();
    await assertSucceeds(append(luis(), answer(), OPEN, id));
    await assertFails(deleteDoc(doc(luis(), `${OPEN}/events/${id}`)));
  });
});
