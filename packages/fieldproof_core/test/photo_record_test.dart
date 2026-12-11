import 'dart:io';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:test/test.dart';

void main() {
  Map<String, Object?> accepted({String questionId = 'seal_condition'}) => {
    'status': 'accepted',
    'questionId': questionId,
    'uploadedBy': 'luis',
    'uploadedAt': '2026-12-11T09:00:00.000Z',
    'processedAt': DateTime.utc(2026, 12, 11, 9, 0, 3),
    'photoPath': 'orgs/acme/inspections/i1/photos/P/photo.jpg',
    'thumbPath': 'orgs/acme/inspections/i1/photos/P/thumb.jpg',
    'width': 2048,
    'height': 1536,
    'bytes': 412000,
    'sha256': 'ab' * 32,
    'thumbWidth': 320,
    'thumbHeight': 240,
    'reason': null,
  };

  Map<String, Object?> rejected(String reason, {Object? questionId = 'q1'}) => {
    'status': 'rejected',
    'questionId': questionId,
    'uploadedBy': 'luis',
    'uploadedAt': null,
    'reason': reason,
  };

  group('PhotoRecord.fromMap', () {
    test('reads an accepted record', () {
      final r = PhotoRecord.fromMap('01JFPH0T0000000000000000AA', accepted())!;
      expect(r.isAccepted, isTrue);
      expect(r.questionId, 'seal_condition');
      expect(r.uploadedAt, DateTime.utc(2026, 12, 11, 9));
      expect(r.processedAt, DateTime.utc(2026, 12, 11, 9, 0, 3));
      expect(r.thumbPath, endsWith('/thumb.jpg'));
      expect([r.width, r.height, r.bytes], [2048, 1536, 412000]);
      expect(r.reason, isNull);
    });

    test('reads a rejection and maps unknown codes to other', () {
      final r = PhotoRecord.fromMap('P', rejected('not_jpeg'))!;
      expect(r.status, PhotoRecordStatus.rejected);
      expect(r.reason, PhotoRejectionReason.notJpeg);
      expect(r.photoPath, isNull);
      expect(
        PhotoRecord.fromMap('P', rejected('new_code'))!.reason,
        PhotoRejectionReason.other,
      );
      expect(
        PhotoRecord.fromMap(
          'P',
          rejected('bad_metadata', questionId: null),
        )!.questionId,
        isNull,
      );
    });

    test('refuses unknown statuses and accepted records missing files', () {
      expect(PhotoRecord.fromMap('P', {'status': 'pending'}), isNull);
      expect(PhotoRecord.fromMap('P', {}), isNull);
      expect(
        PhotoRecord.fromMap('P', {...accepted(), 'thumbPath': ''}),
        isNull,
      );
      expect(
        PhotoRecord.fromMap('P', {...accepted(), 'questionId': 3}),
        isNull,
      );
    });
  });

  test('only closed or reassigned inspections make a retake pointless', () {
    expect(
      [
        for (final r in PhotoRejectionReason.values)
          if (!r.retakeHelps) r.wireName,
      ],
      ['inspection_not_found', 'inspection_closed', 'not_assigned'],
    );
    for (final r in PhotoRejectionReason.values) {
      expect(r.message, endsWith('.'));
    }
  });

  test('reason codes match the photo function', () {
    // UploadRejection and PhotoRejection in functions/src/photos.
    final source = [
      '../../functions/src/photos/acceptPhoto.ts',
      '../../functions/src/photos/processPhoto.ts',
    ].map((p) => File(p).readAsStringSync()).join('\n');
    final unions = RegExp(
      r'export type (?:UploadRejection|PhotoRejection) =([^;]*);',
    ).allMatches(source).map((m) => m[1]!).join();
    final codes = RegExp(r'"([a-z_]+)"').allMatches(unions).map((m) => m[1]!);
    expect(codes.toSet(), {
      for (final r in PhotoRejectionReason.values)
        if (r != PhotoRejectionReason.other) r.wireName,
    });
  });

  group('grouping', () {
    PhotoRecord rec(String id, String? q) => PhotoRecord(
      photoId: id,
      status: PhotoRecordStatus.accepted,
      questionId: q,
      uploadedBy: 'luis',
      uploadedAt: null,
      processedAt: null,
    );

    test('latest record per question follows the ULID order', () {
      final latest = latestPhotoPerQuestion([
        rec('01B', 'q1'),
        rec('01A', 'q1'),
        rec('01C', 'q2'),
        rec('01D', null),
      ]);
      expect(latest.map((q, r) => MapEntry(q, r.photoId)), {
        'q1': '01B',
        'q2': '01C',
      });
    });

    test('groups follow the template order; others come last', () {
      final groups = groupPhotosByQuestion(
        [rec('03', 'q2'), rec('01', 'q1'), rec('02', 'q2'), rec('04', 'old')],
        ['q1', 'q2', 'q3'],
      );
      expect(
        [
          for (final (q, list) in groups)
            '$q: ${[for (final r in list) r.photoId].join(',')}',
        ],
        ['q1: 01', 'q2: 02,03', 'null: 04'],
      );
    });
  });
}
