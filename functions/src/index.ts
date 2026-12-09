import { logger, setGlobalOptions } from "firebase-functions/v2";
import { onDocumentCreated } from "firebase-functions/v2/firestore";
import { onCall } from "firebase-functions/v2/https";

import { adminClaimsStore } from "./claims/adminStore.js";
import { setUserRole as setUserRoleHandler, type UserClaimsStore } from "./claims/setUserRole.js";
import { adminFoldStore } from "./fold/adminStore.js";
import { foldInspection, type FoldStore } from "./fold/foldInspection.js";
import { adminConflictStore } from "./conflicts/adminStore.js";
import { resolveConflict as resolveConflictHandler, type ConflictStore } from "./conflicts/resolveConflict.js";
import { buildHealth } from "./health.js";
import { adminAssignmentStore } from "./inspections/adminStore.js";
import {
  assignInspection as assignInspectionHandler,
  type AssignmentStore,
} from "./inspections/assignInspection.js";
import { adminTemplateStore } from "./templates/adminStore.js";
import {
  publishTemplateVersion as publishTemplateVersionHandler,
  type TemplateStore,
} from "./templates/publishTemplateVersion.js";

// Every function runs in one EU region and is capped so a bug or abuse cannot
// scale costs without limit.
setGlobalOptions({ region: "europe-west1", maxInstances: 10 });

/** Liveness check for clients and CI. Callable with or without signing in. */
export const health = onCall((request) => buildHealth(request));

// Created on first use so loading the module (tests, deploy analysis) never
// initializes the Admin SDK.
let claimsStore: UserClaimsStore | undefined;

/** Admin-only: sets a user's `org_id` and `role` custom claims. */
export const setUserRole = onCall((request) =>
  setUserRoleHandler(request, (claimsStore ??= adminClaimsStore())),
);

let templateStore: TemplateStore | undefined;

/** Admin-only: validates and publishes the next immutable version of a checklist template. */
export const publishTemplateVersion = onCall((request) =>
  publishTemplateVersionHandler(request, (templateStore ??= adminTemplateStore())),
);

let assignmentStore: AssignmentStore | undefined;

/** Supervisors and admins: creates an inspection and assigns it to technicians. Idempotent per key. */
export const assignInspection = onCall((request) =>
  assignInspectionHandler(request, (assignmentStore ??= adminAssignmentStore())),
);

let conflictStore: ConflictStore | undefined;

/**
 * Supervisors and admins: settles an open answer conflict by appending a
 * resolution event, which the fold then applies. Idempotent per conflict.
 */
export const resolveConflict = onCall((request) =>
  resolveConflictHandler(request, (conflictStore ??= adminConflictStore())),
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
    if (result.outcome === "folded" || result.outcome === "unchanged") logger.info("fold", entry);
    else logger.warn("fold skipped", entry);
  },
);
