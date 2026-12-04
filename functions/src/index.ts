import { setGlobalOptions } from "firebase-functions/v2";
import { onCall } from "firebase-functions/v2/https";

import { adminClaimsStore } from "./claims/adminStore.js";
import { setUserRole as setUserRoleHandler, type UserClaimsStore } from "./claims/setUserRole.js";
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
