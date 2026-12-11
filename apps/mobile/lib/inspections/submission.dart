import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The server's answer to a successful submission.
final class SubmitResult {
  const SubmitResult({
    required this.result,
    required this.reinspectionDue,
    required this.created,
  });

  /// `pass`, `pass_with_findings` or `fail`: the server's score.
  final String result;

  /// Org-local date of the next inspection, if the template sets one.
  final String? reinspectionDue;

  /// False when the inspection had already been submitted (a retry).
  final bool created;
}

/// Why `submitInspection` refused (`details.reason`), or why it could not
/// be reached.
enum SubmitRefusalReason {
  staleRevision('stale_revision'),
  openConflicts('open_conflicts'),
  incomplete('incomplete'),
  alreadySubmitted('already_submitted'),
  inspectionClosed('inspection_closed'),
  inspectionNotFound('inspection_not_found'),
  templateUnavailable('template_unavailable'),

  /// No connection: submitting needs the server.
  offline('offline'),

  /// Anything else (permissions, server error).
  other('other');

  const SubmitRefusalReason(this.wireName);

  final String wireName;

  static SubmitRefusalReason fromWire(Object? wireName) => values.firstWhere(
    (r) => r.wireName == wireName,
    orElse: () => SubmitRefusalReason.other,
  );

  /// What the technician should do, in plain words.
  String get explanation => switch (this) {
    staleRevision =>
      'New answers reached the server since you checked this inspection. '
          'Review them, then submit again.',
    openConflicts =>
      'Another technician gave a different answer to a question. A '
          'supervisor must choose one before you can submit.',
    incomplete => 'Some required answers or photos are missing.',
    alreadySubmitted => 'This inspection was already submitted.',
    inspectionClosed => 'This inspection can no longer be submitted.',
    inspectionNotFound => 'This inspection is no longer assigned to you.',
    templateUnavailable =>
      'The checklist of this inspection cannot be loaded on the server. '
          'Tell your supervisor.',
    offline =>
      'Submitting needs a connection. Your answers are saved; submit when '
          'you are back online.',
    other => 'The inspection could not be submitted. Try again later.',
  };
}

/// A refused submission. Nothing changed on the server.
final class SubmitRefused implements Exception {
  const SubmitRefused(
    this.reason, {
    this.missingRequired = const [],
    this.missingPhotos = const [],
  });

  final SubmitRefusalReason reason;

  /// Question IDs, set for [SubmitRefusalReason.incomplete].
  final List<String> missingRequired;
  final List<String> missingPhotos;

  @override
  String toString() => 'SubmitRefused(${reason.wireName})';
}

/// Submits inspections through the `submitInspection` callable, which
/// re-checks everything on the server. Throws [SubmitRefused].
abstract interface class SubmissionService {
  /// [revision] is the inspection revision the technician reviewed.
  Future<SubmitResult> submit({
    required String inspectionId,
    required int revision,
  });
}

/// Overridden in `main.dart` with the Firebase implementation and in tests
/// with a fake. Read only when the technician submits.
final submissionServiceProvider = Provider<SubmissionService>(
  (ref) => throw UnimplementedError('submissionServiceProvider not set'),
  name: 'submissionServiceProvider',
);
