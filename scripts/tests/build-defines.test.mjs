// Unit tests for scripts/build-defines.mjs. Run with `npm run test:scripts`.

import assert from "node:assert/strict";
import { describe, it } from "node:test";

import { buildDefines, DefinesError } from "../build-defines.mjs";

const web = {
  FIREBASE_API_KEY: "AIzaSyExampleExampleExampleExample0000",
  FIREBASE_APP_ID: "1:123456789012:web:0123456789abcdef",
  FIREBASE_MESSAGING_SENDER_ID: "123456789012",
  FIREBASE_PROJECT_ID: "fieldproof-staging",
  FIREBASE_STORAGE_BUCKET: "fieldproof-staging-photos",
  FIREBASE_AUTH_DOMAIN: "fieldproof-staging.firebaseapp.com",
};
const android = { ...web, FIREBASE_APP_ID: "1:123456789012:android:fedcba9876543210", FIREBASE_AUTH_DOMAIN: "" };

describe("buildDefines", () => {
  it("writes the project target for the console", () => {
    assert.deepEqual(buildDefines("web", web), { FIELDPROOF_FIREBASE: "project", ...web });
  });

  it("leaves the auth domain out for Android", () => {
    const defines = buildDefines("android", android);
    assert.equal(defines.FIELDPROOF_FIREBASE, "project");
    assert.equal(defines.FIREBASE_APP_ID, android.FIREBASE_APP_ID);
    assert.equal("FIREBASE_AUTH_DOMAIN" in defines, false);
  });

  it("trims values", () => {
    assert.equal(buildDefines("web", { ...web, FIREBASE_PROJECT_ID: " fieldproof-staging\n" }).FIREBASE_PROJECT_ID, "fieldproof-staging");
  });

  const refused = {
    "unknown platform": ["ios", web],
    "missing platform": [undefined, web],
    "missing api key": ["web", { ...web, FIREBASE_API_KEY: "" }],
    "missing bucket": ["web", { ...web, FIREBASE_STORAGE_BUCKET: " " }],
    "web without auth domain": ["web", { ...web, FIREBASE_AUTH_DOMAIN: "" }],
    "demo project": ["web", { ...web, FIREBASE_PROJECT_ID: "demo-fieldproof" }],
    "invalid project id": ["web", { ...web, FIREBASE_PROJECT_ID: "FieldProof" }],
    "web app id for android": ["android", { ...android, FIREBASE_APP_ID: web.FIREBASE_APP_ID }],
    "android app id for web": ["web", { ...web, FIREBASE_APP_ID: android.FIREBASE_APP_ID }],
    "app id of another project": ["web", { ...web, FIREBASE_APP_ID: "1:999999999999:web:0123456789abcdef" }],
    "malformed app id": ["web", { ...web, FIREBASE_APP_ID: "console" }],
  };
  for (const [name, [platform, env]] of Object.entries(refused)) {
    it(`refuses ${name}`, () => {
      assert.throws(() => buildDefines(platform, env), DefinesError);
    });
  }
});
