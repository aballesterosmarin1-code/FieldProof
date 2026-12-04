import { HttpsError, type CallableRequest } from "firebase-functions/v2/https";

import { readClaims } from "../claims/roles.js";
import { TEMPLATE_ID_PATTERN, validateTemplate, type TemplateIssue, type TemplateVersion } from "../scoring/template.js";

/** Payload of the `publishTemplateVersion` callable. */
export interface PublishTemplateRequest {
  /** Template to publish a new version of; created by its first version. */
  templateId: string;
  /**
   * The latest published version the editor started from (0 for a new
   * template). If someone published in the meantime the call is refused, so
   * a version is never based on a draft of an older one by accident.
   */
  baseVersion: number;
  /** The full version, `version` = `baseVersion + 1`. Validated here. */
  template: unknown;
}

export interface PublishTemplateResponse {
  templateId: string;
  version: number;
}

/** Summary document `orgs/{o}/templates/{t}`, written only by this callable. */
export interface TemplateHead {
  title: string;
  assetType: string;
  latestVersion: number;
}

/** What a publish writes, in one transaction. */
export interface PublishWrite {
  head: TemplateHead;
  version: TemplateVersion;
  publishedBy: string;
}

/**
 * Transactional access to one template. The Admin SDK implementation runs
 * `fn` inside a Firestore transaction (retried on contention); tests use an
 * in-memory fake.
 */
export interface TemplateStore {
  transaction<T>(orgId: string, templateId: string, fn: (tx: TemplateTx) => Promise<T>): Promise<T>;
}

export interface TemplateTx {
  /** The head document, or null for a template with no published version. */
  head(): Promise<TemplateHead | null>;
  /** A published version without its server fields, or null. */
  version(version: number): Promise<TemplateVersion | null>;
  /**
   * Creates the version document (with `publishedAt` = server time) and sets
   * the head. Creating a version that already exists fails the transaction:
   * published versions are never overwritten.
   */
  publish(write: PublishWrite): void;
}

/** Reasons in `HttpsError.details.reason`, for the console to explain. */
export type PublishRefusal = "invalid_template" | "wrong_version" | "stale_version" | "unchanged";

const REQUEST_KEYS = ["baseVersion", "template", "templateId"];

function refuse(code: "invalid-argument" | "failed-precondition", reason: PublishRefusal, message: string, extra = {}) {
  return new HttpsError(code, message, { reason, ...extra });
}

/** Validates the untrusted envelope; the template itself is checked later. */
export function parsePublishRequest(data: unknown): PublishTemplateRequest {
  if (typeof data !== "object" || data === null || Array.isArray(data)) {
    throw new HttpsError("invalid-argument", "Expected an object with templateId, baseVersion and template.");
  }
  const record = data as Record<string, unknown>;
  const unknownKeys = Object.keys(record).filter((key) => !REQUEST_KEYS.includes(key));
  if (unknownKeys.length > 0) {
    throw new HttpsError("invalid-argument", `Unexpected field(s): ${unknownKeys.sort().join(", ")}.`);
  }
  const { templateId, baseVersion, template } = record;
  if (typeof templateId !== "string" || !TEMPLATE_ID_PATTERN.test(templateId)) {
    throw new HttpsError("invalid-argument", "templateId must be a lowercase slug of 3 to 40 characters.");
  }
  if (typeof baseVersion !== "number" || !Number.isInteger(baseVersion) || baseVersion < 0 || baseVersion >= 9999) {
    throw new HttpsError("invalid-argument", "baseVersion must be an integer from 0 to 9998.");
  }
  return { templateId, baseVersion, template };
}

/** JSON with object keys sorted, so equal content gives equal text. */
export function canonicalJson(value: unknown): string {
  if (Array.isArray(value)) return `[${value.map(canonicalJson).join(",")}]`;
  if (typeof value === "object" && value !== null) {
    const record = value as Record<string, unknown>;
    return `{${Object.keys(record)
      .sort()
      .map((key) => `${JSON.stringify(key)}:${canonicalJson(record[key])}`)
      .join(",")}}`;
  }
  return JSON.stringify(value);
}

/** Content of a version apart from its number. */
function content(version: TemplateVersion): string {
  const { version: _ignored, ...rest } = version;
  return canonicalJson(rest);
}

/**
 * Publishes the next version of a checklist template in the caller's org.
 *
 * Only admins may publish; the org always comes from the caller's token.
 * The template is validated with the authoritative TypeScript validator, so
 * a modified console cannot store a version the scoring engine would
 * reject. Versions are numbered 1, 2, 3… without gaps, and a published
 * version is never changed: editing means publishing the next number.
 * Inspections keep pointing at the version they were assigned with.
 */
export async function publishTemplateVersion(
  request: Pick<CallableRequest<unknown>, "auth" | "data">,
  store: TemplateStore,
): Promise<PublishTemplateResponse> {
  if (request.auth == null) {
    throw new HttpsError("unauthenticated", "Sign in to publish templates.");
  }
  const caller = readClaims(request.auth.token as Record<string, unknown>);
  if (caller === null || caller.role !== "admin") {
    throw new HttpsError("permission-denied", "Only org admins can publish templates.");
  }

  const { templateId, baseVersion, template } = parsePublishRequest(request.data);
  const issues: TemplateIssue[] = validateTemplate(template);
  if (issues.length > 0) {
    throw refuse("invalid-argument", "invalid_template", "The template has problems.", { issues });
  }
  // Validated: only known fields, so a JSON round trip is a clean copy.
  const version = JSON.parse(JSON.stringify(template)) as TemplateVersion;
  if (version.templateId !== templateId) {
    throw refuse("invalid-argument", "invalid_template", "template.templateId must equal templateId.", {
      issues: [{ code: "invalid_id", path: "templateId" }],
    });
  }
  if (version.version !== baseVersion + 1) {
    throw refuse("invalid-argument", "wrong_version", `A version based on v${baseVersion} must be v${baseVersion + 1}.`, {
      expectedVersion: baseVersion + 1,
    });
  }

  return store.transaction(caller.org_id, templateId, async (tx) => {
    const head = await tx.head();
    const latest = head?.latestVersion ?? 0;
    if (latest !== baseVersion) {
      throw refuse("failed-precondition", "stale_version", `v${latest} was published after this edit started.`, {
        latestVersion: latest,
      });
    }
    if (latest > 0) {
      const previous = await tx.version(latest);
      if (previous !== null && content(previous) === content(version)) {
        throw refuse("failed-precondition", "unchanged", `Nothing changed since v${latest}.`, { latestVersion: latest });
      }
    }
    tx.publish({
      head: { title: version.title, assetType: version.assetType, latestVersion: version.version },
      version,
      publishedBy: request.auth!.uid,
    });
    return { templateId, version: version.version };
  });
}
