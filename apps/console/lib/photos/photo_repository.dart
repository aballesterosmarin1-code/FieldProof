import 'dart:typed_data';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One inspection in the console's list, enough to open its photos.
final class InspectionSummary {
  const InspectionSummary({
    required this.inspectionId,
    required this.assetId,
    required this.templateId,
    required this.templateVersion,
    required this.status,
    required this.assignees,
    required this.dueAt,
  });

  final String inspectionId;
  final String assetId;
  final String templateId;
  final int templateVersion;

  /// Wire name, e.g. `in_progress`.
  final String status;
  final List<String> assignees;
  final DateTime? dueAt;
}

/// Inspection photos for supervisors and admins. Records come from
/// Firestore (`inspections/{id}/photos`); the files are the cleaned,
/// metadata-free JPEGs the photo function stored, read from Cloud Storage
/// under the same rules as the inspection.
abstract interface class PhotoRepository {
  /// The org's inspections with the latest due date first, at most [limit].
  Stream<List<InspectionSummary>> watchRecentInspections(
    String orgId, {
    int limit = 25,
  });

  /// Photo records of one inspection, unsorted.
  Stream<List<PhotoRecord>> watchPhotos(String orgId, String inspectionId);

  /// Bytes of a stored photo or thumbnail; null if it cannot be read.
  Future<Uint8List?> loadImage(String path);
}

/// Overridden in `main.dart` with the Firebase implementation and in tests
/// with a fake.
final photoRepositoryProvider = Provider<PhotoRepository>(
  (ref) => throw UnimplementedError('photoRepositoryProvider not set'),
);

final recentInspectionsProvider = StreamProvider.autoDispose
    .family<List<InspectionSummary>, String>(
      (ref, orgId) =>
          ref.watch(photoRepositoryProvider).watchRecentInspections(orgId),
    );

/// Photo records of one inspection, oldest first.
final inspectionPhotosProvider = StreamProvider.autoDispose
    .family<List<PhotoRecord>, (String, String)>(
      (ref, key) => ref
          .watch(photoRepositoryProvider)
          .watchPhotos(key.$1, key.$2)
          .map(sortPhotoRecords),
    );

/// Image bytes by storage path; kept while shown.
final photoImageProvider = FutureProvider.autoDispose
    .family<Uint8List?, String>(
      (ref, path) => ref.watch(photoRepositoryProvider).loadImage(path),
    );
