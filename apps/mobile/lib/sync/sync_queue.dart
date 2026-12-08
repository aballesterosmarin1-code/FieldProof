import 'dart:async';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../inspections/inspection_repository.dart';

/// The device's durable queue. Overridden in `main.dart` with the SQLite
/// store and in tests with [MemorySyncQueueStore].
final syncQueueStoreProvider = Provider<SyncQueueStore>(
  (ref) => throw UnimplementedError('syncQueueStoreProvider not set'),
  name: 'syncQueueStoreProvider',
);

/// How one queued write ended for now.
enum QueuedWriteResult {
  /// The server has the event (stored now or confirmed as already stored).
  confirmed,

  /// The server refused it; it stays in the queue as refused.
  refused,

  /// A temporary error; it stays waiting and is sent again by
  /// [SyncQueue.resume].
  retryLater,
}

/// Every write still in the local queue, in queue order.
final syncQueueProvider = NotifierProvider<SyncQueue, List<PendingWrite>>(
  SyncQueue.new,
  name: 'syncQueueProvider',
);

/// Sends event writes through the [InspectionRepository] and records each
/// one in the local queue first, so a write survives the app being killed
/// before the server acknowledged it.
///
/// On the next start [resume] sends every waiting write again. That is
/// safe because writes are idempotent (`docs/sync/protocol.md`): a write
/// the server already has ends as [EventWriteOutcome.alreadyStored].
class SyncQueue extends Notifier<List<PendingWrite>> {
  /// Sends in progress by queue `seq`, so a write is never sent twice at
  /// once (Firestore keeps an offline write pending until it reconnects).
  final Map<int, Future<QueuedWriteResult>> _inFlight = {};

  SyncQueueStore get _store => ref.read(syncQueueStoreProvider);

  @override
  List<PendingWrite> build() => ref.watch(syncQueueStoreProvider).all();

  void _refresh() {
    if (ref.mounted) state = _store.all();
  }

  /// Whether [entry] is being sent right now.
  bool isSending(PendingWrite entry) => _inFlight.containsKey(entry.seq);

  /// Queues [draft] and sends it. Completes when the server confirmed or
  /// refused it, or a temporary error occurred; offline that is only once
  /// the device is back online, so callers must not wait on it in the UI.
  Future<QueuedWriteResult> submit(
    String orgId,
    String inspectionId,
    InspectionEventDraft draft,
  ) {
    final now = ref.read(clockProvider)();
    final entry = _store.enqueue(orgId, inspectionId, draft, now);
    _refresh();
    if (entry.state == PendingState.refused) {
      return Future.value(QueuedWriteResult.refused);
    }
    return _send(entry);
  }

  /// Sends every waiting write of [uid] in [orgId] that is not already in
  /// flight, in queue order. Called when the app starts, when the
  /// connection returns and from the sync status screen.
  void resume({required String orgId, required String uid}) {
    for (final entry in _store.all()) {
      if (entry.state == PendingState.waiting &&
          entry.orgId == orgId &&
          entry.draft.authorUid == uid) {
        unawaited(_send(entry));
      }
    }
  }

  /// Removes a refused write the technician has seen.
  void dismiss(PendingWrite entry) {
    _store.dismiss(entry.seq);
    _refresh();
  }

  Future<QueuedWriteResult> _send(PendingWrite entry) =>
      _inFlight[entry.seq] ??= _attempt(entry).whenComplete(() {
        _inFlight.remove(entry.seq);
        _refresh();
      });

  Future<QueuedWriteResult> _attempt(PendingWrite entry) async {
    final store = _store;
    final repository = ref.read(inspectionRepositoryProvider);
    final clock = ref.read(clockProvider);
    store.markAttempt(entry.seq, clock());
    _refresh();
    try {
      await repository.appendEvent(
        entry.orgId,
        entry.inspectionId,
        entry.draft,
      );
      store.markConfirmed(entry.seq, clock());
      return QueuedWriteResult.confirmed;
    } on EventRefusedException catch (e) {
      store.markRefused(entry.seq, e.code, clock());
      return QueuedWriteResult.refused;
    } on Object catch (e) {
      // Only the error's type is kept: messages can contain user data.
      store.markFailed(entry.seq, e.runtimeType.toString());
      return QueuedWriteResult.retryLater;
    }
  }
}

/// Whether Firestore currently reaches the server, for [orgId]/[uid].
final connectionProvider = StreamProvider.autoDispose
    .family<bool, (String, String)>(
      (ref, key) => ref
          .watch(inspectionRepositoryProvider)
          .watchConnection(key.$1, key.$2)
          .distinct(),
      name: 'connectionProvider',
    );

/// The current user's queued writes (another account's writes on a shared
/// device are neither shown nor sent).
List<PendingWrite> writesOf(
  List<PendingWrite> entries, {
  required String orgId,
  required String uid,
}) => [
  for (final e in entries)
    if (e.orgId == orgId && e.draft.authorUid == uid) e,
];
