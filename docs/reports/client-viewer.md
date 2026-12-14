# Client viewer area

Client viewers are the people an org inspects for: a building owner, a clinic's facilities lead. They read the **approved reports** of their own client in the web console and nothing else — no drafts, no inspections, no answers in progress, no conflicts, no photos, no sites or assets.

## Who is a client viewer of which client

A client viewer has three custom claims: `org_id`, `role: client_viewer` and `client_id`. An admin sets them with `setUserRole`:

```json
{ "uid": "<user>", "role": "client_viewer", "clientId": "harbor-properties" }
```

- `clientId` is required for `client_viewer` and refused for every other role (`invalid-argument`). It is a lowercase slug of 3–64 characters (`CLIENT_ID_PATTERN` in `functions/src/claims/roles.ts`, `clientIdPattern` in `fieldproof_core`).
- Calling it again with another `clientId` moves the viewer to that client; giving the user another role removes `client_id`.
- A viewer whose token has no valid `client_id` sees no report at all. The console says the account is not linked to a client yet.

The demo account `daniel.client@acme-demo.example` is a viewer of `harbor-properties` (Harbor Buildings A–C in the `acme` seed).

## Which reports a client sees

`approveReport` copies the `clientId` of the inspected asset's site (`orgs/{org}/sites/{siteId}.clientId`, through the inspection's `siteId`) onto the report document. It is a snapshot: moving a site to another client later does not move reports approved before. A site without a client gives `clientId: null`, and such a report is staff-only.

Access is enforced by the rules (tested in `tests/rules/client-viewer.test.ts` and the [role matrix](../security/role-matrix.md)):

| Path | Client viewer of client C |
|---|---|
| `orgs/{org}/reports/{id}` with `clientId == C` | get, and list with `where clientId == C` |
| Any other report (another client, no client), an unfiltered list | refused |
| The report's PDF, when that report has `clientId == C` and its `pdfPath` is exactly this file | download |
| A PDF no report points at (left by a losing concurrent approval), or one a report does not point at | refused |
| Drafts, inspections, events, conflicts, photos, sites, assets, templates | refused |
| Writing anything | refused |

Other roles gain nothing from a `client_id` claim, and a viewer of another org reads nothing in this org.

## Report format

What the console shows and what the PDF contains come from the same report document (`orgs/{org}/reports/{reportId}`), written once by `approveReport`:

| Field | Meaning |
|---|---|
| `inspectionId`, `assetId`, `templateId`, `templateVersion` | What was inspected, with which checklist version |
| `clientId` | The site's client at approval; who may read it |
| `result` | `pass`, `pass_with_findings` or `fail`, from the server's scoring |
| `completedOn`, `reinspectionDue` | Org-local dates of the submission and the next inspection |
| `content` | The approved text: `summary`, `findings[{questionId, text}]`, `nextSteps`, `limitations`, `reinspectionDue` |
| `approverName`, `approvedOn` | Who approved the report and the org-local date |
| `pdfPath`, `sha256`, `bytes`, `renderer` | The stored PDF, its SHA-256, size and renderer version (`fieldproof-pdf.v1`) |
| `factsDigest`, `draftId`, `approvedBy` | Audit fields; the console does not show the draft to client viewers |

The report ID is `rep_` plus the first 40 hex characters of the PDF's SHA-256. The console leaves out a document whose ID, hash or PDF path do not agree, instead of showing it half-checked. The PDF layout is described in [approved reports](approved-reports.md#the-pdf).

## Checking a report's PDF

On a report, **Verify PDF** downloads the PDF and computes its SHA-256 in the browser. It reports one of:

- *The PDF matches the approved report.* — the hash equals the stored `sha256` and the report ID is its prefix;
- *The PDF does not match the approved report.* — do not rely on it;
- *The PDF could not be downloaded.*

The same check works outside the console with `sha256sum rep_<id>.pdf`.

## Not done yet

- Photo tag suggestions and their taxonomy (roadmap D64–D65, D68–D70) are not built, so reports carry no tags and there is no tag evaluation.
- Client viewers cannot download the PDF as a file from the console yet; the hash check reads it in memory.
