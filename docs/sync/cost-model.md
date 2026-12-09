# Read and write cost model

What one inspection costs in Firestore document reads and writes, where those operations come from and how they grow. Firestore bills per document read, written and deleted, so these counts are what the [sync protocol](protocol.md) costs to run. Prices change and differ per region; multiply the counts by the current rates of the project's location.

Billing rules used here (Firestore pricing):

- Every document a get or query returns is one read. A get of a missing document and a query that returns nothing are still one read each.
- Every committed create, set or update is one write. A write the rules refuse is not billed.
- Each `get()`/`exists()` a security rule evaluates is one read, counted once per document per request.
- A listener pays one read per document in its first result, then one per document added or changed. If it has been disconnected for more than 30 minutes, it pays its whole result again when it reconnects.
- Reads served from the device's offline cache are free.

## Notation

| Symbol | Meaning |
|---|---|
| *n* | Events in the inspection (answers, notes, signature) |
| *A* | Assets in the org (the technician app caches all of them for QR lookups) |
| *J* | Inspections assigned to the technician |

## Measured: the fold

`foldInspection` (`functions/src/fold/foldInspection.ts`) runs once per event creation and reads, in one transaction:

| Document | Reads |
|---|---|
| The inspection | 1 |
| The template version it pins | 1 |
| The org (time zone) | 1 |
| The event log | *k* (the events stored so far, at least 1) |

It writes the inspection once, and only when the folded result changed (the digest differs), plus one write per [conflict document](protocol.md#conflicts) whose content changed (none when technicians do not answer the same question concurrently). So a fold without new conflicts costs **3 + *k* reads** and **0 or 1 writes**; the conflict summary lives on the inspection, so knowing which conflict documents changed costs no reads.

The table below is measured by `functions/test/foldCost.test.ts`, which runs the real `foldInspection` against a counting store and compares every number with this table. Events are a complete extinguisher run: 5 answers and a signature for 6 events, plus notes for longer runs.

<!-- fold-cost:start -->
| Scenario | Events | Fold runs | Reads | Writes |
|---|---|---|---|---|
| Online, one trigger per event (`online`) | 6 | 6 | 39 | 6 |
| Every trigger delivered twice (`redelivered`) | 6 | 12 | 78 | 6 |
| Offline session flushed at once (`offline`) | 6 | 6 | 54 | 1 |
| Long inspection online (`online`) | 50 | 50 | 1425 | 50 |
| Long inspection flushed at once (`offline`) | 50 | 50 | 2650 | 1 |
<!-- fold-cost:end -->

Formulas (also checked by the test for 1 to 60 events):

- **Online**, each event folded before the next arrives: reads = 3*n* + *n*(*n*+1)/2, writes = *n*.
- **Offline flush**, all *n* events stored before the first trigger runs: reads = *n*(3 + *n*), writes = 1. Every trigger reads the complete log; only the first changes the digest.
- **Redelivery** adds 3 + *k* reads and no write per extra delivery.
- **Contention**: two folds of the same inspection running at once make one transaction retry, which repeats its reads. That only happens when events arrive within the same second or so, as in an offline flush.

Reads grow with the square of the log because every fold reads the whole log. That keeps the fold simple and makes it order-independent (see [server order and the fold](protocol.md#server-order-and-the-fold)), and it is cheap for checklists: a typical inspection has 5–20 events, i.e. 30–270 fold reads. At 50 events a fold run reads 53 documents; at a few hundred events (long checklists with many notes) the fold should become incremental (fold from the stored state and only the events after `fold.lastEventId`, falling back to a full fold when an event arrives out of order). That is not needed for the current templates.

## Estimated: the device and the rules

These follow from the queries in `apps/mobile/lib/inspections/firebase_inspection_repository.dart`, the rules in `firebase/firestore.rules` and the billing rules above. They are not measured: the emulator does not report billed operations.

| Operation | When | Reads | Writes |
|---|---|---|---|
| `assignInspection` | Once per inspection | 3 (inspection, asset, template version) or 4 when the latest version is looked up; a replay reads 1 | 1 |
| Event create | Per event | 1 (rules `get()` of the inspection) | 1 |
| Confirming rewrite (lost acknowledgement) | Rare | 1 (rules) | 1 |
| Rewrite refused by the rules (event missing or different) | Rare | 1 (rules) | 0 |
| Fold | Per event | 3 + *k* (above) | 0–1 |
| Assignments listener | App start / reconnect after 30 min | *J* | – |
| | Per fold write while the app is open | 1 | – |
| Events listener (runner open) | Opening the runner | *k* | – |
| | Per event acknowledged (`receivedAt` arrives) | 1 | – |
| Template version `get` | First opening of a template version | 1 (then cached) | – |
| Assets listener (QR lookup) | App start / reconnect after 30 min | *A* | – |

The app's own sync queue (`sync_queue.sqlite`) is local and costs nothing; replaying it after a restart sends each waiting event once more, which is a create (if the server never had it) or a confirming rewrite.

### One inspection, end to end

One technician, runner open, online, *n* events, *A* assets cached at app start:

| Source | Reads | Writes |
|---|---|---|
| Assignment | 4 | 1 |
| Event creates (rules) | *n* | *n* |
| Folds | 3*n* + *n*(*n*+1)/2 | *n* |
| Listeners (acknowledgements + fold updates) | 2*n* | – |
| **Total** | **4 + 6*n* + *n*(*n*+1)/2** | **1 + 2*n*** |

For the extinguisher check (*n* = 6): 61 reads and 13 writes. After an offline session flushed at once the folds read *n*(3 + *n*) instead and write once, and the assignments listener sees one update: 5 + 2*n* + *n*(3 + *n*) reads and *n* + 2 writes (71 reads and 8 writes for *n* = 6).

The largest fixed cost is the assets listener: *A* reads every time the app starts cold or reconnects after 30 minutes. With the synthetic seed (200 assets in Acme, 100 in Globex) a single cold start of the Acme app costs as much as three extinguisher inspections. Narrowing it to the technician's sites, or looking assets up one by one by QR token while online, is the first optimisation if costs matter.

## Keeping this page true

- `functions/test/foldCost.test.ts` fails when the fold's reads or writes change without this page.
- A change to the device's queries or the rules' `get()` calls needs the estimate tables updated in the same commit.
