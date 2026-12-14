# Approved reports

Approving a draft (`reviewReportDraft`) settles its wording. Approving the **report** (`approveReport`) makes it final: the server renders the approved content as a PDF, stores it with its SHA-256 and locks the inspection. There is one approved report per inspection, and it is never replaced.

## Flow

1. A supervisor or admin calls `approveReport { draftId }` with a draft of their org whose status is `approved` (else `draft_not_approved`).
2. The server rebuilds the facts of the inspection (it must still be `submitted`) and compares their digest with the one the draft was made from (`draft_outdated` when anything changed). The approved content is checked once more with `validateDraft` (`invalid_edit` with the issues).
3. The PDF is rendered from the approved content and the facts (`functions/src/reports/pdf.ts`), its SHA-256 computed, and it is stored at `orgs/{org}/inspections/{inspectionId}/reports/rep_<first 40 hex of the hash>.pdf` (`application/pdf`, in the photo bucket).
4. In one Firestore transaction, after checking steps 1–2 again:
   - `orgs/{org}/reports/{reportId}` is created, with the `clientId` of the inspected site;
   - the inspection gets `status: approved`, `report {reportId, draftId, sha256, pdfPath}`, `approvedBy`, `approvedAt`;
   - the draft gets `report {reportId, sha256}`.
5. The response is `{ reportId, sha256, pdfPath, created }`.

The PDF is stored before the transaction so the inspection never points at a missing file. If the transaction then loses (another supervisor approved first, or the inspection changed), that PDF stays in Storage without a report pointing at it; it is readable only by the org's supervisors and admins (a client viewer reads a PDF only through the report that points at it).

## Idempotency and refusals

| Case | Answer |
|---|---|
| Inspection already approved with this draft (a retry, by anyone) | the stored report, `created: false` |
| Inspection already approved with another draft | `failed-precondition`, `already_approved` + `reportId` |
| Draft missing or of another org | `not-found`, `draft_not_found` |
| Draft not approved (`draft`, `invalid`, `rejected`) | `failed-precondition`, `draft_not_approved` + `status` |
| Inspection not submitted | `failed-precondition`, `inspection_not_submitted` |
| Inspection changed since the draft (facts digest differs) | `failed-precondition`, `draft_outdated` |
| Approved content no longer agrees with the facts | `failed-precondition`, `invalid_edit` + `issues` |
| Technician, client viewer, no claims | `permission-denied`; signed out: `unauthenticated` |

Concurrent approvals of the same draft give one report: the transaction of the first one wins and the others return it with `created: false`.

## The lock

Once `approved`, an inspection takes nothing new:

- **Events**: the Firestore rules accept events only while the inspection is `assigned` or `in_progress`, and the fold leaves approved inspections unchanged (`closed`).
- **Photos**: the Storage rules refuse uploads, and `onPhotoUploaded` rejects anything still arriving with `inspection_closed`.
- **Submission and conflicts**: `submitInspection` only replays the stored submission (or answers `already_submitted`), and `resolveConflict` answers `inspection_closed`.
- **Drafts**: `requestReportDraft` and `reviewReportDraft` need a `submitted` inspection (`inspection_not_submitted`).
- **The report**: `orgs/{org}/reports/{reportId}` and the PDF are written by `approveReport` only; no client can write, replace or delete either.

## The PDF

Renderer `fieldproof-pdf.v1`: PDF 1.4, A4, the standard Helvetica fonts (nothing embedded), text only. Contents:

- header: template title and version, asset type and asset ID, inspection ID, completion date, result, most serious finding, next inspection due;
- summary, findings (with the recorded answer and each failed rule's severity and action), next steps, limitations — all from the approved content;
- every recorded answer (text answers with contacts masked, as in the facts);
- approval: the approver (display name from the token, else their user ID), the org-local approval date, the model and prompt version the draft came from and whether the supervisor edited it;
- a footer on every page with the inspection ID and the page number.

Text is written in Latin-1 after NFKC; other characters become `?`, line breaks become spaces and control or invisible characters are dropped, so typed text can never add PDF syntax. The output depends only on its input (no creation date, no random IDs): the same approval renders the same bytes.

## Checking a report

The SHA-256 is stored on the report document, the inspection and the draft, and shown in the console. Anyone with the PDF can check it:

```sh
sha256sum rep_<id>.pdf
```

and compare the result with `sha256` (the report ID is `rep_` plus its first 40 characters).

## Access

| Who | Report document | PDF |
|---|---|---|
| Supervisors and admins of the org | read | read |
| Client viewers whose `client_id` is the report's `clientId` | read | read (only the file the report points at) |
| Technicians, other client viewers, other orgs | — | — |

The report stores the inspected site's `clientId` at approval. See [the client viewer area](client-viewer.md) and the [role matrix](../security/role-matrix.md).

## Console

On an inspection's report page, an approved draft shows **Approve report…**. After a confirmation the console calls `approveReport`; the card then says the inspection is locked and shows the PDF's SHA-256. Refusals are explained in words (`already_approved`, `draft_outdated`, …).

## Tests

- `functions/test/approveReport.test.ts`: PDF structure (xref offsets, stream lengths, page count), contents, determinism, hostile text, wrapping and pages; the callable's happy path, retries, concurrent winner, refusals and roles.
- `tests/rules/role-matrix.test.ts` and `tests/rules/storage.test.ts`: report documents and PDFs are read-only for supervisors and admins and closed to everyone else.
- `apps/console/test/report_draft_test.dart`: confirmation, locked state with the hash, refusal message.
