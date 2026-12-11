import 'dart:async';
import 'dart:typed_data';

import 'package:fieldproof_console/photos/photo_repository.dart';
import 'package:fieldproof_core/fieldproof_core.dart';

/// In-memory [PhotoRepository]; images are looked up by storage path.
final class FakePhotoRepository implements PhotoRepository {
  final List<InspectionSummary> inspections = [];
  final Map<String, List<PhotoRecord>> photos = {};
  final Map<String, Uint8List> images = {};
  final List<String> loaded = [];
  final _changes = StreamController<void>.broadcast();

  void setPhotos(String inspectionId, List<PhotoRecord> records) {
    photos[inspectionId] = records;
    _changes.add(null);
  }

  @override
  Stream<List<InspectionSummary>> watchRecentInspections(
    String orgId, {
    int limit = 25,
  }) => Stream.value(inspections.take(limit).toList());

  @override
  Stream<List<PhotoRecord>> watchPhotos(
    String orgId,
    String inspectionId,
  ) async* {
    yield List.of(photos[inspectionId] ?? const []);
    await for (final _ in _changes.stream) {
      yield List.of(photos[inspectionId] ?? const []);
    }
  }

  @override
  Future<Uint8List?> loadImage(String path) async {
    loaded.add(path);
    return images[path];
  }
}
