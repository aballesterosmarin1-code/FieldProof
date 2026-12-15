import { DEFAULT_DAILY_DRAFT_LIMIT, MAX_DAILY_DRAFT_LIMIT } from "./reports/budget.js";

/**
 * Per-project deploy settings for the functions.
 *
 * The Firebase CLI loads `functions/.env` and `functions/.env.<alias>` both
 * when it analyses the code before a deploy and in the deployed runtime, so
 * the same values decide the trigger and callable options that get deployed.
 * The emulators and tests set none of them and get the defaults.
 *
 * Invalid values throw when `src/index.ts` is loaded, so a typo fails the
 * deploy instead of deploying functions with unintended options.
 */
export interface DeployConfig {
  /**
   * Whether callables reject requests without a valid App Check token
   * (`FIELDPROOF_ENFORCE_APP_CHECK`). Off by default: the apps do not send
   * App Check tokens yet, so staging runs in monitoring mode first.
   */
  enforceAppCheck: boolean;
  /**
   * Bucket whose uploads the photo function processes
   * (`FIELDPROOF_PHOTO_BUCKET`). Unset → the project's default bucket.
   */
  photoBucket: string | undefined;
  /**
   * Service account the functions run as
   * (`FIELDPROOF_FUNCTIONS_SERVICE_ACCOUNT`). Unset → the platform default.
   * Staging uses a dedicated least-privilege account (infra/staging/iam.tf).
   */
  serviceAccount: string | undefined;
  /**
   * Report-draft model calls each org may make per UTC day
   * (`FIELDPROOF_AI_DAILY_DRAFT_LIMIT`, 0–10000). Unset → 200.
   */
  aiDailyDraftLimit: number;
}

export class DeployConfigError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "DeployConfigError";
  }
}

// Cloud Storage bucket names: 3–63 characters per dot-separated name, lower
// case letters, digits, `-`, `_` and `.`, starting and ending with a letter or
// digit. Names with dots (domain buckets) may be up to 222 characters.
const BUCKET_NAME = /^[a-z0-9](?:[a-z0-9._-]{1,220})[a-z0-9]$/;

function parseBoolean(name: string, value: string | undefined): boolean {
  if (value === undefined || value === "") return false;
  if (value === "true") return true;
  if (value === "false") return false;
  throw new DeployConfigError(`${name} must be "true" or "false"`);
}

function parseBucket(name: string, value: string | undefined): string | undefined {
  if (value === undefined || value === "") return undefined;
  const parts = value.split(".");
  const valid =
    BUCKET_NAME.test(value) &&
    !value.startsWith("goog") &&
    !/\.\.|^\d+\.\d+\.\d+\.\d+$/.test(value) &&
    (parts.length > 1 ? value.length <= 222 : value.length <= 63) &&
    parts.every((part) => part.length >= 1 && part.length <= 63);
  if (!valid) throw new DeployConfigError(`${name} is not a valid Cloud Storage bucket name`);
  return value;
}

// User-managed service accounts: `<id>@<project>.iam.gserviceaccount.com`.
const SERVICE_ACCOUNT = /^[a-z][a-z0-9-]{4,28}[a-z0-9]@[a-z][a-z0-9-]{4,28}[a-z0-9]\.iam\.gserviceaccount\.com$/;

function parseServiceAccount(name: string, value: string | undefined): string | undefined {
  if (value === undefined || value === "") return undefined;
  if (!SERVICE_ACCOUNT.test(value)) {
    throw new DeployConfigError(`${name} must be a user-managed service account e-mail`);
  }
  return value;
}

function parseLimit(name: string, value: string | undefined, fallback: number, max: number): number {
  if (value === undefined || value === "") return fallback;
  if (!/^(0|[1-9][0-9]{0,5})$/.test(value) || Number(value) > max) {
    throw new DeployConfigError(`${name} must be a whole number from 0 to ${max}`);
  }
  return Number(value);
}

/** Reads the deploy settings from the environment. */
export function readDeployConfig(env: NodeJS.ProcessEnv = process.env): DeployConfig {
  return {
    enforceAppCheck: parseBoolean("FIELDPROOF_ENFORCE_APP_CHECK", env.FIELDPROOF_ENFORCE_APP_CHECK),
    photoBucket: parseBucket("FIELDPROOF_PHOTO_BUCKET", env.FIELDPROOF_PHOTO_BUCKET),
    serviceAccount: parseServiceAccount(
      "FIELDPROOF_FUNCTIONS_SERVICE_ACCOUNT",
      env.FIELDPROOF_FUNCTIONS_SERVICE_ACCOUNT,
    ),
    aiDailyDraftLimit: parseLimit(
      "FIELDPROOF_AI_DAILY_DRAFT_LIMIT",
      env.FIELDPROOF_AI_DAILY_DRAFT_LIMIT,
      DEFAULT_DAILY_DRAFT_LIMIT,
      MAX_DAILY_DRAFT_LIMIT,
    ),
  };
}
