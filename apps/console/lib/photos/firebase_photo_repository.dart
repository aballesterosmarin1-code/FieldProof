import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:firebase_storage/firebase_storage.dart';

import 'photo_repository.dart';

/// Largest stored photo (2048 px, quality 82) with plenty of room.
const _maxImageBytes = 8 * 1024 * 1024;

/// [PhotoRepository] on Cloud Firestore and Cloud Storage.
final class FirebasePhotoRepository implements PhotoRepository {
  FirebasePhotoRepository(this._firestore, this._storage);

  final FirebaseFirestore _firestore;
  final FirebaseStorage _storage;

  static Map<String, Object?> _plain(Map<String, dynamic> data) => {
    for (final MapEntry(:key, :value) in data.entries)
      key: value is Timestamp ? value.toDate().toUtc() : value,
  };

  @override
  Stream<List<InspectionSummary>> watchRecentInspections(
    String orgId, {
    int limit = 25,
  }) => _firestore
      .collection('orgs/$orgId/inspections')
      .orderBy('dueAt', descending: true)
      .limit(limit)
      .snapshots()
      .map(
        (snapshot) => [
          for (final doc in snapshot.docs)
            if (_plain(doc.data()) case final data)
              InspectionSummary(
                inspectionId: doc.id,
                assetId: '${data['assetId'] ?? ''}',
                templateId: '${data['templateId'] ?? ''}',
                templateVersion: switch (data['templateVersion']) {
                  final num v => v.toInt(),
                  _ => 0,
                },
                status: '${data['status'] ?? ''}',
                assignees: [
                  for (final uid in data['assignees'] as List? ?? const [])
                    '$uid',
                ],
                dueAt: data['dueAt'] as DateTime?,
              ),
        ],
      );

  @override
  Stream<List<PhotoRecord>> watchPhotos(String orgId, String inspectionId) =>
      _firestore
          .collection('orgs/$orgId/inspections/$inspectionId/photos')
          .snapshots()
          .map(
            (snapshot) => [
              for (final doc in snapshot.docs)
                ?PhotoRecord.fromMap(doc.id, _plain(doc.data())),
            ],
          );

  @override
  Future<Uint8List?> loadImage(String path) async {
    try {
      return await _storage.ref(path).getData(_maxImageBytes);
    } on FirebaseException {
      return null;
    }
  }
}
