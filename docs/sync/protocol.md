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

The inspection `revision` the device had seen when it created the event (the number of events the server had folded). The rules refuse a `baseRevision` above the server's current revision, so a device cannot claim to have seen the future. A lower value is normal for offline work: it records what the technician was looking at and is what conflict detection (roadmap week 6) compares.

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

## Cost

What this protocol costs in Firestore reads and writes per inspection, and how the fold's reads grow with the log: [read and write cost model](cost-model.md).

## Not yet covered

- Photo files in the local queue (with the photo pipeline).
- Conflict detection between devices that answered the same question from different revisions (roadmap week 6).
- Submission events.
