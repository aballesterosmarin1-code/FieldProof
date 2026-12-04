# Assignments, QR lookup and the checklist runner

How an inspection gets to a technician and how their answers are recorded. The server fold that turns events into inspection state comes next; see the sync protocol in the plan.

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
| `value` | Answer value (bool, number or 1–2,000 characters), note text (1–2,000), or the signature text |
| `authorUid` | The caller |
| `deviceId` | Random per app start for now; a stored install ID comes with the local sync queue |
| `baseRevision` | The inspection revision the device last saw; may not exceed the server's |
| `clientCreatedAt` | Device time, informational only |
| `receivedAt` | Must equal the server's request time (`serverTimestamp()`) |

The rules let only an assigned technician create events, only while the inspection is `assigned` or `in_progress`, and never change or delete one. IDs are ULIDs from `UlidGenerator`, which keeps a device's IDs in creation order even within a millisecond or when the clock goes back; the server orders by `receivedAt`.

A signature is stored as text: points on a 0–1000 grid, `x,y` separated by spaces, strokes by `;` (`Signature` in `fieldproof_core`). Fewer than 10 points counts as a tap and is not saved; long signatures are thinned to fit the 20,000-character limit.

## Tests

- `packages/fieldproof_core/test/inspections_test.dart`: ULIDs, signature encoding, QR parsing, inspection ordering, event drafts and the runner's local fold.
- `apps/mobile/test/inspections_test.dart`: assignment list, QR lookup, runner writes for each question type, notes, signature, read-only and refused writes.
- `functions/test/assignInspection.test.ts`: roles, org isolation, assignees, templates, deadlines, idempotency.
- `tests/rules/inspections.test.ts` and the role matrix: who reads inspections and events, and which events are accepted.
