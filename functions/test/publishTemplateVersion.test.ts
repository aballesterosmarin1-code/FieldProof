import { readFileSync } from "node:fs";
import { resolve } from "node:path";

import { HttpsError } from "firebase-functions/v2/https";
import { beforeEach, describe, expect, it } from "vitest";

import type { TemplateVersion } from "../src/scoring/template.js";
import {
  canonicalJson,
  parsePublishRequest,
  publishTemplateVersion,
  type PublishWrite,
  type TemplateHead,
  type TemplateStore,
} from "../src/templates/publishTemplateVersion.js";

const TEMPLATES = resolve(__dirname, "../../fixtures/scoring-golden/templates");
const extinguisher = JSON.parse(
  readFileSync(resolve(TEMPLATES, "extinguisher-quarterly-v1.json"), "utf8"),
) as TemplateVersion;

/** In-memory Firestore: path → document. Writes apply only if `fn` succeeds. */
class FakeStore implements TemplateStore {
  readonly heads = new Map<string, TemplateHead>();
  readonly versions = new Map<string, TemplateVersion & { publishedBy: string }>();
  commits = 0;

  async transaction<T>(orgId: string, templateId: string, fn: Parameters<TemplateStore["transaction"]>[2]) {
    const base = `orgs/${orgId}/templates/${templateId}`;
    const pending: PublishWrite[] = [];
    const result = await fn({
      head: async () => structuredClone(this.heads.get(base) ?? null),
      version: async (v) => {
        const stored = this.versions.get(`${base}/versions/${v}`);
        if (stored === undefined) return null;
        const { publishedBy: _ignored, ...rest } = structuredClone(stored);
        return rest;
      },
      publish: (write) => pending.push(structuredClone(write)),
    });
    for (const { head, version, publishedBy } of pending) {
      const path = `${base}/versions/${version.version}`;
      if (this.versions.has(path)) throw new Error(`ALREADY_EXISTS: ${path}`);
      this.versions.set(path, { ...version, publishedBy });
      this.heads.set(base, head);
    }
    this.commits += 1;
    return result as T;
  }
}

function caller(uid: string, token: Record<string, unknown>) {
  return { uid, token: token as never, rawToken: "raw" };
}

const acmeAdmin = caller("ana", { org_id: "acme", role: "admin" });

function request(auth: ReturnType<typeof caller> | undefined, data: unknown) {
  return auth === undefined ? { data } : { auth, data };
}

function body(template: unknown, baseVersion = 0, templateId = "extinguisher-quarterly") {
  return { templateId, baseVersion, template };
}

function withVersion(version: number, changes: Partial<TemplateVersion> = {}): TemplateVersion {
  return { ...structuredClone(extinguisher), version, ...changes };
}

async function refusal(promise: Promise<unknown>): Promise<HttpsError> {
  const error = await promise.then(
    () => null,
    (e: unknown) => e,
  );
  expect(error).toBeInstanceOf(HttpsError);
  return error as HttpsError;
}

let store: FakeStore;

beforeEach(() => {
  store = new FakeStore();
});

describe("parsePublishRequest", () => {
  it("accepts the three fields", () => {
    expect(parsePublishRequest(body({}, 3))).toEqual(body({}, 3));
  });

  it.each([
    ["not an object", null],
    ["an array", []],
    ["an org from the payload", { ...body({}), orgId: "globex" }],
    ["a bad template ID", body({}, 0, "Extinguisher")],
    ["a negative base version", body({}, -1)],
    ["a fractional base version", body({}, 1.5)],
    ["a base version as text", { ...body({}), baseVersion: "1" }],
    ["a base version at the limit", body({}, 9999)],
  ])("refuses %s", (_label, data) => {
    expect(() => parsePublishRequest(data)).toThrow(HttpsError);
  });
});

describe("canonicalJson", () => {
  it("ignores key order but not array order", () => {
    expect(canonicalJson({ b: 1, a: [2, { d: 1, c: 2 }] })).toBe(canonicalJson({ a: [2, { c: 2, d: 1 }], b: 1 }));
    expect(canonicalJson([1, 2])).not.toBe(canonicalJson([2, 1]));
  });
});

describe("publishTemplateVersion", () => {
  it("publishes version 1 of a new template and the head", async () => {
    const result = await publishTemplateVersion(request(acmeAdmin, body(withVersion(1))), store);
    expect(result).toEqual({ templateId: "extinguisher-quarterly", version: 1 });
    expect(store.heads.get("orgs/acme/templates/extinguisher-quarterly")).toEqual({
      title: extinguisher.title,
      assetType: "fire_extinguisher",
      latestVersion: 1,
    });
    const stored = store.versions.get("orgs/acme/templates/extinguisher-quarterly/versions/1")!;
    expect(stored.publishedBy).toBe("ana");
    expect(stored.rules).toEqual(extinguisher.rules);
  });

  it("publishes the next version and leaves the earlier one as it was", async () => {
    await publishTemplateVersion(request(acmeAdmin, body(withVersion(1))), store);
    const before = structuredClone(store.versions.get("orgs/acme/templates/extinguisher-quarterly/versions/1"));
    const v2 = withVersion(2, { reinspectionDays: { pass: 120, minor: 60, major: 30, critical: 7 } });
    await publishTemplateVersion(request(acmeAdmin, body(v2, 1)), store);
    expect(store.versions.get("orgs/acme/templates/extinguisher-quarterly/versions/1")).toEqual(before);
    expect(store.heads.get("orgs/acme/templates/extinguisher-quarterly")!.latestVersion).toBe(2);
  });

  it("stores the version in the caller's org only", async () => {
    const globexAdmin = caller("omar", { org_id: "globex", role: "admin" });
    await publishTemplateVersion(request(globexAdmin, body(withVersion(1))), store);
    expect([...store.heads.keys()]).toEqual(["orgs/globex/templates/extinguisher-quarterly"]);
  });

  it.each([
    ["signed out", undefined, "unauthenticated"],
    ["a technician", caller("luis", { org_id: "acme", role: "technician" }), "permission-denied"],
    ["a supervisor", caller("priya", { org_id: "acme", role: "supervisor" }), "permission-denied"],
    ["a client viewer", caller("daniel", { org_id: "acme", role: "client_viewer" }), "permission-denied"],
    ["an account without claims", caller("new", {}), "permission-denied"],
    ["an unknown role", caller("x", { org_id: "acme", role: "owner" }), "permission-denied"],
  ])("refuses %s", async (_label, auth, code) => {
    const error = await refusal(publishTemplateVersion(request(auth, body(withVersion(1))), store));
    expect(error.code).toBe(code);
    expect(store.commits).toBe(0);
  });

  it("lists every template problem with the shared issue codes", async () => {
    const broken = withVersion(1, {
      rules: [{ ...extinguisher.rules[0]!, when: { questionId: "nope", operator: "eq", value: false } }],
      reinspectionDays: { pass: 7, minor: 30, major: 30, critical: 7 },
    });
    const error = await refusal(publishTemplateVersion(request(acmeAdmin, body(broken)), store));
    expect(error.code).toBe("invalid-argument");
    expect(error.details).toEqual({
      reason: "invalid_template",
      issues: [
        { code: "days_out_of_order", path: "reinspectionDays" },
        { code: "unknown_question", path: "rules[0].when.questionId" },
      ],
    });
    expect(store.commits).toBe(0);
  });

  it("refuses a body whose templateId differs from the request", async () => {
    const error = await refusal(
      publishTemplateVersion(request(acmeAdmin, body(withVersion(1), 0, "forklift-daily")), store),
    );
    expect(error.details).toMatchObject({ reason: "invalid_template" });
  });

  it("refuses a version number that does not follow the base", async () => {
    const error = await refusal(publishTemplateVersion(request(acmeAdmin, body(withVersion(3), 1)), store));
    expect(error.code).toBe("invalid-argument");
    expect(error.details).toEqual({ reason: "wrong_version", expectedVersion: 2 });
  });

  it("refuses an edit based on an older version", async () => {
    await publishTemplateVersion(request(acmeAdmin, body(withVersion(1))), store);
    await publishTemplateVersion(request(acmeAdmin, body(withVersion(2, { title: "Quarterly check" }), 1)), store);
    // A second editor still working from v1.
    const error = await refusal(
      publishTemplateVersion(request(acmeAdmin, body(withVersion(2, { title: "Other" }), 1)), store),
    );
    expect(error.code).toBe("failed-precondition");
    expect(error.details).toEqual({ reason: "stale_version", latestVersion: 2 });
    expect(store.heads.get("orgs/acme/templates/extinguisher-quarterly")!.title).toBe("Quarterly check");
  });

  it("refuses to recreate a template that already exists", async () => {
    await publishTemplateVersion(request(acmeAdmin, body(withVersion(1))), store);
    const error = await refusal(publishTemplateVersion(request(acmeAdmin, body(withVersion(1, { title: "New" }))), store));
    expect(error.details).toEqual({ reason: "stale_version", latestVersion: 1 });
  });

  it("refuses a version identical to the latest, whatever the key order", async () => {
    await publishTemplateVersion(request(acmeAdmin, body(withVersion(1))), store);
    const reordered = Object.fromEntries(Object.entries(withVersion(2)).reverse());
    const error = await refusal(publishTemplateVersion(request(acmeAdmin, body(reordered, 1)), store));
    expect(error.details).toEqual({ reason: "unchanged", latestVersion: 1 });
    expect(store.versions.size).toBe(1);
  });

  it("never overwrites a stored version, even if the head lags behind", async () => {
    await publishTemplateVersion(request(acmeAdmin, body(withVersion(1))), store);
    store.heads.delete("orgs/acme/templates/extinguisher-quarterly");
    await expect(
      publishTemplateVersion(request(acmeAdmin, body(withVersion(1, { title: "Replaced" }))), store),
    ).rejects.toThrow(/ALREADY_EXISTS/);
    expect(store.versions.get("orgs/acme/templates/extinguisher-quarterly/versions/1")!.title).toBe(extinguisher.title);
  });
});
