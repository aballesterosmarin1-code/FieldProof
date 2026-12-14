import functionsTest from "firebase-functions-test";
import { HttpsError } from "firebase-functions/v2/https";
import { afterAll, beforeEach, describe, expect, it } from "vitest";

import { readClaims } from "../src/claims/roles.js";
import {
  parseSetUserRoleRequest,
  setUserRole,
  type UserClaimsStore,
} from "../src/claims/setUserRole.js";
import { setUserRole as setUserRoleCallable } from "../src/index.js";

const testEnv = functionsTest();

afterAll(() => {
  testEnv.cleanup();
});

/** In-memory Auth users: uid → custom claims. */
class FakeStore implements UserClaimsStore {
  readonly users = new Map<string, Record<string, unknown>>();
  writes = 0;

  async getClaims(uid: string) {
    const claims = this.users.get(uid);
    return claims === undefined ? null : { ...claims };
  }

  async setClaims(uid: string, claims: Record<string, unknown>) {
    this.writes += 1;
    this.users.set(uid, { ...claims });
  }
}

function caller(uid: string, token: Record<string, unknown>) {
  return { uid, token: token as never, rawToken: "raw" };
}

const acmeAdmin = caller("ana", { org_id: "acme", role: "admin" });

async function expectCode(promise: Promise<unknown>, code: string) {
  const error = await promise.then(
    () => null,
    (e: unknown) => e,
  );
  expect(error).toBeInstanceOf(HttpsError);
  expect((error as HttpsError).code).toBe(code);
}

let store: FakeStore;

beforeEach(() => {
  store = new FakeStore();
  store.users.set("ana", { org_id: "acme", role: "admin" });
  store.users.set("luis", {});
  store.users.set("priya", { org_id: "acme", role: "supervisor", beta: true });
  store.users.set("zoe", { org_id: "globex", role: "technician" });
});

describe("readClaims", () => {
  it("accepts a complete, valid claim set", () => {
    expect(readClaims({ org_id: "acme", role: "client_viewer", iat: 1 })).toEqual({
      org_id: "acme",
      role: "client_viewer",
    });
  });

  it("keeps a client viewer's valid client and drops it for other roles", () => {
    expect(readClaims({ org_id: "acme", role: "client_viewer", client_id: "harbor-properties" })).toEqual({
      org_id: "acme",
      role: "client_viewer",
      client_id: "harbor-properties",
    });
    expect(readClaims({ org_id: "acme", role: "client_viewer", client_id: "Harbor Properties" })).toEqual({
      org_id: "acme",
      role: "client_viewer",
    });
    expect(readClaims({ org_id: "acme", role: "supervisor", client_id: "harbor-properties" })).toEqual({
      org_id: "acme",
      role: "supervisor",
    });
  });

  it.each([
    ["missing", undefined],
    ["empty", {}],
    ["role only", { role: "admin" }],
    ["org only", { org_id: "acme" }],
    ["unknown role", { org_id: "acme", role: "owner" }],
    ["role with other case", { org_id: "acme", role: "Admin" }],
    ["org with a slash", { org_id: "acme/x", role: "admin" }],
    ["org not a string", { org_id: 7, role: "admin" }],
  ])("rejects %s claims", (_name, claims) => {
    expect(readClaims(claims as Record<string, unknown> | undefined)).toBeNull();
  });
});

describe("parseSetUserRoleRequest", () => {
  it("accepts uid and role", () => {
    expect(parseSetUserRoleRequest({ uid: "luis", role: "technician" })).toEqual({
      uid: "luis",
      role: "technician",
    });
  });

  it.each([
    ["null", null],
    ["an array", ["luis", "admin"]],
    ["a missing uid", { role: "admin" }],
    ["an empty uid", { uid: "", role: "admin" }],
    ["a padded uid", { uid: " luis", role: "admin" }],
    ["a too long uid", { uid: "x".repeat(129), role: "admin" }],
    ["an unknown role", { uid: "luis", role: "owner" }],
    ["a client-chosen org", { uid: "luis", role: "admin", orgId: "globex" }],
    ["a raw claims object", { uid: "luis", role: "admin", claims: { org_id: "globex" } }],
    ["a client viewer without a client", { uid: "luis", role: "client_viewer" }],
    ["a client viewer with an empty client", { uid: "luis", role: "client_viewer", clientId: "" }],
    ["a client viewer with a malformed client", { uid: "luis", role: "client_viewer", clientId: "Harbor/Props" }],
    ["a client viewer with a too long client", { uid: "luis", role: "client_viewer", clientId: "a".repeat(65) }],
    ["a client for another role", { uid: "luis", role: "supervisor", clientId: "harbor-properties" }],
    ["a null client for another role", { uid: "luis", role: "supervisor", clientId: null }],
  ])("rejects %s", (_name, data) => {
    expect(() => parseSetUserRoleRequest(data)).toThrow(HttpsError);
  });
});

describe("setUserRole", () => {
  it("gives a user without claims a role in the admin's org", async () => {
    const result = await setUserRole({ auth: acmeAdmin, data: { uid: "luis", role: "technician" } }, store);

    expect(result).toEqual({ uid: "luis", orgId: "acme", role: "technician", clientId: null, changed: true });
    expect(store.users.get("luis")).toEqual({ org_id: "acme", role: "technician" });
  });

  it("changes the role of a user in the same org and keeps unrelated claims", async () => {
    await setUserRole({ auth: acmeAdmin, data: { uid: "priya", role: "admin" } }, store);

    expect(store.users.get("priya")).toEqual({ org_id: "acme", role: "admin", beta: true });
  });

  it("makes a user a client viewer of one client and moves them to another", async () => {
    const first = await setUserRole(
      { auth: acmeAdmin, data: { uid: "luis", role: "client_viewer", clientId: "harbor-properties" } },
      store,
    );
    expect(first).toEqual({ uid: "luis", orgId: "acme", role: "client_viewer", clientId: "harbor-properties", changed: true });
    expect(store.users.get("luis")).toEqual({ org_id: "acme", role: "client_viewer", client_id: "harbor-properties" });

    const same = await setUserRole(
      { auth: acmeAdmin, data: { uid: "luis", role: "client_viewer", clientId: "harbor-properties" } },
      store,
    );
    expect(same.changed).toBe(false);

    const moved = await setUserRole(
      { auth: acmeAdmin, data: { uid: "luis", role: "client_viewer", clientId: "riverside-health" } },
      store,
    );
    expect(moved.changed).toBe(true);
    expect(store.users.get("luis")).toEqual({ org_id: "acme", role: "client_viewer", client_id: "riverside-health" });
  });

  it("removes the client when a client viewer gets another role", async () => {
    store.users.set("dan", { org_id: "acme", role: "client_viewer", client_id: "harbor-properties", beta: true });
    const result = await setUserRole({ auth: acmeAdmin, data: { uid: "dan", role: "supervisor" } }, store);
    expect(result).toEqual({ uid: "dan", orgId: "acme", role: "supervisor", clientId: null, changed: true });
    expect(store.users.get("dan")).toEqual({ org_id: "acme", role: "supervisor", beta: true });
  });

  it("does not write when nothing changes", async () => {
    const result = await setUserRole({ auth: acmeAdmin, data: { uid: "priya", role: "supervisor" } }, store);

    expect(result.changed).toBe(false);
    expect(store.writes).toBe(0);
  });

  it("rejects anonymous callers", async () => {
    await expectCode(setUserRole({ data: { uid: "luis", role: "admin" } }, store), "unauthenticated");
  });

  it.each([
    ["no claims", {}],
    ["technician", { org_id: "acme", role: "technician" }],
    ["supervisor", { org_id: "acme", role: "supervisor" }],
    ["client viewer", { org_id: "acme", role: "client_viewer" }],
    ["admin role without org", { role: "admin" }],
    ["admin of a malformed org", { org_id: "ACME", role: "admin" }],
  ])("rejects callers with %s", async (_name, token) => {
    await expectCode(
      setUserRole({ auth: caller("mallory", token), data: { uid: "luis", role: "technician" } }, store),
      "permission-denied",
    );
    expect(store.writes).toBe(0);
  });

  it("does not let a technician promote themselves", async () => {
    store.users.set("luis", { org_id: "acme", role: "technician" });
    await expectCode(
      setUserRole(
        { auth: caller("luis", { org_id: "acme", role: "technician" }), data: { uid: "luis", role: "admin" } },
        store,
      ),
      "permission-denied",
    );
    expect(store.users.get("luis")).toEqual({ org_id: "acme", role: "technician" });
  });

  it("does not let an admin change their own role", async () => {
    await expectCode(
      setUserRole({ auth: acmeAdmin, data: { uid: "ana", role: "technician" } }, store),
      "failed-precondition",
    );
  });

  it("answers not-found for users of another org, like for unknown users", async () => {
    await expectCode(setUserRole({ auth: acmeAdmin, data: { uid: "zoe", role: "admin" } }, store), "not-found");
    await expectCode(setUserRole({ auth: acmeAdmin, data: { uid: "nobody", role: "admin" } }, store), "not-found");
    expect(store.users.get("zoe")).toEqual({ org_id: "globex", role: "technician" });
  });

  it("validates the payload before touching the store", async () => {
    await expectCode(
      setUserRole({ auth: acmeAdmin, data: { uid: "luis", role: "admin", orgId: "globex" } }, store),
      "invalid-argument",
    );
    expect(store.writes).toBe(0);
  });
});

describe("setUserRole callable", () => {
  it("rejects anonymous calls before reaching Firebase Auth", async () => {
    const wrapped = testEnv.wrap(setUserRoleCallable);
    await expectCode(
      (async () => wrapped({ data: { uid: "luis", role: "admin" } } as never))(),
      "unauthenticated",
    );
  });

  it("is deployed in the configured region", () => {
    expect(setUserRoleCallable.__endpoint.region).toEqual(["europe-west1"]);
    expect(setUserRoleCallable.__endpoint.callableTrigger).toBeDefined();
  });
});
