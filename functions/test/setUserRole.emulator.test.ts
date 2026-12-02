import { deleteApp, initializeApp, type App } from "firebase-admin/app";
import { getAuth, type Auth } from "firebase-admin/auth";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { adminClaimsStore } from "../src/claims/adminStore.js";
import { setUserRole } from "../src/claims/setUserRole.js";

// Runs only against the Auth emulator: `npm run test:auth` from the repo root.
const emulator = process.env.FIREBASE_AUTH_EMULATOR_HOST;

describe.skipIf(!emulator)("setUserRole on the Auth emulator", () => {
  let app: App;
  let auth: Auth;
  const suffix = Date.now().toString(36);
  const ids = { admin: `admin-${suffix}`, tech: `tech-${suffix}`, other: `other-${suffix}` };

  beforeAll(async () => {
    app = initializeApp({ projectId: process.env.GCLOUD_PROJECT ?? "demo-fieldproof" });
    auth = getAuth(app);
    await auth.createUser({ uid: ids.admin });
    await auth.setCustomUserClaims(ids.admin, { org_id: "acme", role: "admin" });
    await auth.createUser({ uid: ids.tech });
    await auth.createUser({ uid: ids.other });
    await auth.setCustomUserClaims(ids.other, { org_id: "globex", role: "technician" });
  });

  afterAll(async () => {
    await auth.deleteUsers(Object.values(ids));
    await deleteApp(app);
  });

  const adminCaller = () => ({ uid: ids.admin, token: { org_id: "acme", role: "admin" } as never, rawToken: "raw" });

  it("writes org and role claims to a real Auth user", async () => {
    const store = adminClaimsStore();
    const result = await setUserRole({ auth: adminCaller(), data: { uid: ids.tech, role: "supervisor" } }, store);

    expect(result.changed).toBe(true);
    expect((await auth.getUser(ids.tech)).customClaims).toEqual({ org_id: "acme", role: "supervisor" });
  });

  it("reports unknown and other-org users as not found", async () => {
    const store = adminClaimsStore();
    for (const uid of [`missing-${suffix}`, ids.other]) {
      await expect(
        setUserRole({ auth: adminCaller(), data: { uid, role: "admin" } }, store),
      ).rejects.toMatchObject({ code: "not-found" });
    }
    expect((await auth.getUser(ids.other)).customClaims).toEqual({ org_id: "globex", role: "technician" });
  });
});
