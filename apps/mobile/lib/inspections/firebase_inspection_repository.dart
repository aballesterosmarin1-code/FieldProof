import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fieldproof_core/fieldproof_core.dart';

import 'inspection_repository.dart';

/// [InspectionRepository] on Cloud Firestore, with offline persistence.
final class FirebaseInspectionRepository implements InspectionRepository {
  FirebaseInspectionRepository(this._firestore);

  final FirebaseFirestore _firestore;

  /// Firestore timestamps as [DateTime]s; pending server timestamps are
  /// null (the default `ServerTimestampBehavior.none`).
  static Map<String, Object?> _plain(Map<String, dynamic> data) => {
    for (final entry in data.entries)
      entry.key: switch (entry.value) {
        Timestamp t => t.toDate().toUtc(),
        final Object? other => other,
      },
  };

  @override
  Stream<List<Inspection>> watchAssignments(String orgId, String uid) =>
      _firestore
          .collection('orgs/$orgId/inspections')
          // The rules only allow technicians this query.
          .where('assignees', arrayContains: uid)
          .snapshots()
          .map(
            (snapshot) => [
              for (final doc in snapshot.docs)
                ?Inspection.fromMap(doc.id, _plain(doc.data())),
            ],
          );

  @override
  Stream<List<AssetRecord>> watchAssets(String orgId) => _firestore
      .collection('orgs/$orgId/assets')
      .snapshots()
      .map(
        (snapshot) => [
          for (final doc in snapshot.docs)
            ?AssetRecord.fromMap(doc.id, doc.data()),
        ],
      );

  @override
  Future<TemplateVersion> loadTemplate(
    String orgId,
    String templateId,
    int version,
  ) async {
    final snapshot = await _firestore
        .doc('orgs/$orgId/templates/$templateId/versions/$version')
        .get();
    final data = snapshot.data();
    if (data == null) {
      throw StateError('Template $templateId v$version is not available.');
    }
    final json = {...data}
      ..remove('publishedAt')
      ..remove('publishedBy');
    return TemplateVersion.fromJson(json);
  }

  @override
  Stream<List<StoredEvent>> watchEvents(String orgId, String inspectionId) =>
      _firestore
          .collection('orgs/$orgId/inspections/$inspectionId/events')
          .snapshots(includeMetadataChanges: true)
          .map(
            (snapshot) => [
              for (final doc in snapshot.docs)
                ?StoredEvent.fromMap(doc.id, _plain(doc.data())),
            ],
          );

  @override
  Future<void> appendEvent(
    String orgId,
    String inspectionId,
    InspectionEventDraft draft,
  ) => _firestore
      .doc('orgs/$orgId/inspections/$inspectionId/events/${draft.id}')
      .set({
        ...draft.toFields(),
        'clientCreatedAt': Timestamp.fromDate(draft.clientCreatedAt),
        'receivedAt': FieldValue.serverTimestamp(),
      });
}
