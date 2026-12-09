import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One technician's side of a conflict: their latest answer to the question,
/// as the fold stored it in `inspections/{id}/conflicts/{conflictId}`.
final class ConflictCandidate {
  const ConflictCandidate({
    required this.eventId,
    required this.authorUid,
    required this.deviceId,
    required this.value,
    required this.revision,
    required this.baseRevision,
    required this.receivedAt,
  });

  final String eventId;
  final String authorUid;
  final String? deviceId;

  /// `bool`, `num` or `String`, as answered.
  final Object value;

  /// Revision at which the answer was applied.
  final int revision;

  /// Revision the device had seen when the answer was given.
  final int baseRevision;

  /// Server receipt time, or null if the stored value is not a valid instant.
  final DateTime? receivedAt;
}

/// An open answer conflict on one question of an inspection.
final class OpenConflict {
  const OpenConflict({
    required this.conflictId,
    required this.questionId,
    required this.digest,
    required this.openedAtRevision,
    required this.candidates,
  });

  final String conflictId;
  final String questionId;

  /// Sent back with a decision, so a conflict that changed meanwhile is
  /// refused instead of decided on answers nobody saw.
  final String digest;
  final int openedAtRevision;

  /// In the order the answers were applied.
  final List<ConflictCandidate> candidates;
}

/// An inspection with at least one open conflict.
final class InspectionWithConflicts {
  const InspectionWithConflicts({
    required this.inspectionId,
    required this.assetId,
    required this.templateId,
    required this.templateVersion,
    required this.assignees,
    required this.openConflicts,
  });

  final String inspectionId;
  final String assetId;
  final String templateId;
  final int templateVersion;
  final List<String> assignees;
  final int openConflicts;
}

/// Why the server refused a decision (`details.reason` of `resolveConflict`).
enum ResolveRefusalReason {
  /// The answers changed since the resolver showed them.
  staleConflict('stale_conflict'),

  /// Someone already chose another answer.
  alreadyResolved('already_resolved'),

  /// The conflict was settled (agreed or resolved) or withdrawn meanwhile.
  conflictNotOpen('conflict_not_open'),
  conflictNotFound('conflict_not_found'),

  /// The inspection was submitted or closed meanwhile.
  inspectionClosed('inspection_closed'),
  inspectionNotFound('inspection_not_found'),
  unknownCandidate('unknown_candidate'),

  /// Any other refusal (permissions, network, server error).
  other('other');

  const ResolveRefusalReason(this.wireName);

  final String wireName;

  static ResolveRefusalReason fromWire(Object? wireName) => values.firstWhere(
    (r) => r.wireName == wireName,
    orElse: () => ResolveRefusalReason.other,
  );

  /// What the supervisor should know, in plain words.
  String get explanation => switch (this) {
    staleConflict =>
      'The answers changed since you opened this conflict. Check the '
          'updated answers and choose again.',
    alreadyResolved =>
      'Someone else already resolved this conflict with another answer.',
    conflictNotOpen ||
    conflictNotFound => 'This conflict is no longer open; nothing was changed.',
    inspectionClosed ||
    inspectionNotFound => 'This inspection is no longer open for changes.',
    unknownCandidate => 'That answer is not part of this conflict.',
    other =>
      'The decision could not be saved. Check your connection and try again.',
  };
}

/// A refused decision. Nothing was stored.
final class ResolveRefused implements Exception {
  const ResolveRefused(this.reason, this.message);

  final ResolveRefusalReason reason;
  final String message;

  @override
  String toString() => 'ResolveRefused(${reason.wireName}): $message';
}

/// Answer conflicts of one org. Reads come from Firestore (supervisors and
/// admins may read them under the security rules); decisions go through
/// the `resolveConflict` callable, which appends a resolution event that
/// the fold then applies.
abstract interface class ConflictRepository {
  /// Inspections with open conflicts, most conflicts first.
  Stream<List<InspectionWithConflicts>> watchInspectionsWithConflicts(
    String orgId,
  );

  /// The open conflicts of one inspection, in the order they were opened.
  Stream<List<OpenConflict>> watchOpenConflicts(
    String orgId,
    String inspectionId,
  );

  /// Chooses one candidate's answer. Returns false when the same decision
  /// had already been recorded (a retry). Throws [ResolveRefused].
  Future<bool> resolve({
    required String inspectionId,
    required OpenConflict conflict,
    required ConflictCandidate candidate,
  });
}

/// Overridden in `main.dart` with the Firebase implementation and in tests
/// with a fake.
final conflictRepositoryProvider = Provider<ConflictRepository>(
  (ref) => throw UnimplementedError('conflictRepositoryProvider not set'),
);
