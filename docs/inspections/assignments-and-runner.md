# Assignments, QR lookup and the checklist runner

How an inspection gets to a technician, how their answers are recorded and how the server folds them into the inspection.

## Assigning: `assignInspection`

Supervisors and admins call `assignInspection` (`functions/src/inspections/assignInspection.ts`):

```json
{
  "idempotencyKey": "assign-form-0001-abcd",
  "assetId": "acme-asset-001",
  "templateId": "extinguisher-quarterly",
  "templateVersion": 2,
  "assignees": ["<technician uid>"],
  "dueAt": "2026-12-10T17:00:00+01:00"
}
```

- The org always comes from the caller's token; unknown fields (such as `orgId` or `status`) are refused.
- `templateVersion` is optional: without it the template's latest published version is used. The inspection keeps that version for good.
- Every assignee must hold the technician role in the caller's org. Other roles, users of other orgs and unknown UIDs all get the same `invalid_assignee` refusal.
- The template must be made for the asset's type (`template_mismatch` otherwise).
- `dueAt` needs `Z` or an offset and must fall within the next 366 days (`invalid_due`).
- **Idempotent:** the inspection ID is derived from the org, the caller and the key, and the check-and-create runs in one transaction. A retry with the same content returns `{created: false}` and the same ID; the same key with different content is refused with `idempotency_key_reused`.

The stored document has `status: "assigned"`, `revision: 0`, `result` and `score` null. No client can write an inspection (`firebase/firestore.rules`).

| `details.reason` | Code | Meaning |
|---|---|---|
| `asset_not_found` | `not-found` | No such asset in the caller's org |
| `template_not_found` | `not-found` | Template or version not published in the caller's org |
| `template_mismatch` | `failed-precondition` | Template is for another asset type |
| `invalid_assignee` | `invalid-argument` | `details.uids` lists the assignees that are not technicians of the org |
| `invalid_due` | `invalid-argument` | Malformed, past or too distant deadline |
| `idempotency_key_reused` | `failed-precondition` | Key already used for a different assignment |

## The technician app

- **My assignments** lists inspections whose `assignees` contain the technician (the only list query the rules allow), open ones by deadline with overdue first, then submitted and approved ones.
- **Scan asset** resolves the code on an asset's QR label (`fieldproof://asset/<token>` or the bare token) against the org's assets in Firestore's offline cache, so it works without a connection. Serial numbers never match. The result lists the technician's open inspections of that asset. Camera scanning hands its text to the same lookup and is not wired up yet; the code printed under the label can be typed.
- **Runner** shows the checklist of the inspection's template version: yes/no and choice answers are saved on tap, number and text answers when submitted or with the save button (numbers are checked against the question's bounds first), plus notes and a signature pad. Every change is a new event; there is no form-level save. Changes not yet received by the server are counted in a banner. Submitted and approved inspections are read-only.
- The **preview** score uses the Dart engine on the answers the device knows about. It is labelled as a preview; the server's result is final. Required photos stay missing until the photo pipeline exists, so the preview of a template with required photos is `incomplete`.

## Events

Each event is `orgs/{orgId}/inspections/{inspectionId}/events/{ulid}`:

| Field | Value |
|---|---|
| `type` | `answer`, `note` or `signature` (photo references and submission come later) |
| `questionId` | Required for answers, optional for notes, absent for signatures |
| `value` | Answer value (bool, number within ±1e9 — NaN and ±Infinity are refused — or 1–2,000 characters), note text (1–2,000), or the signature text |
| `authorUid` | The caller |
| `deviceId` | The app install's ID, created on first start and stored with the [local sync queue](../sync/protocol.md#local-queue-on-the-device) |
| `baseRevision` | The inspection revision the device last saw; may not exceed the server's |
| `clientCreatedAt` | Device time, informational only |
| `receivedAt` | Must equal the server's request time (`serverTimestamp()`) |

The rules let only an assigned technician create events, only while the inspection is `assigned` or `in_progress`, and never change or delete one; the author may only rewrite an event identically, to confirm a write whose acknowledgement was lost (see the [offline sync protocol](../sync/protocol.md)). IDs are ULIDs from `UlidGenerator`, which keeps a device's IDs in creation order even within a millisecond or when the clock goes back; the server orders by `receivedAt`.

A signature is stored as text: points on a 0–1000 grid, `x,y` separated by spaces, strokes by `;` (`Signature` in `fieldproof_core`). Fewer than 10 points counts as a tap and is not saved; long signatures are thinned to fit the 20,000-character limit.

## Folding: `onEventCreated`

Every new event triggers `onEventCreated` (`functions/src/fold/`), which rebuilds the inspection from **all** of its events in one Firestore transaction. Nothing is applied incrementally, so the result depends only on the log:

- **Order:** server order, `receivedAt` then event ID. Device clocks (`clientCreatedAt`) never matter.
- **Revision:** each event raises it by one, so `revision` is the number of events in the log. It only grows, which keeps the rules' `baseRevision <= revision` check valid.
- **Answers:** only assignees' events count. An answer must name a question of the inspection's template version and be valid for it (type, options, bounds, length); the last valid answer wins. Each folded answer records its `eventId`, `authorUid` and the `revision` it was applied at.
- **Notes and signatures:** checked as the rules do; `noteCount` and the latest valid `signature` are stored.
- **Ignored events** stay in the log and are listed in `fold.ignoredEvents` with a reason: `malformed`, `not_assignee` (for example a technician who was removed), `unknown_question`, `invalid_value` or `unsupported_type` (photo references and submission are folded with their own milestones).
- **Status:** an open inspection becomes `in_progress` with its first accepted event. Once an inspection is submitted (or approved) the fold leaves it alone (`closed`), so a redelivered trigger cannot replace the authoritative result with the preview; see [submission and review](submission-and-review.md).
- **Preview score:** `result`, `score` and the full `scoring` come from the authoritative TypeScript engine. Until submission, the completion date is the org-local date (the org's `timezone`, UTC if unset) of the last accepted event; it sets the preview re-inspection date. Photos are not part of the fold, so on the inspection document required photos stay missing until submission scores them; the device preview counts the photos the server accepted.

| Field | Written by the fold |
|---|---|
| `status`, `revision` | As above |
| `answers` | `{<questionId>: {value, eventId, authorUid, revision}}` |
| `noteCount`, `signature` | Count of valid notes; `{eventId, authorUid, revision}` or null |
| `result`, `score`, `scoring` | Preview result; null while no event was accepted |
| `conflicts`, `openConflicts`, `submitBlockers` | Conflict summary `{conflictId: {questionId, status, digest}}` (documents in `conflicts/`), number of open conflicts, and why submission would be refused (`open_conflicts`, `incomplete`) |
| `fold` | `{version, digest, eventCount, lastEventId, ignoredEvents, foldedAt}` |

**At-least-once delivery.** Triggers can be redelivered, arrive out of order or run at the same time. Each fold reads the whole log inside its transaction, so a fold that loses a race retries with the newer log and the last one to commit has seen every event. The fold's SHA-256 `digest` covers everything it writes (plus `fold.version`); when it equals the stored digest, nothing is written, so a redelivered trigger changes neither the revision nor `foldedAt`. Logs carry IDs and the outcome only, never answer or note text.

Conflicting answers from two technicians who had not seen each other's answer are recorded as conflicts by the fold: the later answer still shows, but is not scored and blocks submission until the conflict is settled (see [conflicts](../sync/protocol.md#conflicts)). The device preview shows the later answer.

## Tests

- `packages/fieldproof_core/test/inspections_test.dart`: ULIDs, signature encoding, QR parsing, inspection ordering, event drafts and the runner's local fold.
- `apps/mobile/test/inspections_test.dart`: assignment list, QR lookup, runner writes for each question type, notes, signature, read-only and refused writes.
- `functions/test/assignInspection.test.ts`: roles, org isolation, assignees, templates, deadlines, idempotency.
- `functions/test/foldEvents.test.ts`: server order, any read order giving the same state and digest, last valid answer wins, ignored events, notes and signatures, status, preview score in the org's timezone, redelivered and out-of-order triggers writing nothing.
- `tests/rules/inspections.test.ts` and the role matrix: who reads inspections and events, and which events are accepted.
