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

## Not yet covered

- A stored install ID for `deviceId` and a local queue for photo files and upload state (next step of this milestone).
- Conflict detection between devices that answered the same question from different revisions (roadmap week 6).
- Photo references and submission events.
