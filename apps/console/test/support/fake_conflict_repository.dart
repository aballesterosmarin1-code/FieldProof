import 'dart:async';

import 'package:fieldproof_console/conflicts/conflict_repository.dart';

/// In-memory [ConflictRepository] with the callable's rules: a stale digest
/// is refused, a second, different decision is refused, a retry of the same
/// one returns false. With [foldImmediately] the conflict leaves the open
/// list as soon as it is decided, as the server's fold would.
final class FakeConflictRepository implements ConflictRepository {
  final Map<String, InspectionWithConflicts> inspections = {};

  /// Open conflicts by inspection ID.
  final Map<String, List<OpenConflict>> conflicts = {};

  /// Decisions by conflict ID: the chosen candidate's event ID.
  final Map<String, String> decisions = {};
  final List<({String conflictId, String candidateEventId})> calls = [];
  bool foldImmediately = false;

  /// When set, the next [resolve] throws it instead.
  ResolveRefused? nextRefusal;

  final _changes = StreamController<void>.broadcast();

  void seed(InspectionWithConflicts inspection, List<OpenConflict> open) {
    inspections[inspection.inspectionId] = inspection;
    conflicts[inspection.inspectionId] = open;
    _changes.add(null);
  }

  /// Replaces one conflict, as the fold does when a technician joins it.
  void replace(String inspectionId, OpenConflict conflict) {
    conflicts[inspectionId] = [
      for (final c in conflicts[inspectionId]!)
        c.conflictId == conflict.conflictId ? conflict : c,
    ];
    _changes.add(null);
  }

  List<InspectionWithConflicts> _withConflicts() => [
    for (final i in inspections.values)
      if ((conflicts[i.inspectionId] ?? const []).isNotEmpty) i,
  ];

  @override
  Stream<List<InspectionWithConflicts>> watchInspectionsWithConflicts(
    String orgId,
  ) async* {
    yield _withConflicts();
    await for (final _ in _changes.stream) {
      yield _withConflicts();
    }
  }

  @override
  Stream<List<OpenConflict>> watchOpenConflicts(
    String orgId,
    String inspectionId,
  ) async* {
    yield List.of(conflicts[inspectionId] ?? const []);
    await for (final _ in _changes.stream) {
      yield List.of(conflicts[inspectionId] ?? const []);
    }
  }

  @override
  Future<bool> resolve({
    required String inspectionId,
    required OpenConflict conflict,
    required ConflictCandidate candidate,
  }) async {
    calls.add((
      conflictId: conflict.conflictId,
      candidateEventId: candidate.eventId,
    ));
    final refusal = nextRefusal;
    if (refusal != null) {
      nextRefusal = null;
      throw refusal;
    }
    final decided = decisions[conflict.conflictId];
    if (decided != null) {
      if (decided == candidate.eventId) return false;
      throw const ResolveRefused(
        ResolveRefusalReason.alreadyResolved,
        'This conflict was already resolved.',
      );
    }
    final stored = conflicts[inspectionId]
        ?.where((c) => c.conflictId == conflict.conflictId)
        .firstOrNull;
    if (stored == null) {
      throw const ResolveRefused(
        ResolveRefusalReason.conflictNotOpen,
        'This conflict is resolved.',
      );
    }
    if (stored.digest != conflict.digest) {
      throw const ResolveRefused(
        ResolveRefusalReason.staleConflict,
        'The answers changed since you opened this conflict.',
      );
    }
    decisions[conflict.conflictId] = candidate.eventId;
    if (foldImmediately) {
      conflicts[inspectionId] = [
        for (final c in conflicts[inspectionId]!)
          if (c.conflictId != conflict.conflictId) c,
      ];
      _changes.add(null);
    }
    return true;
  }
}
