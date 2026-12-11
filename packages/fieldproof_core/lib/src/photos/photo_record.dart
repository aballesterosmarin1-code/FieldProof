import '../wire_enum.dart';

/// Outcome of the server's photo check (`onPhotoUploaded`).
enum PhotoRecordStatus implements WireEnum {
  /// Checked and stored without metadata, with a thumbnail.
  accepted('accepted'),

  /// Not stored; [PhotoRecord.reason] says why.
  rejected('rejected');

  const PhotoRecordStatus(this.wireName);

  @override
  final String wireName;
}

/// Why the server refused an uploaded photo. Wire names match
/// `UploadRejection` in `functions/src/photos/acceptPhoto.ts`.
enum PhotoRejectionReason implements WireEnum {
  empty('empty'),
  tooLarge('too_large'),
  notJpeg('not_jpeg'),
  unreadable('unreadable'),
  tooSmall('too_small'),
  tooManyPixels('too_many_pixels'),
  badMetadata('bad_metadata'),
  inspectionNotFound('inspection_not_found'),
  inspectionClosed('inspection_closed'),
  notAssigned('not_assigned'),

  /// A code this app version does not know yet.
  other('other');

  const PhotoRejectionReason(this.wireName);

  @override
  final String wireName;

  static PhotoRejectionReason fromWire(Object? wireName) => values.firstWhere(
    (r) => r.wireName == wireName,
    orElse: () => PhotoRejectionReason.other,
  );

  /// Whether taking the photo again can help. A closed, missing or
  /// reassigned inspection refuses every new photo.
  bool get retakeHelps => switch (this) {
    inspectionNotFound || inspectionClosed || notAssigned => false,
    _ => true,
  };

  /// The reason in plain words, for technicians and supervisors.
  String get message => switch (this) {
    empty => 'The photo file was empty.',
    tooLarge => 'The photo was larger than 8 MB.',
    notJpeg => 'The file was not a JPEG photo.',
    unreadable => 'The photo was damaged and could not be read.',
    tooSmall => 'The photo was too small to show anything useful.',
    tooManyPixels => 'The photo had too many pixels to process.',
    badMetadata => 'The upload did not say which question it belongs to.',
    inspectionNotFound => 'The inspection no longer exists.',
    inspectionClosed => 'The inspection was already submitted or closed.',
    notAssigned => 'The uploader is no longer assigned to this inspection.',
    other => 'The server refused the photo.',
  };
}

/// The server's record of one uploaded photo, from
/// `orgs/{org}/inspections/{id}/photos/{photoId}`. Written only by the
/// photo function; read by the inspection's assignees, supervisors and
/// admins (`docs/photos/pipeline.md`).
final class PhotoRecord {
  const PhotoRecord({
    required this.photoId,
    required this.status,
    required this.questionId,
    required this.uploadedBy,
    required this.uploadedAt,
    required this.processedAt,
    this.reason,
    this.photoPath,
    this.thumbPath,
    this.width = 0,
    this.height = 0,
    this.bytes = 0,
    this.sha256,
  });

  /// The device's ULID, so records sort by the time the photo was taken.
  final String photoId;
  final PhotoRecordStatus status;

  /// Null on a rejection whose metadata could not be trusted.
  final String? questionId;
  final String? uploadedBy;

  /// When the upload finished (Storage time) and when it was checked.
  final DateTime? uploadedAt;
  final DateTime? processedAt;

  /// Set on rejections only.
  final PhotoRejectionReason? reason;

  /// Storage paths of the cleaned photo and its thumbnail (accepted only).
  final String? photoPath;
  final String? thumbPath;
  final int width;
  final int height;
  final int bytes;

  /// Hex SHA-256 of the stored photo.
  final String? sha256;

  bool get isAccepted => status == PhotoRecordStatus.accepted;

  /// Parses a stored document; null when it does not have the expected
  /// shape (an accepted record must name its question and both files).
  /// Times may be [DateTime]s or ISO 8601 strings.
  static PhotoRecord? fromMap(String photoId, Map<String, Object?> data) {
    final PhotoRecordStatus status;
    try {
      status = parseWireName(
        PhotoRecordStatus.values,
        '${data['status']}',
        'photo status',
      );
    } on FormatException {
      return null;
    }
    final questionId = data['questionId'];
    final uploadedBy = data['uploadedBy'];
    final record = PhotoRecord(
      photoId: photoId,
      status: status,
      questionId: questionId is String ? questionId : null,
      uploadedBy: uploadedBy is String ? uploadedBy : null,
      uploadedAt: _time(data['uploadedAt']),
      processedAt: _time(data['processedAt']),
      reason: status == PhotoRecordStatus.rejected
          ? PhotoRejectionReason.fromWire(data['reason'])
          : null,
      photoPath: _string(data['photoPath']),
      thumbPath: _string(data['thumbPath']),
      width: _int(data['width']),
      height: _int(data['height']),
      bytes: _int(data['bytes']),
      sha256: _string(data['sha256']),
    );
    if (status == PhotoRecordStatus.accepted &&
        (record.questionId == null ||
            record.photoPath == null ||
            record.thumbPath == null)) {
      return null;
    }
    return record;
  }

  static String? _string(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  static int _int(Object? value) => value is num ? value.toInt() : 0;

  static DateTime? _time(Object? value) => switch (value) {
    DateTime() => value,
    String() => DateTime.tryParse(value),
    _ => null,
  };
}

/// Records sorted oldest first (photo IDs are ULIDs).
List<PhotoRecord> sortPhotoRecords(Iterable<PhotoRecord> records) =>
    [...records]..sort((a, b) => a.photoId.compareTo(b.photoId));

/// The newest record of each question. Records without a question (a
/// rejection with untrusted metadata) are left out.
Map<String, PhotoRecord> latestPhotoPerQuestion(
  Iterable<PhotoRecord> records,
) => {for (final r in sortPhotoRecords(records)) ?r.questionId: r};

/// Records grouped by question in [questionOrder] (a template's question
/// IDs), oldest photo first inside a group. Questions not in the order and
/// records without a question come last, under a null key.
List<(String?, List<PhotoRecord>)> groupPhotosByQuestion(
  Iterable<PhotoRecord> records,
  List<String> questionOrder,
) {
  final known = <String, List<PhotoRecord>>{};
  final rest = <PhotoRecord>[];
  for (final r in sortPhotoRecords(records)) {
    final q = r.questionId;
    if (q != null && questionOrder.contains(q)) {
      (known[q] ??= []).add(r);
    } else {
      rest.add(r);
    }
  }
  return [
    for (final q in questionOrder)
      if (known[q] case final list?) (q, list),
    if (rest.isNotEmpty) (null, rest),
  ];
}
