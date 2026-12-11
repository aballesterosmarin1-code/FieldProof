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
  Stream<List<PhotoRecord>> watchPhotoRecords(
    String orgId,
    String inspectionId,
  ) => _firestore
      .collection('orgs/$orgId/inspections/$inspectionId/photos')
      .snapshots()
      .map(
        (snapshot) => [
          for (final doc in snapshot.docs)
            ?PhotoRecord.fromMap(doc.id, _plain(doc.data())),
        ],
      );

  @override
  Future<EventWriteOutcome> appendEvent(
    String orgId,
    String inspectionId,
    InspectionEventDraft draft,
  ) async {
    final ref = _firestore.doc(
      'orgs/$orgId/inspections/$inspectionId/events/${draft.id}',
    );
    final content = {
      ...draft.toFields(),
      'clientCreatedAt': Timestamp.fromDate(draft.clientCreatedAt),
    };
    try {
      await ref.set({...content, 'receivedAt': FieldValue.serverTimestamp()});
      return EventWriteOutcome.stored;
    } on FirebaseException catch (e) {
      if (e.code == 'invalid-argument') throw EventRefusedException(e.code);
      if (e.code != 'permission-denied') rethrow;
      // The event may already be on the server: an earlier write whose
      // acknowledgement was lost is replayed with a new server timestamp,
      // which the rules refuse. Merging the unchanged content is allowed
      // only if the stored event is identical, so success confirms it
      // without a read; anything else keeps the original refusal.
      try {
        await ref.set(content, SetOptions(merge: true));
      } on FirebaseException {
        throw EventRefusedException(e.code);
      }
      return EventWriteOutcome.alreadyStored;
    }
  }

  @override
  Stream<bool> watchConnection(String orgId, String uid) => _firestore
      .collection('orgs/$orgId/inspections')
      .where('assignees', arrayContains: uid)
      .snapshots(includeMetadataChanges: true)
      .map((snapshot) => !snapshot.metadata.isFromCache);
}
