import { assertFails, assertSucceeds, type RulesTestEnvironment } from "@firebase/rules-unit-testing";
import {
  collection,
  deleteDoc,
  doc,
  getDoc,
  getDocs,
  setDoc,
  updateDoc,
  type Firestore,
} from "firebase/firestore";
import { afterAll, beforeAll, beforeEach, describe, it } from "vitest";

import { claims, otherOrgClaims, startRulesEnv } from "./env.js";

let env: RulesTestEnvironment;

const QR_TOKEN = "Xq3vR7mB2kLw9NpT4sYz8c";

const seed: Record<string, Record<string, unknown>> = {
  "orgs/acme": { name: "Acme Facilities", timezone: "Europe/Madrid" },
  "orgs/acme/sites/site-1": { name: "North depot", areaLabel: "Zone A", clientId: "client-1" },
  "orgs/acme/assets/asset-1": {
    siteId: "site-1",
    type: "fire_extinguisher",
    serial: "FX-1001",
    qrToken: QR_TOKEN,
    lastInspectionAt: "2026-11-30T10:00:00Z",
  },
  "orgs/globex": { name: "Globex Hosting", timezone: "America/Bogota" },
  "orgs/globex/sites/site-9": { name: "Data hall 2" },
  "orgs/globex/assets/asset-9": {
    siteId: "site-9",
    type: "generator",
    serial: "GN-9",
    qrToken: "Pz7cK2wQ9mVb4nRt6yHs1d",
  },
};

beforeAll(async () => {
  env = await startRulesEnv();
});

afterAll(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    for (const [path, data] of Object.entries(seed)) {
      await setDoc(doc(ctx.firestore(), path), data);
    }
  });
});

type ClaimSet = Record<string, unknown>;
const as = (uid: string, tokenClaims: ClaimSet): Firestore =>
  env.authenticatedContext(uid, tokenClaims).firestore();

const newSite = { name: "South yard", areaLabel: "Gate 3" };
const newAsset = { siteId: "site-1", type: "hvac_unit", serial: "HV-77", qrToken: "Mn4bV8cX2zLk6jHg9fDs3a" };

describe("orgs", () => {
  it.each(Object.entries(claims))("%s reads their own org", async (_role, c) => {
    await assertSucceeds(getDoc(doc(as("u", c), "orgs/acme")));
  });

  it.each(Object.entries(otherOrgClaims))("%s of another org cannot read it", async (_role, c) => {
    await assertFails(getDoc(doc(as("u", c), "orgs/acme")));
  });

  it("nobody can list orgs, which would reveal other tenants", async () => {
    await assertFails(getDocs(collection(as("a", claims.admin), "orgs")));
  });

  it("admins can rename the org and change its timezone", async () => {
    await assertSucceeds(
      updateDoc(doc(as("a", claims.admin), "orgs/acme"), { name: "Acme FM", timezone: "America/Bogota" }),
    );
  });

  it("admins cannot add other fields or set an invalid timezone", async () => {
    const db = as("a", claims.admin);
    await assertFails(updateDoc(doc(db, "orgs/acme"), { plan: "enterprise" }));
    await assertFails(updateDoc(doc(db, "orgs/acme"), { timezone: "not a zone" }));
    await assertFails(updateDoc(doc(db, "orgs/acme"), { name: "" }));
  });

  it.each([
    ["technician", claims.technician],
    ["supervisor", claims.supervisor],
    ["client viewer", claims.clientViewer],
    ["admin of another org", otherOrgClaims.admin],
  ])("%s cannot update the org", async (_name, c) => {
    await assertFails(updateDoc(doc(as("u", c), "orgs/acme"), { name: "Taken over" }));
  });

  it("clients can neither create nor delete orgs, not even admins", async () => {
    const db = as("a", claims.admin);
    await assertFails(setDoc(doc(db, "orgs/acme-2"), { name: "New", timezone: "UTC" }));
    await assertFails(deleteDoc(doc(db, "orgs/acme")));
  });
});

describe("sites and assets: reads", () => {
  const staff = [
    ["technician", claims.technician],
    ["supervisor", claims.supervisor],
    ["admin", claims.admin],
  ] as const;

  it.each(staff)("%s reads and lists sites and assets in their org", async (_name, c) => {
    const db = as("u", c);
    await assertSucceeds(getDoc(doc(db, "orgs/acme/sites/site-1")));
    await assertSucceeds(getDoc(doc(db, "orgs/acme/assets/asset-1")));
    await assertSucceeds(getDocs(collection(db, "orgs/acme/sites")));
    await assertSucceeds(getDocs(collection(db, "orgs/acme/assets")));
  });

  it.each(staff)("%s cannot read or list another org's sites and assets", async (_name, c) => {
    const db = as("u", c);
    await assertFails(getDoc(doc(db, "orgs/globex/sites/site-9")));
    await assertFails(getDoc(doc(db, "orgs/globex/assets/asset-9")));
    await assertFails(getDocs(collection(db, "orgs/globex/sites")));
    await assertFails(getDocs(collection(db, "orgs/globex/assets")));
  });

  it("client viewers get no site or asset access yet", async () => {
    const db = as("c", claims.clientViewer);
    await assertFails(getDoc(doc(db, "orgs/acme/sites/site-1")));
    await assertFails(getDocs(collection(db, "orgs/acme/assets")));
  });

  it("anonymous users and users without claims are denied", async () => {
    for (const db of [env.unauthenticatedContext().firestore(), env.authenticatedContext("new-user").firestore()]) {
      await assertFails(getDoc(doc(db, "orgs/acme")));
      await assertFails(getDoc(doc(db, "orgs/acme/sites/site-1")));
      await assertFails(getDocs(collection(db, "orgs/acme/assets")));
    }
  });
});

describe("sites and assets: writes", () => {
  it("admins create, update and delete sites", async () => {
    const db = as("a", claims.admin);
    await assertSucceeds(setDoc(doc(db, "orgs/acme/sites/site-2"), newSite));
    await assertSucceeds(updateDoc(doc(db, "orgs/acme/sites/site-2"), { areaLabel: "Gate 4" }));
    await assertSucceeds(deleteDoc(doc(db, "orgs/acme/sites/site-2")));
  });

  it("sites cannot store coordinates or unknown fields", async () => {
    const db = as("a", claims.admin);
    await assertFails(setDoc(doc(db, "orgs/acme/sites/site-2"), { ...newSite, lat: 40.4168, lng: -3.7038 }));
    await assertFails(setDoc(doc(db, "orgs/acme/sites/site-2"), { areaLabel: "No name" }));
    await assertFails(updateDoc(doc(db, "orgs/acme/sites/site-1"), { location: "40.4168,-3.7038" }));
  });

  it("admins create assets on an existing site of their org", async () => {
    await assertSucceeds(setDoc(doc(as("a", claims.admin), "orgs/acme/assets/asset-2"), newAsset));
  });

  it("assets must point at a site in the same org", async () => {
    const db = as("a", claims.admin);
    await assertFails(setDoc(doc(db, "orgs/acme/assets/asset-2"), { ...newAsset, siteId: "missing" }));
    await assertFails(setDoc(doc(db, "orgs/acme/assets/asset-2"), { ...newAsset, siteId: "site-9" }));
  });

  it("the QR token is random-looking and never the serial number", async () => {
    const db = as("a", claims.admin);
    await assertFails(setDoc(doc(db, "orgs/acme/assets/asset-2"), { ...newAsset, qrToken: "short" }));
    const serial = "SERIAL-0000000000000000000";
    await assertFails(setDoc(doc(db, "orgs/acme/assets/asset-2"), { ...newAsset, serial, qrToken: serial }));
  });

  it("lastInspectionAt is written by functions only", async () => {
    const db = as("a", claims.admin);
    await assertFails(
      setDoc(doc(db, "orgs/acme/assets/asset-2"), { ...newAsset, lastInspectionAt: "2026-12-01T00:00:00Z" }),
    );
    await assertFails(updateDoc(doc(db, "orgs/acme/assets/asset-1"), { lastInspectionAt: "2026-12-02T00:00:00Z" }));
    await assertSucceeds(updateDoc(doc(db, "orgs/acme/assets/asset-1"), { type: "co2_extinguisher" }));
  });

  it.each([
    ["technician", claims.technician],
    ["supervisor", claims.supervisor],
    ["client viewer", claims.clientViewer],
  ])("%s cannot write sites or assets", async (_name, c) => {
    const db = as("u", c);
    await assertFails(setDoc(doc(db, "orgs/acme/sites/site-2"), newSite));
    await assertFails(updateDoc(doc(db, "orgs/acme/sites/site-1"), { name: "Renamed" }));
    await assertFails(deleteDoc(doc(db, "orgs/acme/sites/site-1")));
    await assertFails(setDoc(doc(db, "orgs/acme/assets/asset-2"), newAsset));
    await assertFails(updateDoc(doc(db, "orgs/acme/assets/asset-1"), { serial: "FX-9999" }));
    await assertFails(deleteDoc(doc(db, "orgs/acme/assets/asset-1")));
  });

  it("an admin of another org cannot write here", async () => {
    const db = as("g", otherOrgClaims.admin);
    await assertFails(setDoc(doc(db, "orgs/acme/sites/site-2"), newSite));
    await assertFails(updateDoc(doc(db, "orgs/acme/assets/asset-1"), { serial: "FX-9999" }));
    await assertFails(deleteDoc(doc(db, "orgs/acme/sites/site-1")));
  });
});

describe("role escalation and claim refresh", () => {
  it.each([
    ["unknown role", { org_id: "acme", role: "owner" }],
    ["role without org", { role: "admin" }],
    ["org without role", { org_id: "acme" }],
    ["role with wrong case", { org_id: "acme", role: "Admin" }],
    ["org id as a list", { org_id: ["acme"], role: "admin" }],
  ])("a token with %s gets nothing", async (_name, c) => {
    const db = as("u", c as ClaimSet);
    await assertFails(getDoc(doc(db, "orgs/acme")));
    await assertFails(getDoc(doc(db, "orgs/acme/sites/site-1")));
    await assertFails(setDoc(doc(db, "orgs/acme/sites/site-2"), newSite));
  });

  it("documents a client writes never grant a role", async () => {
    const db = as("tech-1", claims.technician);
    await assertFails(setDoc(doc(db, "users/tech-1"), { role: "admin", org_id: "acme" }));
    await assertFails(setDoc(doc(db, "orgs/acme/members/tech-1"), { role: "admin" }));
    await assertFails(updateDoc(doc(db, "orgs/acme"), { admins: ["tech-1"] }));
  });

  it("access follows the claims in the current token for the same user", async () => {
    const path = "orgs/acme/sites/site-2";
    // Before an admin assigns a role: nothing.
    await assertFails(getDoc(doc(as("pat", {}), "orgs/acme")));
    // Token refreshed after being made a technician: read, no write.
    await assertSucceeds(getDoc(doc(as("pat", claims.technician), "orgs/acme/sites/site-1")));
    await assertFails(setDoc(doc(as("pat", claims.technician), path), newSite));
    // Promoted to admin and refreshed again: writes succeed.
    await assertSucceeds(setDoc(doc(as("pat", claims.admin), path), newSite));
    // Moved to another org: the old org is closed at once.
    await assertFails(getDoc(doc(as("pat", otherOrgClaims.admin), path)));
    await assertFails(updateDoc(doc(as("pat", otherOrgClaims.admin), path), { name: "Still mine?" }));
  });
});
