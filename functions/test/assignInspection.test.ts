import { HttpsError } from "firebase-functions/v2/https";
import { beforeEach, describe, expect, it } from "vitest";

import {
  assignInspection,
  inspectionIdFor,
  parseAssignRequest,
  type AssignmentStore,
  type NewInspection,
} from "../src/inspections/assignInspection.js";

const NOW = new Date("2026-12-04T09:00:00Z");

/** In-memory Auth + Firestore. Creates apply only when `fn` succeeds. */
class FakeStore implements AssignmentStore {
  readonly users = new Map<string, Record<string, unknown>>();
  readonly assets = new Map<string, { siteId: string; type: string }>();
  readonly templates = new Map<string, { latestVersion: number; versions: Record<number, string> }>();
  readonly inspections = new Map<string, NewInspection>();

  async userClaims(uid: string) {
    return this.users.get(uid) ?? null;
  }

  async transaction<T>(orgId: string, inspectionId: string, fn: Parameters<AssignmentStore["transaction"]>[2]) {
    const path = `orgs/${orgId}/inspections/${inspectionId}`;
    const created: NewInspection[] = [];
    const result = await fn({
      asset: async (id) => this.assets.get(`orgs/${orgId}/assets/${id}`) ?? null,
      latestTemplateVersion: async (t) => this.templates.get(`orgs/${orgId}/templates/${t}`)?.latestVersion ?? null,
      templateAssetType: async (t, v) => this.templates.get(`orgs/${orgId}/templates/${t}`)?.versions[v] ?? null,
      existing: async () => {
        const stored = this.inspections.get(path);
        return stored ? { requestHash: stored.requestHash, templateVersion: stored.templateVersion } : null;
      },
      create: (inspection) => created.push(structuredClone(inspection)),
    });
    for (const inspection of created) {
      if (this.inspections.has(path)) throw new Error(`ALREADY_EXISTS: ${path}`);
      this.inspections.set(path, inspection);
    }
    return result as T;
  }
}

function caller(uid: string, token: Record<string, unknown>) {
  return { uid, token: token as never, rawToken: "raw" };
}

const supervisor = caller("sara", { org_id: "acme", role: "supervisor" });
const admin = caller("ana", { org_id: "acme", role: "admin" });

const valid = {
  idempotencyKey: "assign-form-0001-abcd",
  assetId: "acme-asset-001",
  templateId: "extinguisher-quarterly",
  assignees: ["luis", "marta"],
  dueAt: "2026-12-10T17:00:00+01:00",
};

let store: FakeStore;

beforeEach(() => {
  store = new FakeStore();
  store.users.set("luis", { org_id: "acme", role: "technician" });
  store.users.set("marta", { org_id: "acme", role: "technician" });
  store.users.set("sara", { org_id: "acme", role: "supervisor" });
  store.users.set("sofia", { org_id: "globex", role: "technician" });
  store.assets.set("orgs/acme/assets/acme-asset-001", { siteId: "acme-harbor-a", type: "fire_extinguisher" });
  store.assets.set("orgs/acme/assets/acme-asset-002", { siteId: "acme-harbor-a", type: "forklift" });
  store.assets.set("orgs/globex/assets/globex-asset-001", { siteId: "globex-data-hall", type: "fire_extinguisher" });
  store.templates.set("orgs/acme/templates/extinguisher-quarterly", {
    latestVersion: 2,
    versions: { 1: "fire_extinguisher", 2: "fire_extinguisher" },
  });
});

const call = (auth: ReturnType<typeof caller> | undefined, data: unknown) =>
  assignInspection(auth === undefined ? { data } : { auth, data }, store, () => NOW);

async function refusal(promise: Promise<unknown>) {
  const error = await promise.then(
    () => {
      throw new Error("expected a refusal");
    },
    (e: unknown) => e,
  );
  expect(error).toBeInstanceOf(HttpsError);
  const httpsError = error as HttpsError;
  return { code: httpsError.code, reason: (httpsError.details as { reason?: string } | undefined)?.reason, error: httpsError };
}

describe("assignInspection", () => {
  it("creates an assigned inspection pinned to the latest published version", async () => {
    const response = await call(supervisor, valid);
    const id = inspectionIdFor("acme", "sara", valid.idempotencyKey);
    expect(response).toEqual({ inspectionId: id, templateVersion: 2, created: true });
    const stored = store.inspections.get(`orgs/acme/inspections/${id}`)!;
    expect(stored).toMatchObject({
      assetId: "acme-asset-001",
      siteId: "acme-harbor-a",
      templateId: "extinguisher-quarterly",
      templateVersion: 2,
      assignees: ["luis", "marta"],
      status: "assigned",
      revision: 0,
      result: null,
      score: null,
      createdBy: "sara",
    });
    expect(stored.dueAt.toISOString()).toBe("2026-12-10T16:00:00.000Z");
  });

  it("uses an explicit older version when asked", async () => {
    const response = await call(admin, { ...valid, templateVersion: 1 });
    expect(response.templateVersion).toBe(1);
  });

  it("returns the first inspection for a retry, also with assignees in another order", async () => {
    const first = await call(supervisor, valid);
    const retry = await call(supervisor, { ...valid, assignees: ["marta", "luis"], dueAt: "2026-12-10T16:00:00Z" });
    expect(retry).toEqual({ ...first, created: false });
    expect(store.inspections.size).toBe(1);
  });

  it("refuses a key reused for different content", async () => {
    await call(supervisor, valid);
    const { code, reason } = await refusal(call(supervisor, { ...valid, assignees: ["luis"] }));
    expect([code, reason]).toEqual(["failed-precondition", "idempotency_key_reused"]);
    expect(store.inspections.size).toBe(1);
  });

  it("keeps keys of different callers apart", async () => {
    await call(supervisor, valid);
    await call(admin, valid);
    expect(store.inspections.size).toBe(2);
  });

  it("only lets supervisors and admins assign", async () => {
    expect((await refusal(call(undefined, valid))).code).toBe("unauthenticated");
    for (const token of [
      { org_id: "acme", role: "technician" },
      { org_id: "acme", role: "client_viewer" },
      { org_id: "acme" },
      { role: "admin" },
      { org_id: "ACME", role: "admin" },
    ]) {
      expect((await refusal(call(caller("x", token), valid))).code).toBe("permission-denied");
    }
    expect(store.inspections.size).toBe(0);
  });

  it("only assigns technicians of the caller's org, with one answer for every other user", async () => {
    const { code, reason, error } = await refusal(
      call(supervisor, { ...valid, assignees: ["luis", "sara", "sofia", "ghost"] }),
    );
    expect([code, reason]).toEqual(["invalid-argument", "invalid_assignee"]);
    expect((error.details as { uids: string[] }).uids).toEqual(["ghost", "sara", "sofia"]);
    expect(store.inspections.size).toBe(0);
  });

  it("never reaches assets or templates of another org", async () => {
    const globexSupervisor = caller("gus", { org_id: "globex", role: "supervisor" });
    store.users.set("sofia", { org_id: "globex", role: "technician" });
    const { reason } = await refusal(
      call(globexSupervisor, { ...valid, assignees: ["sofia"], assetId: "globex-asset-001" }),
    );
    // Globex has no such template: acme's templates are invisible to it.
    expect(reason).toBe("template_not_found");
    const other = await refusal(call(supervisor, { ...valid, assetId: "globex-asset-001" }));
    expect([other.code, other.reason]).toEqual(["not-found", "asset_not_found"]);
  });

  it("refuses unpublished versions and templates for another asset type", async () => {
    expect((await refusal(call(supervisor, { ...valid, templateVersion: 3 }))).reason).toBe("template_not_found");
    expect((await refusal(call(supervisor, { ...valid, templateId: "forklift-daily" }))).reason).toBe(
      "template_not_found",
    );
    const mismatch = await refusal(call(supervisor, { ...valid, assetId: "acme-asset-002" }));
    expect([mismatch.code, mismatch.reason]).toEqual(["failed-precondition", "template_mismatch"]);
  });

  it("needs a due date in the future and within a year", async () => {
    for (const dueAt of ["2026-12-04T09:00:00Z", "2026-12-01T00:00:00Z", "2027-12-06T00:00:00Z"]) {
      const { code, reason } = await refusal(call(supervisor, { ...valid, dueAt }));
      expect([code, reason], dueAt).toEqual(["invalid-argument", "invalid_due"]);
    }
  });
});

describe("parseAssignRequest", () => {
  it.each([
    ["not an object", []],
    ["unknown field orgId", { ...valid, orgId: "globex" }],
    ["unknown field status", { ...valid, status: "approved" }],
    ["short key", { ...valid, idempotencyKey: "abc" }],
    ["bad asset id", { ...valid, assetId: "a/b" }],
    ["bad template id", { ...valid, templateId: "Extinguisher" }],
    ["version 0", { ...valid, templateVersion: 0 }],
    ["fractional version", { ...valid, templateVersion: 1.5 }],
    ["no assignees", { ...valid, assignees: [] }],
    ["six assignees", { ...valid, assignees: ["a", "b", "c", "d", "e", "f"] }],
    ["duplicate assignees", { ...valid, assignees: ["luis", "luis"] }],
    ["date without offset", { ...valid, dueAt: "2026-12-10T17:00:00" }],
    ["date only", { ...valid, dueAt: "2026-12-10" }],
    ["impossible date", { ...valid, dueAt: "2026-13-40T10:00:00Z" }],
  ])("refuses %s", (_name, data) => {
    expect(() => parseAssignRequest(data)).toThrow(HttpsError);
  });
});
