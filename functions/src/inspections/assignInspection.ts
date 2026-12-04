import { createHash } from "node:crypto";

import { HttpsError, type CallableRequest } from "firebase-functions/v2/https";

import { readClaims } from "../claims/roles.js";
import { TEMPLATE_ID_PATTERN } from "../scoring/template.js";
import { canonicalJson } from "../templates/publishTemplateVersion.js";

/** Payload of the `assignInspection` callable. */
export interface AssignInspectionRequest {
  /**
   * Chosen by the console once per "Assign" form. A retry with the same key
   * and the same content returns the inspection created the first time.
   */
  idempotencyKey: string;
  assetId: string;
  templateId: string;
  /** A published version; the template's latest version when omitted. */
  templateVersion?: number;
  /** UIDs of technicians in the caller's org, 1 to 5. */
  assignees: string[];
  /** Deadline as an ISO 8601 instant with `Z` or an offset. */
  dueAt: string;
}

export interface AssignInspectionResponse {
  inspectionId: string;
  templateVersion: number;
  /** False when this was a retry of an earlier identical call. */
  created: boolean;
}

/** Reasons in `HttpsError.details.reason`, for the console to explain. */
export type AssignRefusal =
  | "asset_not_found"
  | "template_not_found"
  | "template_mismatch"
  | "invalid_assignee"
  | "invalid_due"
  | "idempotency_key_reused";

/** The new inspection document, as stored (timestamps added by the store). */
export interface NewInspection {
  assetId: string;
  siteId: string;
  templateId: string;
  templateVersion: number;
  assignees: string[];
  status: "assigned";
  dueAt: Date;
  revision: 0;
  result: null;
  score: null;
  createdBy: string;
  /** Hash of the request content, to tell a retry from a reused key. */
  requestHash: string;
}

/**
 * Data access for the callable. The Admin SDK implementation reads users from
 * Firebase Auth and runs `transaction` as a Firestore transaction; tests use a
 * fake.
 */
export interface AssignmentStore {
  /** Custom claims of a user, or null if the user does not exist. */
  userClaims(uid: string): Promise<Record<string, unknown> | null>;
  transaction<T>(orgId: string, inspectionId: string, fn: (tx: AssignmentTx) => Promise<T>): Promise<T>;
}

export interface AssignmentTx {
  asset(assetId: string): Promise<{ siteId: string; type: string } | null>;
  latestTemplateVersion(templateId: string): Promise<number | null>;
  /** `assetType` of a published version, or null if it does not exist. */
  templateAssetType(templateId: string, version: number): Promise<string | null>;
  /** `requestHash` and `templateVersion` of the inspection, if it exists. */
  existing(): Promise<{ requestHash: string; templateVersion: number } | null>;
  /** Creates the inspection; fails the transaction if it already exists. */
  create(inspection: NewInspection): void;
}

const REQUEST_KEYS = ["assetId", "assignees", "dueAt", "idempotencyKey", "templateId", "templateVersion"];
const KEY_PATTERN = /^[A-Za-z0-9_-]{16,64}$/;
const DOC_ID_PATTERN = /^[A-Za-z0-9_-]{1,128}$/;
const MAX_ASSIGNEES = 5;
/** Offsets are required so a deadline never depends on the server's zone. */
const INSTANT_PATTERN = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d{1,3})?)?(Z|[+-]\d{2}:\d{2})$/;
const MAX_DUE_DAYS = 366;

function refuse(
  code: "invalid-argument" | "not-found" | "failed-precondition",
  reason: AssignRefusal,
  message: string,
  extra: Record<string, unknown> = {},
) {
  return new HttpsError(code, message, { reason, ...extra });
}

/** Validates the untrusted payload's shape. */
export function parseAssignRequest(data: unknown): AssignInspectionRequest {
  if (typeof data !== "object" || data === null || Array.isArray(data)) {
    throw new HttpsError("invalid-argument", "Expected an object.");
  }
  const record = data as Record<string, unknown>;
  const unknownKeys = Object.keys(record).filter((key) => !REQUEST_KEYS.includes(key));
  if (unknownKeys.length > 0) {
    throw new HttpsError("invalid-argument", `Unexpected field(s): ${unknownKeys.sort().join(", ")}.`);
  }
  const { idempotencyKey, assetId, templateId, templateVersion, assignees, dueAt } = record;
  if (typeof idempotencyKey !== "string" || !KEY_PATTERN.test(idempotencyKey)) {
    throw new HttpsError("invalid-argument", "idempotencyKey must be 16 to 64 letters, digits, - or _.");
  }
  if (typeof assetId !== "string" || !DOC_ID_PATTERN.test(assetId)) {
    throw new HttpsError("invalid-argument", "assetId must be a document ID.");
  }
  if (typeof templateId !== "string" || !TEMPLATE_ID_PATTERN.test(templateId)) {
    throw new HttpsError("invalid-argument", "templateId must be a lowercase slug of 3 to 40 characters.");
  }
  if (
    templateVersion !== undefined &&
    (typeof templateVersion !== "number" || !Number.isInteger(templateVersion) || templateVersion < 1 || templateVersion > 9999)
  ) {
    throw new HttpsError("invalid-argument", "templateVersion must be an integer from 1 to 9999.");
  }
  if (
    !Array.isArray(assignees) ||
    assignees.length < 1 ||
    assignees.length > MAX_ASSIGNEES ||
    assignees.some((uid) => typeof uid !== "string" || !DOC_ID_PATTERN.test(uid)) ||
    new Set(assignees).size !== assignees.length
  ) {
    throw new HttpsError("invalid-argument", `assignees must be 1 to ${MAX_ASSIGNEES} different user IDs.`);
  }
  if (typeof dueAt !== "string" || !INSTANT_PATTERN.test(dueAt) || Number.isNaN(Date.parse(dueAt))) {
    throw refuse("invalid-argument", "invalid_due", "dueAt must be an ISO 8601 instant with Z or an offset.");
  }
  return {
    idempotencyKey,
    assetId,
    templateId,
    ...(templateVersion === undefined ? {} : { templateVersion: templateVersion as number }),
    assignees: assignees as string[],
    dueAt,
  };
}

/** Document ID for a key: the same caller and key always map to the same inspection. */
export function inspectionIdFor(orgId: string, callerUid: string, idempotencyKey: string): string {
  const digest = createHash("sha256").update(`${orgId}\n${callerUid}\n${idempotencyKey}`).digest("hex");
  return `insp_${digest.slice(0, 24)}`;
}

/**
 * Creates an inspection of one asset with a published template version and
 * assigns it to technicians of the caller's org.
 *
 * Supervisors and admins only; the org always comes from the caller's
 * token. Every assignee must currently hold the technician role in that org
 * (other-org users and unknown UIDs get the same answer). The template must
 * be published and made for the asset's type. Inspections keep the version
 * they were assigned with, so later template edits never change them.
 *
 * Idempotent: the document ID is derived from the caller and the key, and
 * the check-and-create runs in one transaction, so a retried call returns
 * the first inspection instead of creating a second one.
 */
export async function assignInspection(
  request: Pick<CallableRequest<unknown>, "auth" | "data">,
  store: AssignmentStore,
  now: () => Date = () => new Date(),
): Promise<AssignInspectionResponse> {
  if (request.auth == null) {
    throw new HttpsError("unauthenticated", "Sign in to assign inspections.");
  }
  const caller = readClaims(request.auth.token as Record<string, unknown>);
  if (caller === null || (caller.role !== "supervisor" && caller.role !== "admin")) {
    throw new HttpsError("permission-denied", "Only supervisors and admins can assign inspections.");
  }
  const orgId = caller.org_id;
  const input = parseAssignRequest(request.data);

  const due = new Date(input.dueAt);
  const current = now().getTime();
  if (due.getTime() <= current || due.getTime() > current + MAX_DUE_DAYS * 86_400_000) {
    throw refuse("invalid-argument", "invalid_due", `The due date must be in the next ${MAX_DUE_DAYS} days.`);
  }

  const assignees = [...input.assignees].sort();
  const notTechnicians: string[] = [];
  for (const uid of assignees) {
    const claims = readClaims(await store.userClaims(uid));
    if (claims === null || claims.org_id !== orgId || claims.role !== "technician") notTechnicians.push(uid);
  }
  if (notTechnicians.length > 0) {
    throw refuse("invalid-argument", "invalid_assignee", "Assign technicians of your organization only.", {
      uids: notTechnicians,
    });
  }

  const requestHash = createHash("sha256")
    .update(
      canonicalJson({
        assetId: input.assetId,
        assignees,
        dueAt: due.getTime(),
        templateId: input.templateId,
        templateVersion: input.templateVersion ?? null,
      }),
    )
    .digest("hex");
  const inspectionId = inspectionIdFor(orgId, request.auth.uid, input.idempotencyKey);

  return store.transaction(orgId, inspectionId, async (tx) => {
    const existing = await tx.existing();
    if (existing !== null) {
      if (existing.requestHash !== requestHash) {
        throw refuse(
          "failed-precondition",
          "idempotency_key_reused",
          "This idempotency key was already used for a different assignment.",
        );
      }
      return { inspectionId, templateVersion: existing.templateVersion, created: false };
    }

    const asset = await tx.asset(input.assetId);
    if (asset === null) throw refuse("not-found", "asset_not_found", "No such asset in your organization.");

    const version = input.templateVersion ?? (await tx.latestTemplateVersion(input.templateId));
    const assetType = version === null ? null : await tx.templateAssetType(input.templateId, version);
    if (version === null || assetType === null) {
      throw refuse("not-found", "template_not_found", "No such published template version.");
    }
    if (assetType !== asset.type) {
      throw refuse("failed-precondition", "template_mismatch", `This template is for ${assetType}, not ${asset.type}.`, {
        assetType: asset.type,
        templateAssetType: assetType,
      });
    }

    tx.create({
      assetId: input.assetId,
      siteId: asset.siteId,
      templateId: input.templateId,
      templateVersion: version,
      assignees,
      status: "assigned",
      dueAt: due,
      revision: 0,
      result: null,
      score: null,
      createdBy: request.auth!.uid,
      requestHash,
    });
    return { inspectionId, templateVersion: version, created: true };
  });
}
