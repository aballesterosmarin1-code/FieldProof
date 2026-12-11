import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One inspection in the supervisor review queue, as the functions stored
/// it. Only IDs, dates and outcomes: answers stay on the inspection page.
final class ReviewItem {
  const ReviewItem({
    required this.inspectionId,
    required this.assetId,
    required this.templateId,
    required this.templateVersion,
    required this.status,
    required this.assignees,
    required this.dueAt,
    this.submittedAt,
    this.submittedBy,
    this.result,
    this.reinspectionDue,
    this.openConflicts = 0,
  });

  final String inspectionId;
  final String assetId;
  final String templateId;
  final int templateVersion;

  /// Wire name: `assigned`, `in_progress`, `submitted`, `approved`.
  final String status;
  final List<String> assignees;
  final DateTime? dueAt;

  /// Set once `submitInspection` accepted the inspection.
  final DateTime? submittedAt;
  final String? submittedBy;

  /// Authoritative result once submitted (`pass`, `pass_with_findings`,
  /// `fail`); the preview before that.
  final String? result;

  /// Org-local date (`YYYY-MM-DD`) of the next inspection, once submitted.
  final String? reinspectionDue;
  final int openConflicts;

  bool get isOpen => status == 'assigned' || status == 'in_progress';
}

/// Queue "Overdue": open inspections whose due time has passed at [now],
/// most overdue first. Submitted inspections are never overdue.
List<ReviewItem> overdueItems(Iterable<ReviewItem> open, DateTime now) {
  final list = [
    for (final item in open)
      if (item.isOpen && item.dueAt != null && item.dueAt!.isBefore(now)) item,
  ];
  list.sort((a, b) {
    final c = a.dueAt!.compareTo(b.dueAt!);
    return c != 0 ? c : a.inspectionId.compareTo(b.inspectionId);
  });
  return list;
}

/// Queue "Submitted": waiting for review, oldest submission first so
/// nothing waits forever; unknown times last.
List<ReviewItem> sortSubmitted(Iterable<ReviewItem> submitted) {
  final list = [
    for (final item in submitted)
      if (item.status == 'submitted') item,
  ];
  list.sort((a, b) {
    final at = a.submittedAt, bt = b.submittedAt;
    if (at != null && bt != null && at != bt) return at.compareTo(bt);
    if ((at == null) != (bt == null)) return at == null ? 1 : -1;
    return a.inspectionId.compareTo(b.inspectionId);
  });
  return list;
}

/// `"overdue by 3 days"`, `"overdue by 5 hours"`, `"overdue by 12 minutes"`.
String overdueBy(DateTime dueAt, DateTime now) {
  final late = now.difference(dueAt);
  String unit(int n, String word) => n == 1 ? '1 $word' : '$n ${word}s';
  if (late.inDays >= 1) return 'overdue by ${unit(late.inDays, 'day')}';
  if (late.inHours >= 1) return 'overdue by ${unit(late.inHours, 'hour')}';
  return 'overdue by ${unit(late.inMinutes < 1 ? 1 : late.inMinutes, 'minute')}';
}

/// Plain-language inspection result.
String resultLabel(String? wireName) => switch (wireName) {
  'pass' => 'Pass',
  'pass_with_findings' => 'Pass with findings',
  'fail' => 'Fail',
  'incomplete' => 'Incomplete',
  null => 'No result',
  _ => wireName,
};

/// Read-only queries behind the review queue. Supervisors and admins may
/// read every inspection of their org under the security rules.
abstract interface class ReviewRepository {
  /// Inspections with status `submitted`.
  Stream<List<ReviewItem>> watchSubmitted(String orgId);

  /// Open inspections (`assigned`, `in_progress`), earliest due first.
  Stream<List<ReviewItem>> watchOpen(String orgId);
}

/// Overridden in `main.dart` with the Firebase implementation and in tests
/// with a fake.
final reviewRepositoryProvider = Provider<ReviewRepository>(
  (ref) => throw UnimplementedError('reviewRepositoryProvider not set'),
);

/// The clock the Overdue queue compares due times with.
final reviewClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

final submittedInspectionsProvider = StreamProvider.autoDispose
    .family<List<ReviewItem>, String>(
      (ref, orgId) => ref
          .watch(reviewRepositoryProvider)
          .watchSubmitted(orgId)
          .map(sortSubmitted),
    );

final openInspectionsProvider = StreamProvider.autoDispose
    .family<List<ReviewItem>, String>(
      (ref, orgId) => ref.watch(reviewRepositoryProvider).watchOpen(orgId),
    );
