# Offline sync protocol

How a technician's device records inspection work without a connection and how the server turns it into one authoritative inspection. This page is the contract between the mobile app (`apps/mobile`, `packages/fieldproof_core`), the Firestore rules (`firebase/firestore.rules`) and the fold function (`functions/src/fold/`). Changing any of them means changing this page.

## Principles

1. **Append-only log.** Every change a technician makes is a new event document. Nothing a device writes is ever changed or deleted, so there is nothing to merge field by field.
2. **The device names its events.** Event IDs are ULIDs created on the device, so a retry targets the same document and cannot create a second copy.
3. **The server orders.** Events are applied in order of `receivedAt`, the server's request time, then by ID. Device clocks never decide order.
4. **The server folds.** The inspection's answers, revision and score are rebuilt by a function from the whole log. The device's view (`RunnerState`) is a preview.

## Event documents

`orgs/{orgId}/inspections/{inspectionId}/events/{ulid}`; fields as listed in [assignments and the runner](../inspections/assignments-and-runner.md#events). The device writes the *content fields* (`eventContentFields` in `fieldproof_core`: `type`, `questionId`, `value`, `authorUid`, `deviceId`, `baseRevision`, `clientCreatedAt`); the server adds `receivedAt`.

### IDs

- 26-character ULID (48-bit milliseconds + 80 random bits, Crockford base32), checked by the rules' pattern.
- `UlidGenerator` keeps one device's IDs strictly increasing: within the same millisecond, and when the device clock goes backwards, it reuses the last time and increments the random part. A device's own pending events therefore sort in creation order.
- The time in an ID is the device's opinion only. A device with a wrong clock produces IDs far in the past or future; that affects nothing but the tie-break between events received in the same server millisecond.

### `baseRevision`

The inspection `revision` the device had seen when it created the event (the number of events the server had folded). The rules refuse a `baseRevision` above the server's current revision, so a device cannot claim to have seen the future. A lower value is normal for offline work: it records what the technician was looking at and is what [conflict detection](#conflicts) compares.

### Clocks

| Time | Set by | Used for |
|---|---|---|
| `receivedAt` | Server (`request.time`, enforced by the rules) | Server order, fold |
| ULID time | Device | Tie-break, device-local order of pending events |
| `clientCreatedAt` | Device | Display and support only |

A device whose clock jumps (manual change, time zone travel, a dead RTC battery) still produces valid events; only `clientCreatedAt` is wrong.

## Server order and the fold

`serverOrder` in `functions/src/fold/foldEvents.ts` sorts by `receivedAt`, then ID (code-unit order, as Firestore sorts IDs). `foldInspection` reads the whole log in one transaction, applies every event, sets `revision` to the number of events and skips the write when the result's digest is unchanged. It runs on every event *creation* (`onEventCreated`); a rewrite (below) is an update and triggers nothing, and a redelivered trigger writes nothing.

On the device, `RunnerState.fromEvents` applies received events in the same order and then this device's pending events in ID order.

## Writing an event

The device writes `set(content + receivedAt: serverTimestamp())`. With Firestore's offline persistence the write is applied to the local cache at once (the runner shows it as pending) and queued; the SDK sends it when there is a connection, also after the app restarts.

The rules accept the *create* only from an assignee of an open (`assigned`/`in_progress`) inspection, with the caller as author and `receivedAt == request.time`.

### Idempotent writes

A write can reach the server without the device learning so: the connection drops after the commit, or the app is killed before the acknowledgement. The SDK (or the app) then sends the same `set` again. Because that `set` carries a new server timestamp, it would move the event in server order, so the rules refuse it.

To confirm such a write, the device rewrites the event's content with a merge and no timestamp: `set(content, merge: true)`. The rules allow an update only when:

- the caller is a technician of the org, the event's author, and still an assignee, and
- the write changes **nothing** (`diff(...).affectedKeys().size() == 0`), `receivedAt` included.

So a confirming rewrite succeeds exactly when the server holds the identical event, whatever the inspection's status (a confirmation after submission is fine: it changes nothing). It fails when the event is missing (a merge without `receivedAt` is not a valid create) or when anything differs.

`FirebaseInspectionRepository.appendEvent` does this:

```text
set(content + receivedAt=serverTimestamp)
  ok                → EventWriteOutcome.stored
  permission-denied → set(content, merge: true)
                        ok   → EventWriteOutcome.alreadyStored
                        fail → the original refusal (submitted, reassigned, invalid)
  other errors      → thrown
```

`InspectionEventDraft.toFields()` returns the same map on every call, so any later retry of a draft is a valid confirmation. The cost of a confirmation is one write and no read.

| Situation | Result |
|---|---|
| Normal write, online or queued offline | `stored`, one document, one fold |
| Ack lost, SDK replays the `set` | Replay refused, merge confirms: `alreadyStored`; `receivedAt`, revision and fold digest unchanged |
| Same draft written twice by the app | Second one `alreadyStored` |
| Different content under an existing ID | Refused (never overwritten) |
| Inspection submitted while the device was offline | New events refused; events already on the server still confirm |
| Technician unassigned while offline | Everything refused; the runner drops the pending events and says so |

Checked by `tests/rules/inspections.test.ts` ("rewriting events (offline sync)") and the role matrix row "Change, rewrite or delete someone else's event".

## Local queue on the device

Firestore keeps its own queue of offline writes, but the app cannot read it: it cannot list what is still waiting, tell a refusal from a slow network after a restart, or keep a refused change visible. So every event write also goes through the app's queue (`apps/mobile/lib/sync/`).

**Storage.** A SQLite file `sync_queue.sqlite` in the app support directory (`SqliteSyncQueueStore`, schema version in `PRAGMA user_version`, WAL with `synchronous = FULL`). Tables:

| Table | Contents |
|---|---|
| `meta` | `install_id` (random `inst-…`, created on first start, used as every event's `deviceId`), `last_confirmed_at` |
| `pending_writes` | One row per event not yet confirmed: `seq` (insertion order), `event_id` (unique), org, inspection, the draft as JSON (`InspectionEventDraft.toJson`), `state` `waiting`/`refused`, `attempts`, `queued_at`, `last_attempt_at`, `error` |

**Flow** (`SyncQueue`):

```text
runner → submit(draft)
  enqueue row (state waiting)          ← committed before anything is sent
  attempts + 1, appendEvent(draft)     ← one send per row at a time
    stored / alreadyStored → delete row, set last_confirmed_at
    EventRefusedException  → state refused (kept until dismissed)
    other error            → stays waiting, error = exception type
resume()  (app start, connection back, "Retry now")
  send every waiting row of the signed-in user, in seq order
```

- **App killed mid-sync.** The row is on disk before the write starts, so the next start sends it again. If the server already had it, the write ends as `alreadyStored` (see [idempotent writes](#idempotent-writes)); either way exactly one event exists.
- **Airplane mode.** Firestore holds the write and the send stays in flight; the row stays `waiting`. A resume while a send is in flight does not send it again.
- **Clock changes.** Queue order is `seq`, never a time. Ages on the status screen are clamped at zero, so a clock set back shows "just now" rather than a negative age. Event IDs stay increasing (`UlidGenerator`).
- **Shared device.** Rows carry the author; only the signed-in technician's rows are shown or sent. Another account's rows stay until that technician signs in again.
- **Unreadable rows** (damaged, or from an incompatible app version) are never sent; a newer schema version refuses to open rather than guess.

**Connection.** `watchConnection` reports whether the technician's assignment query is served by the server (`!metadata.isFromCache`). Until Firestore reports, the app assumes offline.

**What the technician sees.** A banner above every mobile screen, the checklist runner included (offline, waiting, or refused changes; hidden when online with nothing to send), a sync button in the app bar with the number of unsent changes, and the **Sync status** screen: connection, last sync, each waiting change with its age, attempts and last error, **Retry now**, refused changes with **Dismiss**, and the device ID for support.

Checked by `apps/mobile/test/sync_test.dart` (airplane mode, app killed with and without the server having the event, clock set back and forward, refusals, temporary errors, shared device, banner and status screen, and a runner session whose network drops and returns several times, including a return whose first send fails) and `packages/fieldproof_core/test/sync_queue_test.dart`.

## Conflicts

Two technicians can answer the same question while neither has seen the other's answer, typically both offline. The fold does not let the later answer silently win; it records a conflict (`ConflictTracker` in `functions/src/fold/foldEvents.ts`).

Step-by-step sequences (offline disagreement, resolution, a stale resolver, a late device, concurrent reconnects) and the status table: [conflict semantics](conflicts.md).

**Rule.** An answer *B* conflicts with an earlier answer *A* (in server order) to the same question when:

- they come from different technicians,
- their values differ (the same value from both is never a conflict), and
- *B*'s device had not seen *A*: `B.baseRevision < A.revision`, where `A.revision` is the revision at which *A* was applied. *A* was applied first, so it cannot have seen *B* either.

Only valid answers of assignees count, and *A* is always that technician's latest answer to the question (a technician changing their own answer is never a conflict).

**Grouping.** There is at most one conflict per question at a time:

| Situation | Effect |
|---|---|
| *B* disagrees concurrently with one or more other technicians' latest answers | Conflict opened; ID = *B*'s event ID; candidates = *B* and those answers |
| A candidate answers again | Their candidate is replaced by the new answer |
| Another technician's answer disagrees concurrently with a candidate | They join, with any other latest answers they disagree with |
| An answer given after seeing every candidate (`baseRevision` ≥ every candidate's revision) | Does not join and does not close the conflict |
| All candidates now give the same value | Status `agreed`: nothing left to decide |
| A supervisor resolves it (below) | Status `resolved` |

A missing or malformed `baseRevision` counts as 0 (saw nothing). Because conflicts are derived from the ordered log like everything else, folding the same log again gives the same conflicts, IDs and digests.

**Effect on the inspection.** While a conflict is `open`:

- `answers[q]` still shows the later answer in server order, with `conflictId` set;
- that answer is **not scored** (the preview result is `incomplete` when the question is required);
- `openConflicts` counts it and `submitBlockers` contains `open_conflicts`, so submission (roadmap) is refused until it is settled. `submitBlockers` also lists `incomplete` while the preview result is incomplete.

**Documents.** Each conflict is stored at `orgs/{orgId}/inspections/{id}/conflicts/{conflictId}` with `questionId`, `status`, `openedAtRevision`, `candidates` (event ID, author, device, value, revision, `baseRevision`, receipt time), `inspectionId`, `digest`, `foldVersion` and `updatedAt`. The inspection carries a summary without values, `conflicts: {conflictId: {questionId, status, digest}}`. The fold writes a conflict document in the same transaction as the inspection, and only when its digest changed, so later unrelated events cost no extra writes. A stored conflict that the log no longer produces (only possible when receipt times of concurrent writes commit out of order) is marked `withdrawn`, never deleted. Supervisors and admins of the org can read them (the console resolver); technicians cannot, and no client writes them.

Checked by `functions/test/foldConflicts.test.ts` (same value, seen answers, own changes, three technicians, late answers after seeing both, agreement, several questions, read order, document writes, redelivery, withdrawal).

### Resolution

A supervisor or admin settles an open conflict in the console (Assignments → Sync conflicts) by choosing one candidate's answer. The console calls `resolveConflict` (`functions/src/conflicts/resolveConflict.ts`) with the inspection, the conflict, the chosen candidate's event ID and the `digest` of the conflict it showed.

The callable never edits the inspection. In one transaction it checks the request and appends a `resolution` event (server ULID; `questionId`, `conflictId`, `candidateEventId`, the candidate's `value`, `authorUid` = the supervisor, `baseRevision` = the inspection's revision) plus a marker at `inspections/{id}/resolutions/{conflictId}`. The event trigger then folds it like any other event:

- the resolution's value becomes `answers[q]` (author = the supervisor) and is scored again;
- the conflict becomes `resolved` with `resolution {eventId, authorUid, candidateEventId, value, revision, receivedAt}`, so `openConflicts` drops and `open_conflicts` leaves `submitBlockers`;
- afterwards the resolution is the question's only latest answer: a technician who answers after seeing it (`baseRevision` ≥ its revision) just changes the answer, while a late offline answer that never saw it and disagrees opens a **new** conflict against the resolution.

The fold ignores a resolution (`conflict_not_open`) unless it names the conflict that is open on that question at that point of the log, and the named candidate with exactly that value; an invalid value is `invalid_value`. No client can create a `resolution` event (the rules only accept `answer`, `note` and `signature`), so the fold trusts its author.

| Callable refusal (`details.reason`) | When |
|---|---|
| `inspection_not_found` (`not-found`) | No such inspection in the caller's org (another org's inspection looks the same) |
| `inspection_closed` | The inspection is no longer `assigned` or `in_progress` |
| `conflict_not_found` (`not-found`) | No such conflict on the inspection |
| `conflict_not_open` | The conflict is `agreed`, `resolved` or `withdrawn` (`details.status`) |
| `stale_conflict` | The conflict changed since the console showed it, e.g. a third technician joined (`details.conflictDigest` = current) |
| `unknown_candidate` (`invalid-argument`) | The event is not one of the conflict's candidates |
| `already_resolved` | Another candidate was already chosen (`details.candidateEventId`) |

Retries are safe: the marker is read first, so the same choice again returns the first event with `created: false`, before and after the fold, and two concurrent identical calls create one event. Checked by `functions/test/conflictResolution.test.ts` (two- and three-way conflicts, same-value and agreed conflicts, forged values, late answers after a resolution, replay, stale and refused calls) and `tests/rules/inspections.test.ts`. End to end on the Firestore emulator, scripted second (and third) devices that queue answers offline and reconnect are covered by `functions/test/secondDevice.emulator.test.ts` (`npm run test:conflicts`).

## Cost

What this protocol costs in Firestore reads and writes per inspection, and how the fold's reads grow with the log: [read and write cost model](cost-model.md).

## Not yet covered

Photo files have their own durable queue and retry policy: [photo pipeline](../photos/pipeline.md). Submission is a callable, not an event, and needs a connection: [submission and review](../inspections/submission-and-review.md).


- Photos of each candidate in the resolver (with the photo pipeline).
