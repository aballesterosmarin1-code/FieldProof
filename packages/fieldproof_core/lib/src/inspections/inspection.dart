import '../inspection_status.dart';

/// An inspection as clients read it: `orgs/{orgId}/inspections/{id}`.
///
/// Created by the `assignInspection` callable; `status` and `revision` are
/// written only by Cloud Functions. Technicians can read the inspections
/// they are assigned to, and nothing else.
final class Inspection {
  const Inspection({
    required this.id,
    required this.assetId,
    required this.siteId,
    required this.templateId,
    required this.templateVersion,
    required this.assignees,
    required this.status,
    required this.dueAt,
    required this.revision,
  });

  /// Reads a stored inspection. Timestamps must already be [DateTime]s (the
  /// Firestore layer converts them). Returns null for a malformed document,
  /// so one bad document never hides the rest of a list.
  static Inspection? fromMap(String id, Map<String, Object?> data) {
    final assetId = data['assetId'];
    final siteId = data['siteId'];
    final templateId = data['templateId'];
    final templateVersion = data['templateVersion'];
    final assignees = data['assignees'];
    final status = data['status'];
    final dueAt = data['dueAt'];
    final revision = data['revision'];
    if (assetId is! String ||
        siteId is! String ||
        templateId is! String ||
        templateVersion is! num ||
        assignees is! List ||
        assignees.any((a) => a is! String) ||
        status is! String ||
        dueAt is! DateTime ||
        revision is! num) {
      return null;
    }
    final InspectionStatus parsedStatus;
    try {
      parsedStatus = InspectionStatus.fromWire(status);
    } on FormatException {
      return null;
    }
    return Inspection(
      id: id,
      assetId: assetId,
      siteId: siteId,
      templateId: templateId,
      templateVersion: templateVersion.toInt(),
      assignees: List.unmodifiable(assignees.cast<String>()),
      status: parsedStatus,
      dueAt: dueAt.toUtc(),
      revision: revision.toInt(),
    );
  }

  final String id;
  final String assetId;
  final String siteId;
  final String templateId;

  /// The published template version the inspection was assigned with. It
  /// never changes, even if newer versions are published later.
  final int templateVersion;

  /// UIDs of the technicians who may work on it.
  final List<String> assignees;
  final InspectionStatus status;

  /// Deadline, as an instant.
  final DateTime dueAt;

  /// Server revision: how many event batches the server has folded. Sent
  /// back as `baseRevision` on every event.
  final int revision;

  bool isAssignedTo(String uid) => assignees.contains(uid);

  /// Whether the deadline has passed and the inspection is still open.
  bool isOverdue(DateTime now) =>
      status.acceptsAnswers && now.toUtc().isAfter(dueAt);
}

/// A technician's assignments in working order: open ones first (earliest
/// deadline first, overdue at the top), then the ones already submitted or
/// approved, most recent deadline first. Ties are broken by ID so the order
/// is stable.
List<Inspection> sortAssignments(Iterable<Inspection> inspections) {
  final open = [
    for (final i in inspections)
      if (i.status.acceptsAnswers) i,
  ];
  final closed = [
    for (final i in inspections)
      if (!i.status.acceptsAnswers) i,
  ];
  int byDue(Inspection a, Inspection b) {
    final c = a.dueAt.compareTo(b.dueAt);
    return c != 0 ? c : a.id.compareTo(b.id);
  }

  open.sort(byDue);
  closed.sort((a, b) => byDue(b, a));
  return [...open, ...closed];
}
