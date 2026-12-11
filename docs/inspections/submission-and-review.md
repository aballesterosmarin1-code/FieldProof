# Submission and the review queue

How a technician hands an inspection over and how supervisors find what needs their attention. Push notifications for assignments are not built yet.

## Submitting: `submitInspection`

Submitting is a callable, not an event: it needs a connection, because the server must see the whole log before it decides. Answers, notes and signatures still go through the offline queue; the runner only enables **Submit inspection** once nothing is waiting on the device.

```json
{ "inspectionId": "insp_1", "revision": 12 }
```

`revision` is the inspection revision the technician reviewed (the number of events the fold had applied). Inside one Firestore transaction the server:

1. checks the caller is a technician of the org listed as an assignee (anything else is `inspection_not_found`, so another org's inspections cannot be probed);
2. folds the full event log again with the same code as `onEventCreated` (`foldEvents`), instead of trusting the stored preview;
3. refuses when the folded revision differs from the request (`stale_revision`, with the current `revision`), so nobody submits answers they have not seen;
4. refuses while a sync conflict is open (`open_conflicts`);
5. scores the answers with the photos the photo pipeline **accepted** (`inspections/{id}/photos`, status `accepted`; refused uploads do not count), using the org-local date of the submission as the completion date (the org's `timezone`, UTC if unset or invalid);
6. refuses an incomplete result (`incomplete`, with `missingRequired` and `missingPhotos` question IDs) — a `fail` is complete and is submitted;
7. writes `status: submitted`, `result`, `score`, `scoring`, `reinspectionDue`, `submittedBy`, `submittedAt` and `submission {submittedBy, revision, foldDigest, completedOn, photoIds, submittedAt}`.

Other refusals: `inspection_closed` (approved), `template_unavailable`. All refusals carry `details.reason`; the mobile app explains each one and lists the missing questions by prompt.

**Idempotency.** A retry at the submitted revision, by the same or another assignee, gets the stored outcome back with `created: false` and writes nothing; a submission at any other revision is `already_submitted`. A lost response therefore never submits twice, and the app can simply call again.

**After submission** the rules accept no new events (they require `assigned` or `in_progress`), the photo trigger refuses new uploads (`inspection_closed`), and the fold returns `closed` without writing. An event that reached the server before the submission transaction is part of the log it read; one that arrives later is refused by the rules.

| Response | Meaning |
|---|---|
| `{status: "submitted", revision, result, reinspectionDue, created: true}` | Submitted now |
| same with `created: false` | Already submitted at this revision |

## Review queue (console)

**Assignments → Review queue** shows three live lists for supervisors and admins:

| Queue | Query | Order |
|---|---|---|
| Submitted | `status == "submitted"`, ordered by `submittedAt` | Oldest submission first |
| Conflicts | `openConflicts > 0` | Most open conflicts first; **Resolve** opens the resolver |
| Overdue | `status in ["assigned", "in_progress"]`, ordered by `dueAt`, filtered in the browser by `dueAt` < now (re-checked every minute) | Most overdue first |

Each list loads at most 200 inspections and says so when it may be cut off. The two ordered queries need the composite indexes in `firebase/firestore.indexes.json` (the emulator does not enforce them). Submitted rows show the server's result, who submitted it and when (UTC), and the next inspection date; overdue rows say how late the inspection is and whether conflicts block it. Both open the photo gallery. The queue only reads: approving a report comes with the reports milestone.

## Tests

- `functions/test/submitInspection.test.ts`: authoritative score in the org timezone, idempotent retries by any assignee, stale revisions, open conflicts, missing answers and photos (rejected photos and photos of other questions do not count), failing results, non-assignee answers ignored, roles and org isolation, closed inspections, unusable templates, timezone fallback, payload validation, and the fold leaving submitted inspections alone.
- `apps/mobile/test/submission_test.dart`: submit at the seen revision, cancel, waiting for the fold, refusals with missing questions, offline, submitted inspections, the preview counting accepted photos.
- `apps/console/test/review_queue_test.dart`: queue counts and order, overdue wording, live updates, photo gallery, defensive reading of stored fields.
