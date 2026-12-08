import '../inspections/inspection_event.dart';

/// Thrown by an event write that the server refused for good (rules or
/// validation); sending it again cannot succeed. Any other error is treated
/// as temporary and the write stays queued.
final class EventRefusedException implements Exception {
  const EventRefusedException(this.code);

  /// Short machine-readable reason, e.g. `permission-denied`.
  final String code;

  @override
  String toString() => 'EventRefusedException: $code';
}

/// State of a write in the device's local queue. Confirmed writes leave the
/// queue, so only these two remain.
enum PendingState {
  /// Not confirmed by the server yet (offline, in flight, or failed for a
  /// reason that may pass).
  waiting,

  /// Refused by the server; kept until the technician dismisses it so the
  /// change is not lost silently.
  refused,
}

/// One event write in the local queue.
final class PendingWrite {
  const PendingWrite({
    required this.seq,
    required this.orgId,
    required this.inspectionId,
    required this.draft,
    required this.state,
    required this.attempts,
    required this.queuedAt,
    this.lastAttemptAt,
    this.error,
  });

  /// Local insertion order. Queue order never depends on the device clock.
  final int seq;
  final String orgId;
  final String inspectionId;
  final InspectionEventDraft draft;
  final PendingState state;

  /// Number of times the write was handed to Firestore.
  final int attempts;

  /// Device time when it was queued (display only).
  final DateTime queuedAt;
  final DateTime? lastAttemptAt;

  /// Refusal code, or the last temporary error's type.
  final String? error;
}

/// Durable storage for [PendingWrite]s and the install ID. Implemented with
/// SQLite in the mobile app and in memory for tests.
///
/// Methods are synchronous: the store is local and small.
abstract interface class SyncQueueStore {
  /// Random ID of this app install, created on first use and kept until
  /// the app's data is cleared. Used as the events' `deviceId`.
  String get installId;

  /// Every queued write in [PendingWrite.seq] order.
  List<PendingWrite> all();

  /// Queues [draft]; queuing the same event ID again returns the existing
  /// entry unchanged.
  PendingWrite enqueue(
    String orgId,
    String inspectionId,
    InspectionEventDraft draft,
    DateTime now,
  );

  /// Records that the write was handed to Firestore once more.
  void markAttempt(int seq, DateTime now);

  /// Records a temporary error of the last attempt; the write stays waiting.
  void markFailed(int seq, String error);

  /// The server has the event: the entry leaves the queue.
  void markConfirmed(int seq, DateTime now);

  /// The server refused the event for good.
  void markRefused(int seq, String code, DateTime now);

  /// Removes a refused entry the technician has seen.
  void dismiss(int seq);

  /// Device time of the last confirmation, if any.
  DateTime? get lastConfirmedAt;
}

/// [SyncQueueStore] in memory, for tests and previews.
final class MemorySyncQueueStore implements SyncQueueStore {
  MemorySyncQueueStore({this.installId = 'install-test'});

  @override
  final String installId;

  final List<PendingWrite> _entries = [];
  int _nextSeq = 1;

  @override
  DateTime? lastConfirmedAt;

  @override
  List<PendingWrite> all() => List.unmodifiable(_entries);

  @override
  PendingWrite enqueue(
    String orgId,
    String inspectionId,
    InspectionEventDraft draft,
    DateTime now,
  ) {
    for (final e in _entries) {
      if (e.draft.id == draft.id) return e;
    }
    final entry = PendingWrite(
      seq: _nextSeq++,
      orgId: orgId,
      inspectionId: inspectionId,
      draft: draft,
      state: PendingState.waiting,
      attempts: 0,
      queuedAt: now.toUtc(),
    );
    _entries.add(entry);
    return entry;
  }

  void _replace(int seq, PendingWrite Function(PendingWrite) change) {
    final i = _entries.indexWhere((e) => e.seq == seq);
    if (i >= 0) _entries[i] = change(_entries[i]);
  }

  @override
  void markAttempt(int seq, DateTime now) => _replace(
    seq,
    (e) => PendingWrite(
      seq: e.seq,
      orgId: e.orgId,
      inspectionId: e.inspectionId,
      draft: e.draft,
      state: e.state,
      attempts: e.attempts + 1,
      queuedAt: e.queuedAt,
      lastAttemptAt: now.toUtc(),
      error: e.error,
    ),
  );

  @override
  void markFailed(int seq, String error) => _replace(
    seq,
    (e) => PendingWrite(
      seq: e.seq,
      orgId: e.orgId,
      inspectionId: e.inspectionId,
      draft: e.draft,
      state: e.state,
      attempts: e.attempts,
      queuedAt: e.queuedAt,
      lastAttemptAt: e.lastAttemptAt,
      error: error,
    ),
  );

  @override
  void markConfirmed(int seq, DateTime now) {
    _entries.removeWhere((e) => e.seq == seq);
    lastConfirmedAt = now.toUtc();
  }

  @override
  void markRefused(int seq, String code, DateTime now) => _replace(
    seq,
    (e) => PendingWrite(
      seq: e.seq,
      orgId: e.orgId,
      inspectionId: e.inspectionId,
      draft: e.draft,
      state: PendingState.refused,
      attempts: e.attempts,
      queuedAt: e.queuedAt,
      lastAttemptAt: now.toUtc(),
      error: code,
    ),
  );

  @override
  void dismiss(int seq) => _entries.removeWhere(
    (e) => e.seq == seq && e.state == PendingState.refused,
  );
}

/// What the sync status screen and the offline banner show.
final class SyncSummary {
  const SyncSummary({
    required this.online,
    required this.waiting,
    required this.refused,
    required this.oldestWaiting,
    required this.lastConfirmedAt,
  });

  /// Summarises [entries] at device time [now]. Ages are clamped at zero,
  /// so a device clock set back after queuing never shows negative times.
  factory SyncSummary.of(
    List<PendingWrite> entries, {
    required bool online,
    required DateTime now,
    DateTime? lastConfirmedAt,
  }) {
    var waiting = 0;
    var refused = 0;
    DateTime? oldest;
    for (final e in entries) {
      switch (e.state) {
        case PendingState.waiting:
          waiting++;
          // The first queued write by seq, not by clock.
          oldest ??= e.queuedAt;
        case PendingState.refused:
          refused++;
      }
    }
    Duration? age;
    if (oldest != null) {
      age = now.toUtc().difference(oldest);
      if (age.isNegative) age = Duration.zero;
    }
    return SyncSummary(
      online: online,
      waiting: waiting,
      refused: refused,
      oldestWaiting: age,
      lastConfirmedAt: lastConfirmedAt,
    );
  }

  /// Whether Firestore currently reaches the server.
  final bool online;
  final int waiting;
  final int refused;

  /// How long the oldest waiting write has been queued.
  final Duration? oldestWaiting;
  final DateTime? lastConfirmedAt;

  /// Everything this device wrote is on the server.
  bool get allSynced => waiting == 0 && refused == 0;
}

/// A short age like "just now", "4 min", "2 h", "3 days".
String describeAge(Duration age) {
  if (age.isNegative || age < const Duration(minutes: 1)) return 'just now';
  if (age < const Duration(hours: 1)) return '${age.inMinutes} min';
  if (age < const Duration(days: 1)) return '${age.inHours} h';
  final days = age.inDays;
  return days == 1 ? '1 day' : '$days days';
}
