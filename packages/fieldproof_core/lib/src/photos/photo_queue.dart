/// Limits shared with the Storage rules (`firebase/storage.rules`) and the
/// photo function (`functions/src/photos/processPhoto.ts`).
const photoUploadMaxBytes = 8 * 1024 * 1024;

/// Long side and JPEG quality the camera capture asks for. The server
/// re-encodes again at 2048 px, so this only keeps uploads small.
const photoCaptureMaxSide = 2048;
const photoCaptureQuality = 85;

/// Why a captured file cannot be queued for upload.
enum PhotoFileProblem {
  /// The file is empty.
  empty,

  /// Larger than [photoUploadMaxBytes].
  tooLarge,

  /// Not a JPEG (the camera returned another format, e.g. HEIC or PNG).
  notJpeg,
}

/// Checks a captured file before it is queued, with the same limits the
/// Storage rules enforce, so a photo that can never upload is refused while
/// the technician can still retake it. Returns null when it is fine.
PhotoFileProblem? checkPhotoFile(List<int> head, int length) {
  if (length == 0) return PhotoFileProblem.empty;
  if (length > photoUploadMaxBytes) return PhotoFileProblem.tooLarge;
  if (head.length < 3 ||
      head[0] != 0xff ||
      head[1] != 0xd8 ||
      head[2] != 0xff) {
    return PhotoFileProblem.notJpeg;
  }
  return null;
}

/// Thrown by an upload the server refused for good (Storage rules). Any other
/// error is temporary and the upload is retried.
final class PhotoUploadRefusedException implements Exception {
  const PhotoUploadRefusedException(this.code);

  final String code;

  @override
  String toString() => 'PhotoUploadRefusedException: $code';
}

/// State of a photo in the device's upload queue. Uploaded photos leave the
/// queue (and their local file is deleted), so only these two remain.
enum PendingPhotoState {
  /// Not uploaded yet: offline, in flight, or waiting for its next retry.
  waiting,

  /// Refused by the Storage rules; kept until retried or dismissed.
  refused,
}

/// One photo waiting in the local queue.
final class PendingPhoto {
  const PendingPhoto({
    required this.photoId,
    required this.orgId,
    required this.inspectionId,
    required this.questionId,
    required this.uploaderUid,
    required this.localPath,
    required this.bytes,
    required this.state,
    required this.attempts,
    required this.queuedAt,
    this.lastAttemptAt,
    this.nextAttemptAt,
    this.error,
  });

  /// Client ULID; also the upload's object name, so a retried upload lands
  /// on the same path.
  final String photoId;
  final String orgId;
  final String inspectionId;
  final String questionId;
  final String uploaderUid;

  /// The JPEG in the app's private storage.
  final String localPath;
  final int bytes;
  final PendingPhotoState state;

  /// Upload attempts so far.
  final int attempts;

  /// Device times (display and retry timing only, never ordering).
  final DateTime queuedAt;
  final DateTime? lastAttemptAt;

  /// Earliest device time for the next automatic attempt.
  final DateTime? nextAttemptAt;

  /// Refusal code or the last temporary error's type.
  final String? error;

  /// Object path the Storage rules accept the upload at.
  String get uploadPath =>
      'orgs/$orgId/inspections/$inspectionId/uploads/$photoId';

  PendingPhoto copyWith({
    PendingPhotoState? state,
    int? attempts,
    DateTime? lastAttemptAt,
    DateTime? Function()? nextAttemptAt,
    String? Function()? error,
  }) => PendingPhoto(
    photoId: photoId,
    orgId: orgId,
    inspectionId: inspectionId,
    questionId: questionId,
    uploaderUid: uploaderUid,
    localPath: localPath,
    bytes: bytes,
    state: state ?? this.state,
    attempts: attempts ?? this.attempts,
    queuedAt: queuedAt,
    lastAttemptAt: lastAttemptAt ?? this.lastAttemptAt,
    nextAttemptAt: nextAttemptAt == null ? this.nextAttemptAt : nextAttemptAt(),
    error: error == null ? this.error : error(),
  );
}

/// Wait before automatic retry number [attempts] (1 = after the first
/// failure): 5 s doubling up to 10 min, so a long outage costs few attempts.
Duration photoRetryDelay(int attempts) {
  if (attempts <= 1) return const Duration(seconds: 5);
  final seconds = 5 * (1 << (attempts - 1).clamp(0, 16));
  return Duration(seconds: seconds.clamp(5, 600));
}

/// Durable storage of [PendingPhoto]s: SQLite in the app, memory in tests.
abstract interface class PhotoQueueStore {
  /// Every queued photo, oldest first.
  List<PendingPhoto> all();

  /// Queues [photo]; the same photo ID again returns the existing entry.
  PendingPhoto enqueue(PendingPhoto photo);

  /// An attempt starts now.
  void markAttempt(String photoId, DateTime now);

  /// A temporary error; retried automatically from [nextAttemptAt].
  void markFailed(String photoId, String error, DateTime nextAttemptAt);

  /// Refused for good by the server.
  void markRefused(String photoId, String code);

  /// Back to waiting, to be sent now (the technician asked to retry).
  void markWaiting(String photoId);

  /// Uploaded or discarded: the entry leaves the queue.
  void remove(String photoId);
}

/// [PhotoQueueStore] in memory, for tests and previews.
final class MemoryPhotoQueueStore implements PhotoQueueStore {
  final List<PendingPhoto> _entries = [];

  @override
  List<PendingPhoto> all() => List.unmodifiable(_entries);

  @override
  PendingPhoto enqueue(PendingPhoto photo) {
    for (final e in _entries) {
      if (e.photoId == photo.photoId) return e;
    }
    _entries.add(photo);
    return photo;
  }

  void _update(String photoId, PendingPhoto Function(PendingPhoto) change) {
    final i = _entries.indexWhere((e) => e.photoId == photoId);
    if (i >= 0) _entries[i] = change(_entries[i]);
  }

  @override
  void markAttempt(String photoId, DateTime now) => _update(
    photoId,
    (e) => e.copyWith(attempts: e.attempts + 1, lastAttemptAt: now.toUtc()),
  );

  @override
  void markFailed(String photoId, String error, DateTime nextAttemptAt) =>
      _update(
        photoId,
        (e) => e.copyWith(
          error: () => error,
          nextAttemptAt: () => nextAttemptAt.toUtc(),
        ),
      );

  @override
  void markRefused(String photoId, String code) => _update(
    photoId,
    (e) => e.copyWith(
      state: PendingPhotoState.refused,
      error: () => code,
      nextAttemptAt: () => null,
    ),
  );

  @override
  void markWaiting(String photoId) => _update(
    photoId,
    (e) =>
        e.copyWith(state: PendingPhotoState.waiting, nextAttemptAt: () => null),
  );

  @override
  void remove(String photoId) =>
      _entries.removeWhere((e) => e.photoId == photoId);
}
