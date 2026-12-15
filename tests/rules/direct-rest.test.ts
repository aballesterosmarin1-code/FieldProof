// Direct-write abuse suite: writes sent straight to the Firestore REST API,
// the way a scripted attacker with a valid ID token would, instead of
// through the SDK the apps use. The rules must hold for raw requests too:
// client-chosen server timestamps, atomic commits that smuggle one bad write
// among good ones, non-atomic batch writes, oversized or non-finite values,
// wrong value types, updates with field masks, and collection-group reads.
//
// Tokens are unsigned emulator tokens carrying the same claims `setUserRole`
// issues (the emulator accepts them; production verifies signatures, so a
// forged claim set is covered by App Check + Auth, not by these tests).

import { type RulesTestEnvironment } from "@firebase/rules-unit-testing";
import { Timestamp, doc, getDoc, setDoc } from "firebase/firestore";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { PROJECT_ID, claims, otherOrgClaims, startRulesEnv } from "./env.js";

const OPEN = "orgs/acme/inspections/insp_open";
const DB = `projects/${PROJECT_ID}/databases/(default)/documents`;

let env: RulesTestEnvironment;
let base: string;
let counter = 0;

/** A fresh ULID-shaped event ID per call. */
function nextId(): string {
  counter += 1;
  return `01JR${String(counter).padStart(22, "0")}`;
}

const b64url = (value: object) => Buffer.from(JSON.stringify(value)).toString("base64url");

/** An unsigned emulator ID token for `uid` with the given custom claims. */
function token(uid: string, custom: Record<string, unknown>): string {
  const now = Math.floor(Date.now() / 1000);
  const payload = {
    iss: `https://securetoken.google.com/${PROJECT_ID}`,
    aud: PROJECT_ID,
    iat: now,
    exp: now + 3600,
    auth_time: now,
    sub: uid,
    user_id: uid,
    firebase: { sign_in_provider: "custom", identities: {} },
    ...custom,
  };
  return `${b64url({ alg: "none", kid: "fakekid", typ: "JWT" })}.${b64url(payload)}.`;
}

const luis = token("u-luis", claims.technician);

interface RestResult {
  status: number;
  body: any;
}

async function rest(method: string, path: string, auth: string | null, body?: unknown): Promise<RestResult> {
  const response = await fetch(`${base}${path}`, {
    method,
    headers: {
      "content-type": "application/json",
      ...(auth === null ? {} : { authorization: `Bearer ${auth}` }),
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  return { status: response.status, body: await response.json().catch(() => ({})) };
}

type Fields = Record<string, unknown>;

/**
 * REST field values for a valid answer event by Luis; overrides replace whole
 * fields, and an `undefined` override removes the field.
 */
function eventFields(overrides: Fields = {}): Fields {
  const fields: Fields = {
    type: { stringValue: "answer" },
    questionId: { stringValue: "pressure_bar" },
    value: { integerValue: "12" },
    authorUid: { stringValue: "u-luis" },
    deviceId: { stringValue: "pixel-7-luis" },
    baseRevision: { integerValue: "2" },
    clientCreatedAt: { timestampValue: "2026-12-04T09:00:00Z" },
    ...overrides,
  };
  for (const key of Object.keys(fields)) if (fields[key] === undefined) delete fields[key];
  return fields;
}

/** A create-only write of an event, with `receivedAt` set to the server's request time. */
function createWrite(id: string, fields: Fields, serverTime = true) {
  return {
    update: { name: `${DB}/${OPEN}/events/${id}`, fields },
    currentDocument: { exists: false },
    ...(serverTime ? { updateTransforms: [{ fieldPath: "receivedAt", setToServerValue: "REQUEST_TIME" }] } : {}),
  };
}

const commit = (auth: string | null, writes: unknown[]) => rest("POST", ":commit", auth, { writes });

/** Whether an event exists, read with rules disabled. */
async function stored(id: string): Promise<boolean> {
  let exists = false;
  await env.withSecurityRulesDisabled(async (ctx) => {
    exists = (await getDoc(doc(ctx.firestore(), `${OPEN}/events/${id}`))).exists();
  });
  return exists;
}

/** Commits one event and returns the HTTP status and whether it was stored. */
async function tryEvent(overrides: Fields, auth: string | null = luis): Promise<{ status: number; stored: boolean }> {
  const id = nextId();
  const { status } = await commit(auth, [createWrite(id, eventFields(overrides))]);
  return { status, stored: await stored(id) };
}

const denied = { status: 403, stored: false };
const accepted = { status: 200, stored: true };

beforeAll(async () => {
  env = await startRulesEnv();
  const host = process.env.FIRESTORE_EMULATOR_HOST;
  if (!host) throw new Error("FIRESTORE_EMULATOR_HOST is not set; run through `npm run test:rules`.");
  base = `http://${host}/v1/${DB}`;
});

afterAll(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await setDoc(doc(db, OPEN), {
      assignees: ["u-luis", "u-marta"],
      status: "in_progress",
      revision: 2,
      templateId: "extinguisher-quarterly",
      templateVersion: 1,
    });
    await setDoc(doc(db, `${OPEN}/events/01JR0000000000000000000000`), {
      type: "answer",
      questionId: "accessible",
      value: true,
      authorUid: "u-luis",
      deviceId: "pixel-7-luis",
      baseRevision: 0,
      clientCreatedAt: Timestamp.now(),
      receivedAt: Timestamp.now(),
    });
  });
});

describe("direct REST writes of events", () => {
  it("accepts a well-formed event sent as a raw commit (the harness itself works)", async () => {
    expect(await tryEvent({})).toEqual(accepted);
  });

  it("refuses a client-chosen receivedAt, even one equal to the current time", async () => {
    for (const receivedAt of [new Date().toISOString(), "2020-01-01T00:00:00Z", "2099-01-01T00:00:00Z"]) {
      const id = nextId();
      const fields = eventFields({ receivedAt: { timestampValue: receivedAt } });
      const { status } = await commit(luis, [createWrite(id, fields, false)]);
      expect(status).toBe(403);
      expect(await stored(id)).toBe(false);
    }
  });

  it("refuses a whole atomic commit when one write in it is forged", async () => {
    const good = nextId();
    const forged = nextId();
    const { status } = await commit(luis, [
      createWrite(good, eventFields()),
      createWrite(forged, eventFields({ authorUid: { stringValue: "u-marta" } })),
    ]);
    expect(status).toBe(403);
    expect(await stored(good)).toBe(false);
    expect(await stored(forged)).toBe(false);
  });

  it("never stores the forged write of a non-atomic batchWrite", async () => {
    const good = nextId();
    const forged = nextId();
    const { status, body } = await rest("POST", ":batchWrite", luis, {
      writes: [createWrite(good, eventFields()), createWrite(forged, eventFields({ revision: { integerValue: "99" } }))],
    });
    expect(await stored(forged)).toBe(false);
    if (status === 200) {
      // Production: each write is judged on its own (gRPC 0 OK, 7 PERMISSION_DENIED).
      expect(body.status.map((s: { code?: number }) => s.code ?? 0)).toEqual([0, 7]);
      expect(await stored(good)).toBe(true);
    } else {
      // The emulator refuses the whole request instead.
      expect(status).toBe(403);
      expect(await stored(good)).toBe(false);
    }
  });

  it("refuses events written for another org, by a visitor or with a claimless token", async () => {
    expect(await tryEvent({}, null)).toEqual(denied);
    expect(await tryEvent({}, token("u-luis", {}))).toEqual(denied);
    expect(await tryEvent({}, token("u-luis", otherOrgClaims.technician))).toEqual(denied);
    expect(await tryEvent({}, token("u-luis", { org_id: "acme", role: "owner" }))).toEqual(denied);
    // Not an assignee, though a technician of the org.
    expect(await tryEvent({ authorUid: { stringValue: "u-pablo" } }, token("u-pablo", claims.technician))).toEqual(denied);
  });

  it("refuses smuggled state fields and client-only event types", async () => {
    for (const extra of [
      { status: { stringValue: "submitted" } },
      { conflictId: { stringValue: "01JR0000000000000000000000" } },
      { score: { integerValue: "100" } },
    ]) {
      expect(await tryEvent(extra)).toEqual(denied);
    }
    for (const type of ["resolution", "submission", "photo"]) {
      expect(await tryEvent({ type: { stringValue: type } })).toEqual(denied);
    }
  });

  it("refuses a baseRevision the server has not reached, or a non-integer one", async () => {
    expect(await tryEvent({ baseRevision: { integerValue: "3" } })).toEqual(denied);
    expect(await tryEvent({ baseRevision: { integerValue: "-1" } })).toEqual(denied);
    expect(await tryEvent({ baseRevision: { doubleValue: 1.5 } })).toEqual(denied);
    expect(await tryEvent({ baseRevision: { stringValue: "2" } })).toEqual(denied);
  });
});

describe("oversized and malformed values", () => {
  const note = (value: string) => ({ type: { stringValue: "note" }, value: { stringValue: value } });

  it("caps notes and text answers at 2,000 characters", async () => {
    expect(await tryEvent(note("a".repeat(2000)))).toEqual(accepted);
    expect(await tryEvent(note("a".repeat(2001)))).toEqual(denied);
    expect(await tryEvent({ value: { stringValue: "b".repeat(2001) } })).toEqual(denied);
    expect(await tryEvent(note(""))).toEqual(denied);
  });

  it("refuses a note close to Firestore's 1 MiB document limit", async () => {
    const { status } = await commit(luis, [createWrite(nextId(), eventFields(note("x".repeat(1_000_000))))]);
    expect([400, 403]).toContain(status);
  });

  it("caps signatures at 20,000 characters of point data", async () => {
    const signature = (value: string) => ({
      type: { stringValue: "signature" },
      questionId: undefined,
      value: { stringValue: value },
    });
    const points = (n: number) => Array.from({ length: n }, (_, i) => `${i % 300},${i % 200}`).join(" ");
    const ok = points(10);
    expect(await tryEvent(signature(ok))).toEqual(accepted);
    const long = `${ok} ${"1,1 ".repeat(5000)}`.trim();
    expect(long.length).toBeGreaterThan(20_000);
    expect(await tryEvent(signature(long))).toEqual(denied);
    expect(await tryEvent(signature("<svg onload=alert(1)>"))).toEqual(denied);
  });

  it("refuses non-finite and out-of-range numbers", async () => {
    expect(await tryEvent({ value: { doubleValue: 1e9 } })).toEqual(accepted);
    expect(await tryEvent({ value: { doubleValue: -1e9 } })).toEqual(accepted);
    for (const value of ["NaN", "Infinity", "-Infinity"]) {
      expect(await tryEvent({ value: { doubleValue: value } })).toEqual(denied);
    }
    expect(await tryEvent({ value: { doubleValue: 1.0000001e9 } })).toEqual(denied);
    expect(await tryEvent({ value: { integerValue: "9223372036854775807" } })).toEqual(denied);
  });

  it("refuses values of other Firestore types", async () => {
    for (const value of [
      { nullValue: null },
      { mapValue: { fields: { text: { stringValue: "ok" } } } },
      { arrayValue: { values: [{ stringValue: "ok" }] } },
      { bytesValue: Buffer.from("ok").toString("base64") },
      { referenceValue: `${DB}/orgs/acme` },
      { geoPointValue: { latitude: 40.4, longitude: -3.7 } },
      { timestampValue: "2026-12-04T09:00:00Z" },
    ]) {
      expect(await tryEvent({ value })).toEqual(denied);
    }
    expect(await tryEvent({ clientCreatedAt: { stringValue: "2026-12-04T09:00:00Z" } })).toEqual(denied);
    expect(await tryEvent({ deviceId: { stringValue: "d".repeat(65) } })).toEqual(denied);
  });
});

describe("changing stored data through the REST API", () => {
  const EXISTING = `/${OPEN}/events/01JR0000000000000000000000`;

  it("refuses a PATCH with a field mask, a full overwrite and a DELETE of an event", async () => {
    const masked = await rest("PATCH", `${EXISTING}?updateMask.fieldPaths=value`, luis, {
      fields: { value: { booleanValue: false } },
    });
    expect(masked.status).toBe(403);
    const overwrite = await rest("PATCH", EXISTING, luis, { fields: eventFields() });
    expect(overwrite.status).toBe(403);
    expect((await rest("DELETE", EXISTING, luis)).status).toBe(403);
    let value: unknown;
    await env.withSecurityRulesDisabled(async (ctx) => {
      value = (await getDoc(doc(ctx.firestore(), EXISTING.slice(1)))).get("value");
    });
    expect(value).toBe(true);
  });

  it("refuses writes to server-owned documents for every role", async () => {
    const admin = token("u-admin", claims.admin);
    const supervisor = token("u-sup", claims.supervisor);
    for (const auth of [luis, admin, supervisor]) {
      for (const path of [
        `/${OPEN}?updateMask.fieldPaths=status`,
        "/orgs/acme/reports/rep_forged",
        "/orgs/acme/ai_drafts/rpt_forged",
        "/orgs/acme/ai_usage/2026-12-15",
        `/${OPEN}/resolutions/01JR0000000000000000000000`,
        `/${OPEN}/photos/01JR0000000000000000000000`,
        "/orgs/acme/templates/extinguisher-quarterly/versions/2",
      ]) {
        const { status } = await rest("PATCH", path, auth, { fields: { status: { stringValue: "approved" } } });
        expect({ path, status }).toEqual({ path, status: 403 });
      }
    }
  });

  it("refuses an unfiltered collection-group read of every org's events", async () => {
    for (const auth of [luis, token("u-admin", claims.admin)]) {
      const { status } = await rest("POST", ":runQuery", auth, {
        structuredQuery: { from: [{ collectionId: "events", allDescendants: true }] },
      });
      expect(status).toBe(403);
    }
  });
});
