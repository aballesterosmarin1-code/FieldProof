import { readFileSync } from "node:fs";
import { join } from "node:path";

import { afterEach, describe, expect, it, vi } from "vitest";

import { DeployConfigError, readDeployConfig } from "../src/deployConfig.js";

describe("readDeployConfig", () => {
  it("defaults to no App Check enforcement and the default bucket", () => {
    const defaults = { enforceAppCheck: false, photoBucket: undefined, serviceAccount: undefined, aiDailyDraftLimit: 200 };
    expect(readDeployConfig({})).toEqual(defaults);
    expect(
      readDeployConfig({
        FIELDPROOF_ENFORCE_APP_CHECK: "",
        FIELDPROOF_PHOTO_BUCKET: "",
        FIELDPROOF_FUNCTIONS_SERVICE_ACCOUNT: "",
        FIELDPROOF_AI_DAILY_DRAFT_LIMIT: "",
      }),
    ).toEqual(defaults);
  });

  it("reads the staging values", () => {
    expect(
      readDeployConfig({
        FIELDPROOF_ENFORCE_APP_CHECK: "true",
        FIELDPROOF_PHOTO_BUCKET: "fieldproof-staging-photos",
        FIELDPROOF_FUNCTIONS_SERVICE_ACCOUNT: "fieldproof-functions@fieldproof-staging.iam.gserviceaccount.com",
        FIELDPROOF_AI_DAILY_DRAFT_LIMIT: "50",
      }),
    ).toEqual({
      enforceAppCheck: true,
      photoBucket: "fieldproof-staging-photos",
      serviceAccount: "fieldproof-functions@fieldproof-staging.iam.gserviceaccount.com",
      aiDailyDraftLimit: 50,
    });
    expect(readDeployConfig({ FIELDPROOF_ENFORCE_APP_CHECK: "false" }).enforceAppCheck).toBe(false);
  });

  it.each(["0", "1", "10000"])("accepts AI draft limit %j", (value) => {
    expect(readDeployConfig({ FIELDPROOF_AI_DAILY_DRAFT_LIMIT: value }).aiDailyDraftLimit).toBe(Number(value));
  });

  it.each(["-1", "10001", "1.5", "01", " 5", "1e3", "abc", "9999999"])("refuses AI draft limit %j", (value) => {
    expect(() => readDeployConfig({ FIELDPROOF_AI_DAILY_DRAFT_LIMIT: value })).toThrow(DeployConfigError);
  });

  it.each(["TRUE", "1", "yes", "on", " true"])("refuses %j as a boolean", (value) => {
    expect(() => readDeployConfig({ FIELDPROOF_ENFORCE_APP_CHECK: value })).toThrow(DeployConfigError);
  });

  it.each([
    "ab",
    "Upper-Case",
    "-starts-with-dash",
    "ends-with-dash-",
    "has space",
    "goog-reserved",
    "a..b",
    "192.168.1.1",
    "gs://fieldproof-staging-photos",
    "x".repeat(64),
  ])("refuses bucket name %j", (value) => {
    expect(() => readDeployConfig({ FIELDPROOF_PHOTO_BUCKET: value })).toThrow(DeployConfigError);
  });

  it.each(["abc", "fieldproof-staging-photos", "photos_2026", "x".repeat(63), "photos.example.com"])(
    "accepts bucket name %j",
    (value) => {
      expect(readDeployConfig({ FIELDPROOF_PHOTO_BUCKET: value }).photoBucket).toBe(value);
    },
  );

  it.each([
    "fieldproof-functions",
    "123456789-compute@developer.gserviceaccount.com",
    "fieldproof-functions@fieldproof-staging.iam.gserviceaccount.com.evil.example",
    "Fieldproof-functions@fieldproof-staging.iam.gserviceaccount.com",
  ])("refuses service account %j", (value) => {
    expect(() => readDeployConfig({ FIELDPROOF_FUNCTIONS_SERVICE_ACCOUNT: value })).toThrow(DeployConfigError);
  });
});

describe("deployed function options", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
    vi.resetModules();
  });

  interface Endpoint {
    eventTrigger?: { eventFilters?: Record<string, unknown> };
  }
  const endpointOf = (fn: unknown) => (fn as { __endpoint: Endpoint }).__endpoint;

  it("listens on the configured photo bucket", async () => {
    vi.stubEnv("FIELDPROOF_PHOTO_BUCKET", "fieldproof-staging-photos");
    vi.resetModules();
    const mod = await import("../src/index.js");
    expect(endpointOf(mod.onPhotoUploaded).eventTrigger?.eventFilters?.["bucket"]).toBe(
      "fieldproof-staging-photos",
    );
  });

  it("runs as the configured service account", async () => {
    const account = "fieldproof-functions@fieldproof-staging.iam.gserviceaccount.com";
    vi.stubEnv("FIELDPROOF_FUNCTIONS_SERVICE_ACCOUNT", account);
    vi.resetModules();
    const mod = await import("../src/index.js");
    const endpoint = (mod.submitInspection as unknown as { __endpoint: { serviceAccountEmail?: unknown } }).__endpoint;
    expect(endpoint.serviceAccountEmail).toBe(account);
  });

  it("falls back to the default bucket", async () => {
    vi.stubEnv("FIELDPROOF_PHOTO_BUCKET", "");
    vi.resetModules();
    const mod = await import("../src/index.js");
    expect(endpointOf(mod.onPhotoUploaded).eventTrigger?.eventFilters?.["bucket"]).toBe(
      "demo-fieldproof.appspot.com",
    );
  });

  it("fails to load with an invalid setting, so the deploy stops", async () => {
    vi.stubEnv("FIELDPROOF_ENFORCE_APP_CHECK", "yes");
    vi.resetModules();
    await expect(import("../src/index.js")).rejects.toThrow(/FIELDPROOF_ENFORCE_APP_CHECK/);
  });
});

describe("functions/.env.staging", () => {
  // The values must match what infra/staging creates for the `staging` alias
  // in .firebaserc, or the deployed functions listen on a missing bucket or
  // run as an account that does not exist.
  const read = (path: string) => readFileSync(join(__dirname, path), "utf8");
  const env = Object.fromEntries(
    read("../.env.staging")
      .split("\n")
      .filter((line) => line.trim() !== "" && !line.startsWith("#"))
      .map((line) => line.split("=", 2) as [string, string]),
  );
  const projectId = (JSON.parse(read("../../.firebaserc")) as { projects: Record<string, string> }).projects["staging"];

  it("parses and matches the staging project", () => {
    const config = readDeployConfig(env);
    expect(projectId).toBeDefined();
    expect(config.photoBucket).toBe(`${projectId}-photos`);
    expect(config.serviceAccount).toBe(`fieldproof-functions@${projectId}.iam.gserviceaccount.com`);
  });

  it("caps staging report drafts below the default", () => {
    expect(readDeployConfig(env).aiDailyDraftLimit).toBe(50);
  });

  it("keeps App Check on callables in monitoring mode until the apps send tokens", () => {
    expect(readDeployConfig(env).enforceAppCheck).toBe(false);
  });

  it("matches the Terraform defaults", () => {
    const main = read("../../infra/staging/main.tf");
    const variables = read("../../infra/staging/variables.tf");
    const iam = read("../../infra/staging/iam.tf");
    expect(variables).toMatch(new RegExp(`variable "project_id" \\{[^}]*default\\s*=\\s*"${projectId}"`));
    expect(main).toContain('photo_bucket = "${var.project_id}-photos"');
    expect(iam).toMatch(/account_id\s*=\s*"fieldproof-functions"/);
  });
});
