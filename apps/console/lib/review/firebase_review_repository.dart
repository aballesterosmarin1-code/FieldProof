import 'package:cloud_firestore/cloud_firestore.dart';

import 'review_repository.dart';

/// Most rows a queue loads; the console says when a queue may be cut off.
const reviewQueueLimit = 200;

/// [ReviewRepository] on Cloud Firestore. Both queries need the composite
/// indexes in `firebase/firestore.indexes.json`.
final class FirebaseReviewRepository implements ReviewRepository {
  FirebaseReviewRepository(this._firestore);

  final FirebaseFirestore _firestore;

  @override
  Stream<List<ReviewItem>> watchSubmitted(String orgId) => _firestore
      .collection('orgs/$orgId/inspections')
      .where('status', isEqualTo: 'submitted')
      .orderBy('submittedAt')
      .limit(reviewQueueLimit)
      .snapshots()
      .map(
        (s) => [for (final doc in s.docs) reviewItemFrom(doc.id, doc.data())],
      );

  @override
  Stream<List<ReviewItem>> watchOpen(String orgId) => _firestore
      .collection('orgs/$orgId/inspections')
      .where('status', whereIn: ['assigned', 'in_progress'])
      .orderBy('dueAt')
      .limit(reviewQueueLimit)
      .snapshots()
      .map(
        (s) => [for (final doc in s.docs) reviewItemFrom(doc.id, doc.data())],
      );
}

DateTime? _time(Object? value) => switch (value) {
  final Timestamp t => t.toDate().toUtc(),
  _ => null,
};

String? _text(Object? value) => value is String ? value : null;

/// Reads a stored inspection; unexpected field types become null or empty.
ReviewItem reviewItemFrom(String id, Map<String, Object?> data) => ReviewItem(
  inspectionId: id,
  assetId: _text(data['assetId']) ?? '',
  templateId: _text(data['templateId']) ?? '',
  templateVersion: switch (data['templateVersion']) {
    final num v => v.toInt(),
    _ => 0,
  },
  status: _text(data['status']) ?? '',
  assignees: [
    for (final uid in data['assignees'] as List? ?? const [])
      if (uid is String) uid,
  ],
  dueAt: _time(data['dueAt']),
  submittedAt: _time(data['submittedAt']),
  submittedBy: _text(data['submittedBy']),
  result: _text(data['result']),
  reinspectionDue: _text(data['reinspectionDue']),
  openConflicts: switch (data['openConflicts']) {
    final num v => v.toInt(),
    _ => 0,
  },
);
