// Unit tests for the pure parts of scripts/demo.mjs. Run with `npm run test:scripts`.
// The emulator run itself is the CI step `npm run smoke:demo`.

import assert from "node:assert/strict";
import { describe, it } from "node:test";

import { checkDemoProject, demoAsset, dueAtFrom, emulatorOrigin, inspectionIdFor } from "../demo.mjs";

describe("emulatorOrigin", () => {
  it("uses the env var, else the default", () => {
    assert.equal(emulatorOrigin("X_HOST", "127.0.0.1:8080", {}), "http://127.0.0.1:8080");
    assert.equal(emulatorOrigin("X_HOST", "127.0.0.1:8080", { X_HOST: "localhost:9000" }), "http://localhost:9000");
    assert.equal(emulatorOrigin("X_HOST", "127.0.0.1:8080", { X_HOST: "[::1]:9000" }), "http://[::1]:9000");
  });

  it("refuses hosts that are not loopback", () => {
    for (const host of ["10.0.0.1:8080", "firestore.googleapis.com", "127.0.0.1.example.com:80", "0.0.0.0:8080"]) {
      assert.throws(() => emulatorOrigin("X_HOST", "127.0.0.1:8080", { X_HOST: host }), /not a loopback/);
    }
  });
});

describe("checkDemoProject", () => {
  it("accepts demo- projects only", () => {
    assert.equal(checkDemoProject("demo-fieldproof"), "demo-fieldproof");
    assert.throws(() => checkDemoProject("fieldproof-staging"), /demo- project/);
    assert.throws(() => checkDemoProject("my-demo-fieldproof"), /demo- project/);
  });
});

describe("dueAtFrom", () => {
  it("is midnight UTC seven days later, the same all day", () => {
    assert.equal(dueAtFrom(new Date("2026-12-15T00:00:00Z")), "2026-12-22T00:00:00Z");
    assert.equal(dueAtFrom(new Date("2026-12-15T23:59:59.999Z")), "2026-12-22T00:00:00Z");
    assert.equal(dueAtFrom(new Date("2026-12-28T12:00:00Z")), "2027-01-04T00:00:00Z");
  });

  it("matches the callable's instant pattern", () => {
    assert.match(dueAtFrom(new Date("2028-02-25T08:00:00Z"), 4), /^2028-02-29T00:00:00Z$/);
  });
});

describe("inspectionIdFor", () => {
  it("derives the same ID as assignInspection in functions/", () => {
    // Value computed with functions/src/inspections/assignInspection.ts.
    assert.equal(inspectionIdFor("acme", "uid-priya", "demo-quarterly-building-c-v1"), "insp_54e0cf5531d3bd37a24b9ca9");
  });
});

describe("demoAsset", () => {
  it("is a fire extinguisher in Harbor Building C, the same every time", () => {
    assert.deepEqual(demoAsset(), demoAsset());
    assert.match(demoAsset().id, /^acme-asset-\d{4}$/);
    assert.match(demoAsset().serial, /^FE-/);
  });

  it("refuses a seed without one", () => {
    assert.throws(() => demoAsset({ assets: [] }), /no fire extinguisher/);
  });
});
