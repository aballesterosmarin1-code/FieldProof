import { logger, setGlobalOptions } from "firebase-functions/v2";
import { onDocumentCreated } from "firebase-functions/v2/firestore";
import { onCall } from "firebase-functions/v2/https";
import { onObjectFinalized } from "firebase-functions/v2/storage";

import { adminClaimsStore } from "./claims/adminStore.js";
import { setUserRole as setUserRoleHandler, type UserClaimsStore } from "./claims/setUserRole.js";
import { adminFoldStore } from "./fold/adminStore.js";
import { foldInspection, type FoldStore } from "./fold/foldInspection.js";
import { adminConflictStore } from "./conflicts/adminStore.js";
import { resolveConflict as resolveConflictHandler, type ConflictStore } from "./conflicts/resolveConflict.js";
import { readDeployConfig } from "./deployConfig.js";
import { buildHealth } from "./health.js";
import { acceptPhoto, type PhotoStore } from "./photos/acceptPhoto.js";
import { adminPhotoStore } from "./photos/adminStore.js";
import { adminAssignmentStore } from "./inspections/adminStore.js";
import {
  assignInspection as assignInspectionHandler,
  type AssignmentStore,
} from "./inspections/assignInspection.js";
import { adminSubmissionStore } from "./inspections/submissionStore.js";
import {
  submitInspection as submitInspectionHandler,
  type SubmissionStore,
} from "./inspections/submitInspection.js";
import { approveReport as approveReportHandler, type ApprovedReportStore } from "./reports/approveReport.js";
import { adminApprovedReportStore, adminReportDraftStore } from "./reports/adminStore.js";
import { readAiProvider, reportModelFor } from "./reports/model.js";
import { requestReportDraft as requestReportDraftHandler, type ReportDraftStore } from "./reports/requestReportDraft.js";
import { reviewReportDraft as reviewReportDraftHandler } from "./reports/reviewReportDraft.js";
import { adminTemplateStore } from "./templates/adminStore.js";
import {
  publishTemplateVersion as publishTemplateVersionHandler,
  type TemplateStore,
} from "./templates/publishTemplateVersion.js";

// Per-project settings from `functions/.env.<alias>` (see deployConfig.ts).
const config = readDeployConfig();

// Every function runs in one EU region and is capped so a bug or abuse cannot
// scale costs without limit.
setGlobalOptions({
  region: "europe-west1",
  maxInstances: 10,
  ...(config.serviceAccount === undefined ? {} : { serviceAccount: config.serviceAccount }),
});

/**
 * Options of every callable that needs a signed-in user. With App Check
 * enforced, requests from anything but the registered apps are refused
 * before the handler runs.
 */
const callableOptions = { enforceAppCheck: config.enforceAppCheck };

/**
 * Liveness check for clients and CI. Callable with or without signing in and
 * without App Check, so deploy checks can reach it.
 */
export const health = onCall((request) => buildHealth(request));

// Created on first use so loading the module (tests, deploy analysis) never
// initializes the Admin SDK.
let claimsStore: UserClaimsStore | undefined;

/** Admin-only: sets a user's `org_id` and `role` custom claims. */
export const setUserRole = onCall(callableOptions, (request) =>
  setUserRoleHandler(request, (claimsStore ??= adminClaimsStore())),
);

let templateStore: TemplateStore | undefined;

/** Admin-only: validates and publishes the next immutable version of a checklist template. */
export const publishTemplateVersion = onCall(callableOptions, (request) =>
  publishTemplateVersionHandler(request, (templateStore ??= adminTemplateStore())),
);

let assignmentStore: AssignmentStore | undefined;

/** Supervisors and admins: creates an inspection and assigns it to technicians. Idempotent per key. */
export const assignInspection = onCall(callableOptions, (request) =>
  assignInspectionHandler(request, (assignmentStore ??= adminAssignmentStore())),
);

let submissionStore: SubmissionStore | undefined;

/**
 * Assigned technicians: submits an inspection after the server re-folds the
 * log and scores it with accepted photos. Idempotent per revision.
 */
export const submitInspection = onCall(callableOptions, (request) =>
  submitInspectionHandler(request, (submissionStore ??= adminSubmissionStore())),
);

let conflictStore: ConflictStore | undefined;

/**
 * Supervisors and admins: settles an open answer conflict by appending a
 * resolution event, which the fold then applies. Idempotent per conflict.
 */
export const resolveConflict = onCall(callableOptions, (request) =>
  resolveConflictHandler(request, (conflictStore ??= adminConflictStore())),
);

let reportDraftStore: ReportDraftStore | undefined;
// `FIELDPROOF_AI_PROVIDER`: `mock` (default, emulators and CI) or `off`.
const reportModel = reportModelFor(readAiProvider());

/**
 * Supervisors and admins: asks the model for a report draft of a submitted
 * inspection; the draft is stored only when it agrees with the rule
 * results. Idempotent per facts, model and prompt version; each model call
 * counts against the org's daily budget (`FIELDPROOF_AI_DAILY_DRAFT_LIMIT`).
 */
export const requestReportDraft = onCall({ ...callableOptions, timeoutSeconds: 60 }, (request) =>
  requestReportDraftHandler(
    request,
    (reportDraftStore ??= adminReportDraftStore()),
    reportModel,
    undefined,
    undefined,
    config.aiDailyDraftLimit,
  ),
);

/** Supervisors and admins: approves (as drafted or edited) or rejects a report draft, once. */
export const reviewReportDraft = onCall(callableOptions, (request) =>
  reviewReportDraftHandler(request, (reportDraftStore ??= adminReportDraftStore())),
);

let approvedReportStore: ApprovedReportStore | undefined;

/**
 * Supervisors and admins: renders the approved draft as a PDF, stores it
 * with its SHA-256 and locks the inspection as `approved`. Idempotent per
 * inspection.
 */
export const approveReport = onCall({ ...callableOptions, timeoutSeconds: 60 }, (request) =>
  approveReportHandler(request, (approvedReportStore ??= adminApprovedReportStore(config.photoBucket))),
);

let foldStore: FoldStore | undefined;

/**
 * Rebuilds an inspection's state from all of its events whenever one is
 * created. At-least-once delivery is fine: the fold is recomputed from the
 * whole log and writes nothing when the result is unchanged.
 */
export const onEventCreated = onDocumentCreated(
  "orgs/{orgId}/inspections/{inspectionId}/events/{eventId}",
  async (event) => {
    const { orgId, inspectionId, eventId } = event.params;
    const result = await foldInspection((foldStore ??= adminFoldStore()), orgId, inspectionId);
    // IDs and outcome only: event values may contain personal notes.
    const entry = { orgId, inspectionId, eventId, ...result };
    if (result.outcome === "folded" || result.outcome === "unchanged" || result.outcome === "closed") logger.info("fold", entry);
    else logger.warn("fold skipped", entry);
  },
);

let photoStore: PhotoStore | undefined;

/**
 * Processes photos devices upload to `.../uploads/{photoId}`: checks they are
 * real JPEGs within the limits, re-encodes them without any metadata (EXIF,
 * GPS), stores the photo and a thumbnail and records the outcome in
 * `photos/{photoId}`. Redelivered events are skipped.
 */
export const onPhotoUploaded = onObjectFinalized(
  {
    memory: "1GiB",
    timeoutSeconds: 120,
    ...(config.photoBucket === undefined ? {} : { bucket: config.photoBucket }),
  },
  async (event) => {
    const { name, metadata, timeCreated } = event.data;
    const result = await acceptPhoto((photoStore ??= adminPhotoStore(event.data.bucket)), {
      name,
      metadata,
      timeCreated: timeCreated instanceof Date ? timeCreated.toISOString() : timeCreated,
    });
    // IDs and outcome only: never the photo's metadata.
    if (result.outcome === "rejected") logger.warn("photo rejected", result);
    else if (result.outcome !== "ignored") logger.info("photo", result);
  },
);
