import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:test/test.dart';

void main() {
  final queued = DateTime.utc(2026, 12, 11, 9);

  PendingPhoto photo(String id, {String questionId = 'seal_condition'}) =>
      PendingPhoto(
        photoId: id,
        orgId: 'acme',
        inspectionId: 'insp-1',
        questionId: questionId,
        uploaderUid: 'luis',
        localPath: '/data/photos/$id.jpg',
        bytes: 1200,
        state: PendingPhotoState.waiting,
        attempts: 0,
        queuedAt: queued,
      );

  group('checkPhotoFile', () {
    const jpeg = [0xff, 0xd8, 0xff, 0xe0];

    test('accepts a JPEG up to the upload limit', () {
      expect(checkPhotoFile(jpeg, 1), isNull);
      expect(checkPhotoFile(jpeg, photoUploadMaxBytes), isNull);
    });

    test('refuses what the Storage rules would refuse', () {
      expect(checkPhotoFile(jpeg, 0), PhotoFileProblem.empty);
      expect(
        checkPhotoFile(jpeg, photoUploadMaxBytes + 1),
        PhotoFileProblem.tooLarge,
      );
      // PNG, HEIC (ftyp box) and a too short head.
      expect(
        checkPhotoFile([0x89, 0x50, 0x4e, 0x47], 100),
        PhotoFileProblem.notJpeg,
      );
      expect(
        checkPhotoFile([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70], 100),
        PhotoFileProblem.notJpeg,
      );
      expect(checkPhotoFile([0xff, 0xd8], 100), PhotoFileProblem.notJpeg);
    });

    test('uses the same limit as the Storage rules', () {
      expect(photoUploadMaxBytes, 8 * 1024 * 1024);
    });
  });

  test('photoRetryDelay doubles from 5 s and stops at 10 min', () {
    expect(
      [for (var n = 0; n <= 10; n++) photoRetryDelay(n).inSeconds],
      [5, 5, 10, 20, 40, 80, 160, 320, 600, 600, 600],
    );
    expect(photoRetryDelay(100), const Duration(minutes: 10));
  });

  test('uploadPath is the folder the Storage rules open', () {
    expect(
      photo('01JFPH0T000000000000000001').uploadPath,
      'orgs/acme/inspections/insp-1/uploads/01JFPH0T000000000000000001',
    );
  });

  group('MemoryPhotoQueueStore', () {
    test('queues each photo ID once, oldest first', () {
      final store = MemoryPhotoQueueStore();
      store.enqueue(photo('A'));
      store.enqueue(photo('B'));
      final again = store.enqueue(photo('A', questionId: 'other'));
      expect(again.questionId, 'seal_condition');
      expect(store.all().map((p) => p.photoId), ['A', 'B']);
    });

    test('records attempts, failures with a retry time and refusals', () {
      final store = MemoryPhotoQueueStore()..enqueue(photo('A'));
      final t1 = queued.add(const Duration(minutes: 1));
      store.markAttempt('A', t1);
      store.markFailed('A', 'SocketException', t1.add(photoRetryDelay(1)));
      var [entry] = store.all();
      expect(entry.attempts, 1);
      expect(entry.lastAttemptAt, t1);
      expect(entry.nextAttemptAt, t1.add(const Duration(seconds: 5)));
      expect(entry.error, 'SocketException');
      expect(entry.state, PendingPhotoState.waiting);

      store.markAttempt('A', t1);
      store.markRefused('A', 'unauthorized');
      [entry] = store.all();
      expect(entry.state, PendingPhotoState.refused);
      expect(entry.error, 'unauthorized');
      expect(entry.nextAttemptAt, isNull);
      expect(entry.attempts, 2);

      store.markWaiting('A');
      [entry] = store.all();
      expect(entry.state, PendingPhotoState.waiting);
      expect(entry.attempts, 2);

      store.remove('A');
      expect(store.all(), isEmpty);
    });
  });
}
