// The synthetic seed must be something the real system could have produced:
// admins can create every site and asset through the rules, and once loaded
// each org's staff see exactly their own org's data.

import { assertFails, assertSucceeds, type RulesTestEnvironment } from "@firebase/rules-unit-testing";
import { Timestamp, collection, doc, getDoc, getDocs, setDoc, updateDoc } from "firebase/firestore";
import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import { buildSeed, qrTokenFor, seedDigest } from "../../fixtures/seed/synthetic-orgs.mjs";
import { claims, otherOrgClaims, startRulesEnv } from "./env.js";

const seed = buildSeed();
const inOrg = <T extends { path: string }>(docs: T[], org: string) =>
  docs.filter((d) => d.path.startsWith(`orgs/${org}/`));

let env: RulesTestEnvironment;

beforeAll(async () => {
  env = await startRulesEnv();
});

afterAll(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
});

async function loadOrgs(): Promise<void> {
  await env.withSecurityRulesDisabled(async (ctx) => {
    for (const { path, data } of seed.orgs) await setDoc(doc(ctx.firestore(), path), data);
  });
}

async function loadAll(): Promise<void> {
  await env.withSecurityRulesDisabled(async (ctx) => {
    for (const { path, data } of [...seed.orgs, ...seed.sites, ...seed.assets]) {
      const stored: Record<string, unknown> = { ...data };
      if (typeof stored["lastInspectionAt"] === "string") {
        stored["lastInspectionAt"] = Timestamp.fromDate(new Date(stored["lastInspectionAt"] as string));
      }
      await setDoc(doc(ctx.firestore(), path), stored);
    }
  });
}

describe("synthetic seed data", () => {
  it("has the reference dataset size: 2 orgs, 6 sites, 300 assets", () => {
    expect(seed.orgs).toHaveLength(2);
    expect(seed.sites).toHaveLength(6);
    expect(seed.assets).toHaveLength(300);
    expect(inOrg(seed.assets, "acme")).toHaveLength(200);
    expect(inOrg(seed.assets, "globex")).toHaveLength(100);
  });

  it("is deterministic", () => {
    expect(seedDigest(buildSeed())).toBe(seedDigest(seed));
    expect(qrTokenFor("acme", "acme-asset-0001")).toBe(seed.assets[0]!.data.qrToken);
  });

  it("puts every asset on a site of its own org, with a unique QR token that is not its serial", () => {
    const tokens = new Set<string>();
    for (const asset of seed.assets) {
      const org = asset.path.split("/")[1]!;
      expect(seed.sites.map((s) => s.path)).toContain(`orgs/${org}/sites/${asset.data.siteId}`);
      expect(asset.data.qrToken).not.toBe(asset.data.serial);
      tokens.add(asset.data.qrToken);
    }
    expect(tokens.size).toBe(seed.assets.length);
  });

  it("has assets that were never inspected as well as inspection history", () => {
    const inspected = seed.assets.filter((a) => "lastInspectionAt" in a.data).length;
    expect(inspected).toBeGreaterThan(200);
    expect(inspected).toBeLessThan(300);
  });
});

describe("seed through the rules", () => {
  it.each([
    ["acme", claims.admin],
    ["globex", otherOrgClaims.admin],
  ] as const)(
    "an admin of %s can create every seeded site and asset; only functions set lastInspectionAt",
    async (org, adminClaims) => {
      await loadOrgs();
      const db = env.authenticatedContext(`${org}-admin`, adminClaims).firestore();
      for (const { path, data } of inOrg(seed.sites, org)) {
        await assertSucceeds(setDoc(doc(db, path), data));
      }
      for (const { path, data } of inOrg(seed.assets, org)) {
        const { lastInspectionAt, ...clientFields } = data;
        await assertSucceeds(setDoc(doc(db, path), clientFields));
        if (lastInspectionAt !== undefined) {
          await assertFails(updateDoc(doc(db, path), { lastInspectionAt: Timestamp.fromDate(new Date(lastInspectionAt)) }));
        }
      }
    },
    60_000,
  );
});

describe("seeded orgs are isolated", () => {
  beforeEach(loadAll, 60_000);

  it.each([
    ["acme", claims.technician, 4, 200],
    ["globex", otherOrgClaims.technician, 2, 100],
  ] as const)("a %s technician lists their own %i sites and %i assets", async (org, techClaims, sites, assets) => {
    const db = env.authenticatedContext(`${org}-tech`, techClaims).firestore();
    expect((await assertSucceeds(getDocs(collection(db, `orgs/${org}/sites`)))).size).toBe(sites);
    expect((await assertSucceeds(getDocs(collection(db, `orgs/${org}/assets`)))).size).toBe(assets);
  });

  it("a technician cannot read any of the other org's seeded sites or assets", async () => {
    const db = env.authenticatedContext("acme-tech", claims.technician).firestore();
    await assertFails(getDocs(collection(db, "orgs/globex/sites")));
    await assertFails(getDocs(collection(db, "orgs/globex/assets")));
    for (const { path } of [...inOrg(seed.sites, "globex"), ...inOrg(seed.assets, "globex").slice(0, 10)]) {
      await assertFails(getDoc(doc(db, path)));
    }
  });

  it("the client viewer of Harbor Properties sees no sites or assets yet", async () => {
    const db = env.authenticatedContext("daniel", claims.clientViewer).firestore();
    await assertFails(getDocs(collection(db, "orgs/acme/sites")));
    await assertFails(getDoc(doc(db, "orgs/acme/sites/harbor-building-a")));
    await assertFails(getDocs(collection(db, "orgs/acme/assets")));
  });
});
