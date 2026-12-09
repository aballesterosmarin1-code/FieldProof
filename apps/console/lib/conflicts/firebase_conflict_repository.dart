import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

import 'conflict_repository.dart';

int _int(Object? value) => value is num ? value.toInt() : 0;

/// [ConflictRepository] on Cloud Firestore and Cloud Functions.
final class FirebaseConflictRepository implements ConflictRepository {
  FirebaseConflictRepository(this._firestore, this._functions);

  final FirebaseFirestore _firestore;
  final FirebaseFunctions _functions;

  @override
  Stream<List<InspectionWithConflicts>> watchInspectionsWithConflicts(
    String orgId,
  ) => _firestore
      .collection('orgs/$orgId/inspections')
      .where('openConflicts', isGreaterThan: 0)
      .snapshots()
      .map((snapshot) {
        final list = [
          for (final doc in snapshot.docs)
            InspectionWithConflicts(
              inspectionId: doc.id,
              assetId: doc.data()['assetId'] as String? ?? '',
              templateId: doc.data()['templateId'] as String? ?? '',
              templateVersion: _int(doc.data()['templateVersion']),
              assignees: [
                for (final uid in doc.data()['assignees'] as List? ?? const [])
                  '$uid',
              ],
              openConflicts: _int(doc.data()['openConflicts']),
            ),
        ];
        list.sort(
          (a, b) => b.openConflicts != a.openConflicts
              ? b.openConflicts.compareTo(a.openConflicts)
              : a.inspectionId.compareTo(b.inspectionId),
        );
        return list;
      });

  @override
  Stream<List<OpenConflict>> watchOpenConflicts(
    String orgId,
    String inspectionId,
  ) => _firestore
      .collection('orgs/$orgId/inspections/$inspectionId/conflicts')
      .where('status', isEqualTo: 'open')
      .snapshots()
      .map((snapshot) {
        final list = [
          for (final doc in snapshot.docs) _conflict(doc.id, doc.data()),
        ];
        list.sort((a, b) => a.openedAtRevision.compareTo(b.openedAtRevision));
        return list;
      });

  static OpenConflict _conflict(String id, Map<String, Object?> data) =>
      OpenConflict(
        conflictId: id,
        questionId: data['questionId'] as String? ?? '',
        digest: data['digest'] as String? ?? '',
        openedAtRevision: _int(data['openedAtRevision']),
        candidates: [
          for (final c in data['candidates'] as List? ?? const [])
            if (c is Map && c['value'] != null)
              ConflictCandidate(
                eventId: '${c['eventId']}',
                authorUid: '${c['authorUid']}',
                deviceId: c['deviceId'] as String?,
                value: c['value'] as Object,
                revision: _int(c['revision']),
                baseRevision: _int(c['baseRevision']),
                receivedAt: DateTime.tryParse('${c['receivedAt']}'),
              ),
        ],
      );

  @override
  Future<bool> resolve({
    required String inspectionId,
    required OpenConflict conflict,
    required ConflictCandidate candidate,
  }) async {
    try {
      final result = await _functions
          .httpsCallable('resolveConflict')
          .call<Map<String, Object?>>({
            'inspectionId': inspectionId,
            'conflictId': conflict.conflictId,
            'candidateEventId': candidate.eventId,
            'conflictDigest': conflict.digest,
          });
      return result.data['created'] == true;
    } on FirebaseFunctionsException catch (error) {
      final details = error.details is Map
          ? Map<String, Object?>.from(error.details as Map)
          : const <String, Object?>{};
      throw ResolveRefused(
        ResolveRefusalReason.fromWire(details['reason']),
        error.message ?? error.code,
      );
    }
  }
}
