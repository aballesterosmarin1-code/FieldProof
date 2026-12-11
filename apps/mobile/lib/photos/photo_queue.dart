import 'dart:async';
import 'dart:io';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../inspections/inspection_repository.dart';

/// Opens the camera. Returns the path of the captured JPEG (a temporary file
/// the queue moves into its own folder), or null when the technician
/// cancelled.
abstract interface class PhotoCapture {
  Future<String?> capture();
}

/// Uploads a queued photo to its `uploads/` path in Cloud Storage.
abstract interface class PhotoUploader {
  /// Completes when the object is stored, also when an earlier attempt had
  /// already stored it. Throws [PhotoUploadRefusedException] when the
  /// Storage rules refuse it for good; any other error is temporary.
  Future<void> upload(PendingPhoto photo);
}

/// The device's photo queue. Overridden in `main.dart` with SQLite.
final photoQueueStoreProvider = Provider<PhotoQueueStore>(
  (ref) => MemoryPhotoQueueStore(),
  name: 'photoQueueStoreProvider',
);

/// Private folder for queued photo files (the app's support directory in
/// `main.dart`).
final photoDirectoryProvider = Provider<Directory>(
  (ref) => throw UnimplementedError('photoDirectoryProvider not set'),
  name: 'photoDirectoryProvider',
);

/// The camera; null where none is available (tests, desktop previews).
final photoCaptureProvider = Provider<PhotoCapture?>(
  (ref) => null,
  name: 'photoCaptureProvider',
);

final photoUploaderProvider = Provider<PhotoUploader>(
  (ref) => throw UnimplementedError('photoUploaderProvider not set'),
  name: 'photoUploaderProvider',
);

/// What happened when the technician took a photo.
enum PhotoTakeResult {
  queued,
  cancelled,

  /// No camera on this device or build.
  unavailable,
  empty,
  tooLarge,
  notJpeg,
}

/// Every photo still in the local queue.
final photoQueueProvider = NotifierProvider<PhotoQueue, List<PendingPhoto>>(
  PhotoQueue.new,
  name: 'photoQueueProvider',
);

/// Captures photos and uploads them from a durable queue.
///
/// A photo is copied into the app's private folder and queued before the
/// first upload attempt, so it survives the app being killed or a day
/// offline. Uploads are retried with [photoRetryDelay]; each attempt sends
/// the whole file to the same path (the photo ID), and the Storage SDK
/// resumes within an attempt. Once uploaded, the local file is deleted.
class PhotoQueue extends Notifier<List<PendingPhoto>> {
  final Map<String, Future<void>> _inFlight = {};
  final Map<String, Timer> _timers = {};

  PhotoQueueStore get _store => ref.read(photoQueueStoreProvider);
  DateTime _now() => ref.read(clockProvider)().toUtc();

  @override
  List<PendingPhoto> build() {
    ref.onDispose(() {
      for (final t in _timers.values) {
        t.cancel();
      }
      _timers.clear();
    });
    return ref.watch(photoQueueStoreProvider).all();
  }

  void _refresh() {
    if (ref.mounted) state = _store.all();
  }

  /// Whether [photo] is uploading right now.
  bool isSending(PendingPhoto photo) => _inFlight.containsKey(photo.photoId);

  /// Takes a photo for [questionId] and queues it.
  ///
  /// With [retake], photos of the same question that have not started
  /// uploading are discarded first; one already uploaded stays (the newest
  /// photo of a question is the one shown).
  Future<PhotoTakeResult> take({
    required String orgId,
    required String inspectionId,
    required String questionId,
    required String uid,
    bool retake = false,
  }) async {
    final camera = ref.read(photoCaptureProvider);
    if (camera == null) return PhotoTakeResult.unavailable;
    final captured = await camera.capture();
    if (captured == null) return PhotoTakeResult.cancelled;
    final source = File(captured);
    final length = await source.length();
    final head = await _head(source);
    final problem = checkPhotoFile(head, length);
    if (problem != null) {
      await _deleteQuietly(source.path);
      return switch (problem) {
        PhotoFileProblem.empty => PhotoTakeResult.empty,
        PhotoFileProblem.tooLarge => PhotoTakeResult.tooLarge,
        PhotoFileProblem.notJpeg => PhotoTakeResult.notJpeg,
      };
    }

    final photoId = ref.read(ulidGeneratorProvider).next();
    final folder = ref.read(photoDirectoryProvider);
    await folder.create(recursive: true);
    final kept = await source.copy('${folder.path}/$photoId.jpg');
    await _deleteQuietly(source.path);

    if (retake) {
      for (final old in _store.all()) {
        if (old.orgId == orgId &&
            old.inspectionId == inspectionId &&
            old.questionId == questionId &&
            old.uploaderUid == uid &&
            !_inFlight.containsKey(old.photoId)) {
          discard(old);
        }
      }
    }

    final entry = _store.enqueue(
      PendingPhoto(
        photoId: photoId,
        orgId: orgId,
        inspectionId: inspectionId,
        questionId: questionId,
        uploaderUid: uid,
        localPath: kept.path,
        bytes: length,
        state: PendingPhotoState.waiting,
        attempts: 0,
        queuedAt: _now(),
      ),
    );
    _refresh();
    unawaited(_send(entry));
    return PhotoTakeResult.queued;
  }

  /// Uploads every waiting photo of [uid] in [orgId] that is due now, and
  /// schedules the rest. Called on start, on reconnect and from the sync
  /// status screen ([force] ignores the retry times).
  void resume({
    required String orgId,
    required String uid,
    bool force = false,
  }) {
    final now = _now();
    for (final photo in _store.all()) {
      if (photo.state != PendingPhotoState.waiting ||
          photo.orgId != orgId ||
          photo.uploaderUid != uid) {
        continue;
      }
      final due = photo.nextAttemptAt;
      if (force || due == null || !due.isAfter(now)) {
        unawaited(_send(photo));
      } else {
        _schedule(photo.photoId, due.difference(now));
      }
    }
  }

  /// Sends a refused photo again (the technician asked to).
  void retry(PendingPhoto photo) {
    _store.markWaiting(photo.photoId);
    _refresh();
    final again = _find(photo.photoId);
    if (again != null) unawaited(_send(again));
  }

  /// Removes a photo that is not uploading, and its file.
  void discard(PendingPhoto photo) {
    if (_inFlight.containsKey(photo.photoId)) return;
    _timers.remove(photo.photoId)?.cancel();
    _store.remove(photo.photoId);
    unawaited(_deleteQuietly(photo.localPath));
    _refresh();
  }

  PendingPhoto? _find(String photoId) {
    for (final p in _store.all()) {
      if (p.photoId == photoId) return p;
    }
    return null;
  }

  void _schedule(String photoId, Duration delay) {
    _timers.remove(photoId)?.cancel();
    _timers[photoId] = Timer(delay, () {
      _timers.remove(photoId);
      if (!ref.mounted) return;
      final photo = _find(photoId);
      if (photo != null && photo.state == PendingPhotoState.waiting) {
        unawaited(_send(photo));
      }
    });
  }

  Future<void> _send(PendingPhoto photo) {
    _timers.remove(photo.photoId)?.cancel();
    return _inFlight[photo.photoId] ??= _attempt(photo).whenComplete(() {
      _inFlight.remove(photo.photoId);
      _refresh();
    });
  }

  Future<void> _attempt(PendingPhoto photo) async {
    final store = _store;
    store.markAttempt(photo.photoId, _now());
    _refresh();
    if (!await File(photo.localPath).exists()) {
      // Cleared by the OS or the user; it can never upload.
      store.markRefused(photo.photoId, 'file_missing');
      return;
    }
    final current = _find(photo.photoId) ?? photo;
    try {
      await ref.read(photoUploaderProvider).upload(current);
      store.remove(photo.photoId);
      await _deleteQuietly(photo.localPath);
    } on PhotoUploadRefusedException catch (e) {
      store.markRefused(photo.photoId, e.code);
    } on Object catch (e) {
      // Only the error's type: messages can contain paths or user data.
      final delay = photoRetryDelay(current.attempts);
      store.markFailed(
        photo.photoId,
        e.runtimeType.toString(),
        _now().add(delay),
      );
      if (ref.mounted) _schedule(photo.photoId, delay);
    }
  }

  static Future<List<int>> _head(File file) async {
    final reader = await file.open();
    try {
      return await reader.read(8);
    } finally {
      await reader.close();
    }
  }

  static Future<void> _deleteQuietly(String path) async {
    try {
      await File(path).delete();
    } on FileSystemException {
      // Already gone.
    }
  }
}

/// The current user's queued photos.
List<PendingPhoto> photosOf(
  List<PendingPhoto> photos, {
  required String orgId,
  required String uid,
}) => [
  for (final p in photos)
    if (p.orgId == orgId && p.uploaderUid == uid) p,
];
