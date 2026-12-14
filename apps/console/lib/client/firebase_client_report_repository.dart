import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';

import 'client_report_repository.dart';

/// Reports are a few pages of text; anything larger is not one of ours.
const _maxPdfBytes = 10 * 1024 * 1024;

/// Most reports a client viewer lists at once.
const _maxReports = 200;

/// [ClientReportRepository] on Cloud Firestore and Cloud Storage.
final class FirebaseClientReportRepository implements ClientReportRepository {
  FirebaseClientReportRepository(this._firestore, this._storage);

  final FirebaseFirestore _firestore;
  final FirebaseStorage _storage;

  @override
  Stream<List<ClientReport>> watchClientReports(
    String orgId,
    String clientId,
  ) => _firestore
      .collection('orgs/$orgId/reports')
      .where('clientId', isEqualTo: clientId)
      .limit(_maxReports)
      .snapshots()
      .map((snapshot) {
        final reports = [
          for (final doc in snapshot.docs)
            ?clientReportFrom(doc.id, doc.data()),
        ];
        sortClientReports(reports);
        return reports;
      });

  @override
  Future<Uint8List?> loadPdf(String path) async {
    try {
      return await _storage.ref(path).getData(_maxPdfBytes);
    } on FirebaseException {
      return null;
    }
  }
}
