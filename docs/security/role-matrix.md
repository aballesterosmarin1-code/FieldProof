# Role matrix

Who can do what in FieldProof today (week 10). Access comes only from custom claims on the Firebase ID token — `org_id` and `role`, plus `client_id` for client viewers — which only the `setUserRole` callable (or the one-off bootstrap of an org's first admin) can set. See the [threat model](threat-model.md) for why the boundaries are drawn this way.

Roles (wire names, identical in `fieldproof_core`, `functions/src/claims/roles.ts` and `firebase/firestore.rules`):

| Role | Persona | Works in |
|---|---|---|
| `technician` | Luis, Mara | Mobile app |
| `supervisor` | Priya | Web console |
| `client_viewer` | Daniel | Web console (reports only) |
| `admin` | Ana | Web console |

A token with a missing, partial or unknown claim (for example `role: "owner"`, or `role` without `org_id`) is treated exactly like "no claims": it grants nothing.

## Firestore

Paths are relative to one org, `orgs/{orgId}`. "Other-org admin" is an admin whose `org_id` is a different org; the other roles of another org get the same answers. "No claims" is a signed-in account that has not been given a role yet.

This table is executable: `tests/rules/role-matrix.test.ts` reads it and checks every cell against the Firestore emulator, so a rules change that is not reflected here fails `npm run test:rules`.

<!-- role-matrix:firestore:start -->
| Action | technician | supervisor | client_viewer | admin | other-org admin | no claims | signed out |
|---|---|---|---|---|---|---|---|
| Read own org document | ✅ | ✅ | ✅ | ✅ | ❌ | ❌ | ❌ |
| List all orgs | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Rename org or change its timezone | ❌ | ❌ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Change any other org field | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Create or delete an org | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Read and list sites | ✅ | ✅ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Create or update a site | ❌ | ❌ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Store coordinates on a site | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Delete a site | ❌ | ❌ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Read and list assets | ✅ | ✅ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Create or update an asset | ❌ | ❌ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Create an asset on another org's site | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Use the serial number as QR token | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Set `lastInspectionAt` | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Delete an asset | ❌ | ❌ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Read and list templates and their versions | ✅ | ✅ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Create, change or delete a template or version | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Read and list all inspections of the org and their events | ❌ | ✅ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Create, change or delete an inspection | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Append an event to an inspection assigned to someone else | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Change, rewrite or delete someone else's event | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Read and list answer conflicts of the org's inspections | ❌ | ✅ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Create, change or delete a conflict, a resolution marker or a resolution event | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Read and list photo records of all the org's inspections | ❌ | ✅ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Create, change or delete a photo record | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Read and list the org's AI report drafts | ❌ | ✅ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Create, change or delete an AI draft (including approving one) | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Read and list all the org's approved reports | ❌ | ✅ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Read and list approved reports of the viewer's own client | ❌ | ✅ | ✅ | ✅ | ❌ | ❌ | ❌ |
| Create, change or delete an approved report | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Read or write any other path | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
<!-- role-matrix:firestore:end -->

Notes:

- Client viewers get no site, asset, inspection, conflict, photo or draft access. They read only approved reports whose `clientId` (copied from the inspected site when the report is approved) equals their `client_id` claim, and their list queries must filter on `clientId`. A report without a client, or a viewer without a `client_id`, matches nothing. See [the client viewer area](../reports/client-viewer.md).
- `lastInspectionAt` is written by Cloud Functions (Admin SDK, not subject to rules) when an inspection is approved.
- Orgs are created by functions; there is no client path to create one.
- Inspections are created only by the `assignInspection` callable, and their status, revision, result and score only by functions. A technician reads an inspection, lists it (with an `assignees array-contains <own uid>` filter) and reads its events only while assigned to it.
- An assigned technician appends `answer`, `note` and `signature` events to an open (`assigned` or `in_progress`) inspection: client ULID as ID, `authorUid` = caller, `receivedAt` = server time, `baseRevision` no newer than the inspection. Events are never changed or deleted. The author may rewrite their own event while assigned (also after submission) only if the rewrite changes nothing, `receivedAt` included; that is how a device confirms a write whose acknowledgement it lost ([sync protocol](../sync/protocol.md)). Covered in `tests/rules/inspections.test.ts`; see also [assignments and the runner](../inspections/assignments-and-runner.md).
- Conflict documents (`inspections/{id}/conflicts/{conflictId}`) are written only by the fold and read only by supervisors and admins, assigned technicians included in the refusal: candidates carry other technicians' answers. A supervisor decides through the `resolveConflict` callable, which appends a `resolution` event (no client may create that type) and keeps a marker under `resolutions/`, closed to every client. Covered in `tests/rules/inspections.test.ts`; see [the sync protocol](../sync/protocol.md#conflicts).
- Photo records (`inspections/{id}/photos/{photoId}`) are written only by the `onPhotoUploaded` function: accepted (paths, size, SHA-256) or rejected with a reason code. They have the inspection's readers, so an assigned technician sees the outcome of their uploads (`tests/rules/inspections.test.ts`); see [the photo pipeline](../photos/pipeline.md).
- AI report drafts (`orgs/{org}/ai_drafts/{draftId}`) are written only by the `requestReportDraft` and `reviewReportDraft` callables and read only by supervisors and admins. A draft is not a report: technicians and client viewers never read one. See [report drafts](../reports/drafts.md).
- Approved reports (`orgs/{org}/reports/{reportId}`) are written only by the `approveReport` callable, in the same transaction that sets the inspection to `approved`, and never change afterwards. Supervisors and admins read them; client viewers read their own client's reports only. See [approved reports](../reports/approved-reports.md).
- Templates and their versions are written only by the `publishTemplateVersion` callable, so even admins cannot change a published version from a client. See [the rule language](../templates/rule-language.md).

## Cloud Storage

Everything is closed except the photo and report paths (`firebase/storage.rules`, tested in `tests/rules/storage.test.ts`; see [the photo pipeline](../photos/pipeline.md)).

| Action | technician | supervisor | client_viewer | admin | other-org roles | no claims | signed out |
|---|---|---|---|---|---|---|---|
| Upload a photo to `uploads/{photoId}` of an open inspection | ✅ (assigned only) | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Overwrite, read back or delete an upload | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| Read `photos/{photoId}/photo.jpg` and `thumb.jpg` | ✅ (assigned only) | ✅ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Read an approved report PDF `reports/rep_<hash>.pdf` | ❌ | ✅ | ❌ | ✅ | ❌ | ❌ | ❌ |
| Read the PDF of an approved report of the viewer's own client (the report document must point at that file) | ❌ | ✅ | ✅ | ✅ | ❌ | ❌ | ❌ |
| Write processed photos or reports, list folders, any other path | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |

An upload must be a JPEG of 1 byte to 8 MiB with exactly the custom metadata `questionId` and `uploadedBy` (= the caller), under a ULID photo ID, on an inspection that is `assigned` or `in_progress` and lists the caller as assignee (read from Firestore).

## Callables

Callables check the caller's verified token themselves; rules do not apply to them.

This table is executable too: `functions/test/callableAudit.test.ts` replays every cell against the handler. A plain ❌ must be refused by the role gate (`unauthenticated` when signed out, otherwise `permission-denied`) before anything is read; ✅ and an annotated ❌ (refused later, e.g. `not-found` for another org's data) must get past it. The test also fails when a deployed callable has no row here.

**App Check.** With `FIELDPROOF_ENFORCE_APP_CHECK=true` every callable except `health` refuses a request without a valid App Check token before the handler runs (checked by the same test). Enforcement is per project in `functions/.env.<alias>`; see [staging](../operations/staging.md).

**AI budget.** `requestReportDraft` counts each model call against a per-org daily budget (`FIELDPROOF_AI_DAILY_DRAFT_LIMIT`, UTC days, default 200) before calling the model; when it is used up the request is refused with `resource-exhausted` / `ai_budget_exhausted` and nothing is stored. Counters live in `orgs/{org}/ai_usage/{YYYY-MM-DD}`, which no client can read or write.

| Callable | technician | supervisor | client_viewer | admin | other-org admin | no claims | signed out |
|---|---|---|---|---|---|---|---|
| `health` | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| `setUserRole` for a user in own org or without an org | ❌ | ❌ | ❌ | ✅ | ❌ (`not-found`) | ❌ | ❌ |
| `setUserRole` on oneself | ❌ | ❌ | ❌ | ❌ (`failed-precondition`) | ❌ (`failed-precondition`) | ❌ | ❌ |
| `publishTemplateVersion` (always into the caller's org) | ❌ | ❌ | ❌ | ✅ | ✅ (own org only) | ❌ | ❌ |
| `assignInspection` (always into the caller's org, technicians of that org only) | ❌ | ✅ | ❌ | ✅ | ✅ (own org only) | ❌ | ❌ |
| `resolveConflict` (inspections of the caller's org only) | ❌ | ✅ | ❌ | ✅ | ❌ (`not-found`) | ❌ | ❌ |
| `submitInspection` (inspections the caller is assigned to, in the caller's org) | ✅ (assigned only, else `not-found`) | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |
| `requestReportDraft` (submitted inspections of the caller's org only) | ❌ | ✅ | ❌ | ✅ | ❌ (`not-found`) | ❌ | ❌ |
| `reviewReportDraft` (drafts of the caller's org only, once per draft) | ❌ | ✅ | ❌ | ✅ | ❌ (`not-found`) | ❌ | ❌ |
| `approveReport` (approved drafts of the caller's org only, once per inspection) | ❌ | ✅ | ❌ | ✅ | ❌ (`not-found`) | ❌ | ❌ |

`setUserRole` never takes an org from the payload: the target is always moved into the caller's org. A `client_viewer` role needs a `clientId` (stored as the `client_id` claim); other roles refuse one, and changing a client viewer to another role removes the claim. Users of another org get the same `not-found` as unknown UIDs. Covered by `functions/test/setUserRole.test.ts` and, against the Auth emulator, `npm run test:auth`. `publishTemplateVersion` likewise takes the org from the token, so an admin of another org can only publish into their own org; it is covered by `functions/test/publishTemplateVersion.test.ts`. `assignInspection` reads assets, templates and assignees only in the caller's org; users of another org, other roles and unknown UIDs all get `invalid_assignee` (`functions/test/assignInspection.test.ts`). `resolveConflict` looks the inspection up in the caller's org only, so another org's inspection is `inspection_not_found` (`functions/test/conflictResolution.test.ts`). `submitInspection` treats an inspection of another org and one the technician is not assigned to alike (`inspection_not_found`); supervisors and admins review submissions but cannot submit for a technician (`functions/test/submitInspection.test.ts`). `requestReportDraft` and `reviewReportDraft` read the inspection and the draft in the caller's org only, so another org's are `inspection_not_found` / `draft_not_found`; client viewers never see a draft (`functions/test/reportDrafts.test.ts`, [report drafts](../reports/drafts.md)). `approveReport` reads the draft in the caller's org only (`draft_not_found` otherwise) and turns one approved draft per inspection into the locked report (`functions/test/approveReport.test.ts`, [approved reports](../reports/approved-reports.md)).

## App navigation

The apps hide areas a role cannot use. This is UX only: a modified app still gets nothing the rules above refuse. Defined in `packages/fieldproof_core/lib/src/navigation.dart` (`ConsoleArea`, `MobileArea`).

| Area | technician | supervisor | client_viewer | admin |
|---|---|---|---|---|
| Console: Assignments | – | ✅ | – | ✅ |
| Console: Reports | – | ✅ | ✅ | ✅ |
| Console: Sites and assets | – | ✅ | – | ✅ |
| Console: Checklist templates | – | – | – | ✅ |
| Console: Users and roles | – | – | – | ✅ |
| Mobile: My assignments, Scan asset | ✅ | – | – | – |

Technicians who open the console see a message pointing them to the mobile app; other roles who open the mobile app are pointed to the console. A signed-in account without valid claims sees "Waiting for access" in both.
