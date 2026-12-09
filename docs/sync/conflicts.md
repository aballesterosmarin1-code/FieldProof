# Conflict semantics

What happens when two technicians answer the same question without having seen each other's answer, and how a supervisor settles it. The rules are defined in the [sync protocol](protocol.md#conflicts) (detection) and [its Resolution section](protocol.md#resolution); this page walks through them as sequences, with the guarantees each step relies on.

Names in the diagrams: Luis and Mara (technicians, one phone each), Ana (a third technician), Priya (supervisor), **Firestore** (the event log and the inspection document), **Fold** (`foldInspection`, run by the `onEventCreated` trigger) and **Resolver** (the `resolveConflict` callable). `rN` is the inspection's revision, i.e. how many events the fold had applied.

## In one paragraph

Every answer is an event that records the revision its device had seen (`baseRevision`). The server orders events by receipt time and folds the whole log. A later answer conflicts with another technician's latest answer to the same question when the values differ and the later device had not seen the earlier one (`baseRevision` < the earlier answer's revision). The conflict does not pick a winner: the answer is shown but not scored, and submission is blocked until the technicians agree or a supervisor chooses one candidate, which appends a `resolution` event that the fold applies like any other event.

## 1. An offline answer disagrees

Mara went offline at revision 3. Luis keeps answering online. When Mara reconnects, her queued answers are received after Luis's, carrying `baseRevision` 3.

```mermaid
sequenceDiagram
    participant L as Luis (online)
    participant M as Mara (offline since r3)
    participant F as Firestore
    participant Fo as Fold
    L->>F: hose_ok = yes (base r3)
    F->>Fo: event created
    Fo->>F: r4, answer yes
    L->>F: label_readable = yes (base r4)
    Fo->>F: r5
    Note over M: queues hose_ok = no (base r3),<br/>pressure_bar = 12 (base r3)
    M->>F: reconnect: hose_ok = no (base r3)
    F->>Fo: event created
    Note over Fo: Luis's answer applied at r4,<br/>Mara saw only r3, values differ
    Fo->>F: r6, conflict (ID = Mara's event) open,<br/>openConflicts 1, submitBlockers [open_conflicts]
    M->>F: pressure_bar = 12 (base r3)
    Note over Fo: same value as Luis: no conflict
    Fo->>F: r7, conflict document unchanged (no write)
```

- `answers.hose_ok` shows Mara's *no* (the later answer in server order) with `conflictId`; it is not scored, so a required question makes the preview `incomplete`.
- Agreeing values never conflict, whatever the revisions. Answers given after seeing the other one (`baseRevision` ≥ its revision) just replace it.
- A redelivered trigger, or a confirming rewrite of an event whose acknowledgement was lost, changes nothing: the fold's digest is the same, so neither the inspection nor the conflict document is written.

## 2. A supervisor resolves it

```mermaid
sequenceDiagram
    participant P as Priya (console)
    participant R as Resolver
    participant F as Firestore
    participant Fo as Fold
    P->>F: read conflict (candidates, digest D1)
    P->>R: choose Mara's event, digest D1
    R->>F: tx: marker? none · inspection open · conflict open, digest D1 · candidate known
    R->>F: create resolution event (value no, base r7) + marker resolutions/{conflictId}
    R-->>P: {eventId, value: no, created: true}
    F->>Fo: event created
    Fo->>F: r8, answer no by Priya (scored), conflict resolved,<br/>openConflicts 0, submitBlockers []
    P->>R: same request again (retry)
    R->>F: tx: marker exists, same candidate
    R-->>P: {same eventId, created: false}
```

- The resolver never edits the inspection; the decision is an event in the log, so refolding the log gives the same result.
- The marker is read first, so a retry returns the first decision before and after the fold, and two identical concurrent calls create one event. Choosing the other candidate afterwards is refused as `already_resolved`.
- The fold only applies a resolution that names the conflict open on that question at that point in the log and a candidate with exactly that value; anything else is ignored as `conflict_not_open`.

## 3. The conflict changes while the supervisor looks at it

```mermaid
sequenceDiagram
    participant P as Priya (console)
    participant A as Ana (offline since r1)
    participant F as Firestore
    participant Fo as Fold
    participant R as Resolver
    P->>F: read conflict on pressure_bar: Luis 12, Mara 6, Ana 20 (digest D1)
    A->>F: pressure_bar = 21 (base r1)
    F->>Fo: event created
    Fo->>F: Ana's candidate replaced: 21, digest D2
    P->>R: choose Mara's event, digest D1
    R-->>P: refused: stale_conflict (current digest D2)
    P->>F: reload conflict (D2)
    P->>R: choose Mara's event, digest D2
    R-->>P: created
```

The digest covers the candidates, so the supervisor never decides on a set of answers that is no longer the one on the server. A third technician who disagrees concurrently with a candidate joins the conflict the same way.

## 4. A late device after the decision

Luis's tablet went offline before Priya decided. After the resolution, the resolution is the question's only latest answer.

```mermaid
sequenceDiagram
    participant T as Luis's tablet (offline since r9)
    participant F as Firestore
    participant Fo as Fold
    Note over F: r10: resolution pressure_bar = 6 by Priya
    T->>F: reconnect: pressure_bar = 12 (base r9)
    F->>Fo: event created
    Note over Fo: the tablet never saw the resolution (applied at r10)<br/>and disagrees with it
    Fo->>F: r11, new conflict (ID = tablet's event):<br/>candidates Priya 6, Luis 12 · blocked again
```

- The first conflict stays `resolved`; the new one has its own ID and document.
- A late answer that agrees with the decision, or any answer given after seeing it (`baseRevision` ≥ its revision), opens nothing: it is an ordinary change of answer.

## 5. Two devices reconnect at the same moment

Each new event starts its own fold. The folds run as Firestore transactions that read the whole log, so a fold that commits after another one's events arrived is retried with the newer log; the last fold to commit has seen every event. The result depends only on the log (server order is `receivedAt`, then event ID), never on which fold ran first, and a final redelivered fold reports `unchanged`. Which of the two answers opens the conflict (and so its ID) follows server order; the candidates are the same either way.

## Statuses

| Status | Meaning | Blocks submission | Leaves it |
|---|---|---|---|
| `open` | Candidates disagree and none saw the others | Yes | Candidates agree → `agreed`; supervisor → `resolved` |
| `agreed` | Every candidate now gives the same value | No | Final |
| `resolved` | A supervisor chose a candidate; the resolution event is the answer | No | Final (a later disagreeing answer opens a new conflict) |
| `withdrawn` | The log no longer produces this conflict (concurrent receipt times committed out of order) | No | Final; the document is kept |

## What is not a conflict

| Case | Why |
|---|---|
| Both technicians give the same value | Nothing to decide |
| A technician changes their own answer, on one device or several | Only *other* technicians' latest answers are compared |
| An answer given after the other one was folded and seen | It saw the other answer; it is a deliberate change |
| Notes and signatures | Only `answer` events are compared; every valid note is kept and the latest valid signature counts |
| Answers from unassigned users or with invalid values | Ignored by the fold before conflict detection |

## Tests

| Test | Covers |
|---|---|
| `functions/test/foldConflicts.test.ts` | Detection rules on the pure fold: same value, seen answers, own changes, three technicians, agreement, read order, document writes, redelivery, withdrawal |
| `functions/test/conflictResolution.test.ts` | Resolution events in the fold and the callable's checks with in-memory stores |
| `functions/test/secondDevice.emulator.test.ts` | Sequences 1–5 on the Firestore emulator with the real Admin SDK stores: scripted devices queue answers offline with the revision they saw and reconnect, folds run once per created event, two devices reconnect concurrently. Run with `npm run test:conflicts` (needs Java 21 for the emulator); CI runs it in the rules job |
| `tests/rules/inspections.test.ts` | Who may read conflict documents and that no client writes them or creates `resolution` events |
