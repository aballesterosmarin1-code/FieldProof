import 'dart:async';
import 'dart:io';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:fieldproof_mobile/inspections/inspection_repository.dart';
import 'package:fieldproof_mobile/inspections/runner_page.dart';
import 'package:fieldproof_mobile/photos/photo_queue.dart';
import 'package:fieldproof_mobile/photos/sqlite_photo_queue_store.dart';
import 'package:fieldproof_mobile/sync/sync_queue.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_inspection_repository.dart';

const session = ActiveSession(
  uid: 'u1',
  email: 'luis.technician@acme-demo.example',
  membership: OrgMembership(orgId: 'acme', role: Role.technician),
);

final start = DateTime.utc(2026, 12, 11, 9);

/// Smallest file that passes the JPEG check (the server does the real one).
final jpeg = [0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 4, 0xff, 0xd9];

final class TestClock {
  TestClock(this.now);
  DateTime now;
  DateTime call() => now;
}

/// A camera that writes the next prepared file into a temp folder.
final class FakeCapture implements PhotoCapture {
  FakeCapture(this.dir);

  final Directory dir;
  final List<List<int>?> shots = [];
  int _n = 0;

  @override
  Future<String?> capture() async {
    final bytes = shots.removeAt(0);
    if (bytes == null) return null;
    final file = File('${dir.path}/camera-${_n++}.jpg')
      ..writeAsBytesSync(bytes);
    return file.path;
  }
}

/// Records uploads; [next] decides how each attempt ends.
final class FakeUploader implements PhotoUploader {
  final List<PendingPhoto> uploads = [];
  final List<List<int>> bodies = [];
  Object? Function(PendingPhoto) next = (_) => null;
  Completer<void>? gate;

  @override
  Future<void> upload(PendingPhoto photo) async {
    uploads.add(photo);
    bodies.add(File(photo.localPath).readAsBytesSync());
    if (gate case final g?) await g.future;
    final error = next(photo);
    if (error != null) throw error;
  }
}

/// Lets queued work run, including real file I/O (copies and deletes).
Future<void> settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late Directory dir;
  late Directory photoDir;
  late TestClock clock;
  late FakeCapture camera;
  late FakeUploader uploader;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('am-photos-');
    photoDir = Directory('${dir.path}/photos');
    clock = TestClock(start);
    camera = FakeCapture(dir);
    uploader = FakeUploader();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  List<Override> overrides(PhotoQueueStore store, {bool withCamera = true}) => [
    photoQueueStoreProvider.overrideWithValue(store),
    photoDirectoryProvider.overrideWithValue(photoDir),
    photoCaptureProvider.overrideWithValue(withCamera ? camera : null),
    photoUploaderProvider.overrideWithValue(uploader),
    clockProvider.overrideWithValue(clock.call),
  ];

  ProviderContainer container(PhotoQueueStore store) {
    final c = ProviderContainer(overrides: overrides(store));
    addTearDown(c.dispose);
    return c;
  }

  Future<PhotoTakeResult> take(
    ProviderContainer c, {
    String questionId = 'seal_condition',
    bool retake = false,
  }) => c
      .read(photoQueueProvider.notifier)
      .take(
        orgId: 'acme',
        inspectionId: 'insp-1',
        questionId: questionId,
        uid: 'u1',
        retake: retake,
      );

  List<String> keptFiles() => photoDir.existsSync()
      ? [for (final f in photoDir.listSync()) f.uri.pathSegments.last]
      : [];

  group('SqlitePhotoQueueStore', () {
    test('keeps queued photos across a restart, each photo ID once', () {
      final path = '${dir.path}/photo_queue.sqlite';
      final photo = PendingPhoto(
        photoId: '01JFPH0T000000000000000001',
        orgId: 'acme',
        inspectionId: 'insp-1',
        questionId: 'seal_condition',
        uploaderUid: 'u1',
        localPath: '/x/1.jpg',
        bytes: 10,
        state: PendingPhotoState.waiting,
        attempts: 0,
        queuedAt: start,
      );
      final first = SqlitePhotoQueueStore.open(path)
        ..enqueue(photo)
        ..markAttempt(photo.photoId, start)
        ..markFailed(
          photo.photoId,
          'SocketException',
          start.add(const Duration(seconds: 5)),
        );
      first.close();

      final second = SqlitePhotoQueueStore.open(path);
      addTearDown(second.close);
      final [entry] = second.all();
      expect(entry.photoId, photo.photoId);
      expect(entry.attempts, 1);
      expect(entry.error, 'SocketException');
      expect(entry.nextAttemptAt, start.add(const Duration(seconds: 5)));
      expect(entry.uploadPath, photo.uploadPath);

      expect(second.enqueue(photo).attempts, 1);
      second.markRefused(photo.photoId, 'unauthorized');
      expect(second.all().single.state, PendingPhotoState.refused);
      expect(second.all().single.nextAttemptAt, isNull);
      // Refused photos take no attempts until set waiting again.
      second.markAttempt(photo.photoId, start);
      expect(second.all().single.attempts, 1);
      second.markWaiting(photo.photoId);
      expect(second.all().single.state, PendingPhotoState.waiting);
      second.remove(photo.photoId);
      expect(second.all(), isEmpty);
    });
  });

  group('PhotoQueue', () {
    test('queues the photo, uploads it with its metadata and deletes the '
        'local copy', () async {
      final c = container(MemoryPhotoQueueStore());
      camera.shots.add(jpeg);
      expect(await take(c), PhotoTakeResult.queued);
      await settle();

      final [upload] = uploader.uploads;
      expect(upload.questionId, 'seal_condition');
      expect(upload.uploaderUid, 'u1');
      expect(
        upload.uploadPath,
        startsWith('orgs/acme/inspections/insp-1/uploads/'),
      );
      expect(upload.photoId, matches(RegExp(r'^[0-7][0-9A-HJKMNP-TV-Z]{25}$')));
      expect(uploader.bodies.single, jpeg);
      expect(c.read(photoQueueProvider), isEmpty);
      expect(keptFiles(), isEmpty);
      // The camera's temporary file is gone too.
      expect(dir.listSync().whereType<File>(), isEmpty);
    });

    test('keeps the photo offline and retries after the backoff', () async {
      final c = container(MemoryPhotoQueueStore());
      uploader.next = (_) => const SocketException('offline');
      camera.shots.add(jpeg);
      await take(c);
      await settle();

      var [entry] = c.read(photoQueueProvider);
      expect(entry.state, PendingPhotoState.waiting);
      expect(entry.attempts, 1);
      expect(entry.error, 'SocketException');
      expect(entry.nextAttemptAt, start.add(const Duration(seconds: 5)));
      expect(keptFiles(), ['${entry.photoId}.jpg']);

      // Not due yet: nothing is sent.
      c.read(photoQueueProvider.notifier).resume(orgId: 'acme', uid: 'u1');
      await settle();
      expect(uploader.uploads, hasLength(1));

      clock.now = start.add(const Duration(seconds: 6));
      c.read(photoQueueProvider.notifier).resume(orgId: 'acme', uid: 'u1');
      await settle();
      [entry] = c.read(photoQueueProvider);
      expect(entry.attempts, 2);
      expect(entry.nextAttemptAt, clock.now.add(const Duration(seconds: 10)));

      uploader.next = (_) => null;
      c
          .read(photoQueueProvider.notifier)
          .resume(orgId: 'acme', uid: 'u1', force: true);
      await settle();
      expect(uploader.uploads, hasLength(3));
      expect(uploader.uploads.map((u) => u.photoId).toSet(), hasLength(1));
      expect(c.read(photoQueueProvider), isEmpty);
      expect(keptFiles(), isEmpty);
    });

    test('uploads after the app was killed with the photo queued', () async {
      final path = '${dir.path}/photo_queue.sqlite';
      final before = SqlitePhotoQueueStore.open(path);
      final killed = ProviderContainer(overrides: overrides(before));
      uploader.gate = Completer();
      camera.shots.add(jpeg);
      await take(killed);
      await settle();
      expect(uploader.uploads, hasLength(1));
      // Killed mid-upload: the attempt never finishes.
      killed.dispose();
      before.close();

      uploader.gate = null;
      final after = SqlitePhotoQueueStore.open(path);
      addTearDown(after.close);
      final c = container(after);
      expect(c.read(photoQueueProvider), hasLength(1));
      c.read(photoQueueProvider.notifier).resume(orgId: 'acme', uid: 'u1');
      await settle();
      expect(uploader.uploads, hasLength(2));
      expect(uploader.uploads[0].photoId, uploader.uploads[1].photoId);
      expect(after.all(), isEmpty);
      expect(keptFiles(), isEmpty);
    });

    test('sends one upload at a time per photo', () async {
      final c = container(MemoryPhotoQueueStore());
      uploader.gate = Completer();
      camera.shots.add(jpeg);
      await take(c);
      for (var i = 0; i < 3; i++) {
        c
            .read(photoQueueProvider.notifier)
            .resume(orgId: 'acme', uid: 'u1', force: true);
      }
      await settle();
      expect(uploader.uploads, hasLength(1));
      uploader.gate!.complete();
      await settle();
      expect(c.read(photoQueueProvider), isEmpty);
    });

    test('keeps a refused photo until retried or discarded', () async {
      final c = container(MemoryPhotoQueueStore());
      uploader.next = (_) => const PhotoUploadRefusedException('unauthorized');
      camera.shots.add(jpeg);
      await take(c);
      await settle();
      final [refused] = c.read(photoQueueProvider);
      expect(refused.state, PendingPhotoState.refused);
      expect(refused.error, 'unauthorized');

      // A refused photo is not sent by resume, only by retry.
      c
          .read(photoQueueProvider.notifier)
          .resume(orgId: 'acme', uid: 'u1', force: true);
      await settle();
      expect(uploader.uploads, hasLength(1));
      c.read(photoQueueProvider.notifier).retry(refused);
      await settle();
      expect(uploader.uploads, hasLength(2));

      c
          .read(photoQueueProvider.notifier)
          .discard(c.read(photoQueueProvider).single);
      expect(c.read(photoQueueProvider), isEmpty);
      await settle();
      expect(keptFiles(), isEmpty);
    });

    test(
      'refuses files that can never upload, while a retake is possible',
      () async {
        final c = container(MemoryPhotoQueueStore());
        camera.shots
          ..add([0x89, 0x50, 0x4e, 0x47, 0, 0, 0, 0])
          ..add([])
          ..add(null);
        expect(await take(c), PhotoTakeResult.notJpeg);
        expect(await take(c), PhotoTakeResult.empty);
        expect(await take(c), PhotoTakeResult.cancelled);
        expect(c.read(photoQueueProvider), isEmpty);
        expect(uploader.uploads, isEmpty);
        expect(dir.listSync().whereType<File>(), isEmpty);
      },
    );

    test('refuses a file over the upload limit', () async {
      final c = container(MemoryPhotoQueueStore());
      camera.shots.add([...jpeg, ...List.filled(photoUploadMaxBytes, 0)]);
      expect(await take(c), PhotoTakeResult.tooLarge);
      expect(c.read(photoQueueProvider), isEmpty);
    });

    test('says when there is no camera', () async {
      final c = ProviderContainer(
        overrides: overrides(MemoryPhotoQueueStore(), withCamera: false),
      );
      addTearDown(c.dispose);
      expect(await take(c), PhotoTakeResult.unavailable);
    });

    test('a retake replaces photos of the question not uploaded yet', () async {
      final c = container(MemoryPhotoQueueStore());
      uploader.next = (_) => const SocketException('offline');
      camera.shots
        ..add(jpeg)
        ..add(jpeg)
        ..add([...jpeg, 9]);
      await take(c);
      await take(c, questionId: 'pressure_bar');
      await settle();
      final old = c.read(photoQueueProvider).first;

      expect(await take(c, retake: true), PhotoTakeResult.queued);
      await settle();
      final queued = c.read(photoQueueProvider);
      expect(queued.map((p) => p.questionId), [
        'pressure_bar',
        'seal_condition',
      ]);
      expect(queued.last.photoId, isNot(old.photoId));
      expect(keptFiles(), isNot(contains('${old.photoId}.jpg')));
      expect(keptFiles(), hasLength(2));
    });

    test('marks a photo whose file disappeared as refused', () async {
      final c = container(MemoryPhotoQueueStore());
      uploader.next = (_) => const SocketException('offline');
      camera.shots.add(jpeg);
      await take(c);
      await settle();
      File(c.read(photoQueueProvider).single.localPath).deleteSync();
      c
          .read(photoQueueProvider.notifier)
          .resume(orgId: 'acme', uid: 'u1', force: true);
      await settle();
      final entry = c.read(photoQueueProvider).single;
      expect(entry.state, PendingPhotoState.refused);
      expect(entry.error, 'file_missing');
      expect(uploader.uploads, hasLength(1));
    });

    test("never sends another account's photos", () async {
      final c = container(MemoryPhotoQueueStore());
      uploader.next = (_) => const SocketException('offline');
      camera.shots.add(jpeg);
      await take(c);
      await settle();
      c
          .read(photoQueueProvider.notifier)
          .resume(orgId: 'acme', uid: 'u2', force: true);
      c
          .read(photoQueueProvider.notifier)
          .resume(orgId: 'globex', uid: 'u1', force: true);
      await settle();
      expect(uploader.uploads, hasLength(1));
    });
  });

  testWidgets('the runner shows the server decision on earlier photos', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 8000);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    final repo = FakeInspectionRepository(assignments: [inspection('i1')]);
    // Uploaded in an earlier session: the device queue is empty.
    repo.setPhotoRecords('i1', [
      PhotoRecord(
        photoId: '01JFPH0T0000000000000000AA',
        status: PhotoRecordStatus.rejected,
        questionId: 'seal_condition',
        uploadedBy: 'u1',
        uploadedAt: start,
        processedAt: start,
        reason: PhotoRejectionReason.inspectionClosed,
      ),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...overrides(MemoryPhotoQueueStore()),
          inspectionRepositoryProvider.overrideWithValue(repo),
          syncQueueStoreProvider.overrideWithValue(
            MemorySyncQueueStore(installId: 'dev-test'),
          ),
        ],
        child: MaterialApp(
          home: RunnerPage(
            session: session,
            inspection: inspection('i1'),
            asset: extinguisher,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // A closed inspection: retaking would not help, so it is not suggested.
    expect(
      find.text(
        'Photo refused: The inspection was already submitted or closed.',
      ),
      findsOneWidget,
    );
    expect(find.text('Retake photo'), findsOneWidget);
  });

  testWidgets('the runner takes and retakes the required photo', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 8000);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    final repo = FakeInspectionRepository(assignments: [inspection('i1')]);
    uploader.gate = Completer();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...overrides(MemoryPhotoQueueStore()),
          inspectionRepositoryProvider.overrideWithValue(repo),
          syncQueueStoreProvider.overrideWithValue(
            MemorySyncQueueStore(installId: 'dev-test'),
          ),
        ],
        child: MaterialApp(
          home: RunnerPage(
            session: session,
            inspection: inspection('i1'),
            asset: extinguisher,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final button = find.descendant(
      of: find.byKey(const ValueKey('photo-seal_condition')),
      matching: find.text('Take photo'),
    );
    expect(button, findsOneWidget);
    // Only questions that need a photo get the button.
    expect(find.text('Take photo'), findsOneWidget);

    camera.shots.add(jpeg);
    await tester.runAsync(() async {
      await tester.tap(button);
      await settle();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.text('Photo waiting to upload'), findsOneWidget);
    expect(find.text('Retake photo'), findsOneWidget);

    await tester.runAsync(() async {
      uploader.gate!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.text('Photo uploaded, being checked'), findsOneWidget);
    expect(find.text('Retake photo'), findsOneWidget);

    // The server's record of an older photo does not hide the new one.
    final first = uploader.uploads.single.photoId;
    PhotoRecord record(String id, {String? reason}) => PhotoRecord(
      photoId: id,
      status: reason == null
          ? PhotoRecordStatus.accepted
          : PhotoRecordStatus.rejected,
      questionId: 'seal_condition',
      uploadedBy: 'u1',
      uploadedAt: start,
      processedAt: start,
      reason: reason == null ? null : PhotoRejectionReason.fromWire(reason),
      photoPath: 'p.jpg',
      thumbPath: 't.jpg',
    );
    Future<void> serverHas(List<PhotoRecord> records) async {
      await tester.runAsync(() async {
        repo.setPhotoRecords('i1', records);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
    }

    await serverHas([record('00OLDERPHOTO000000000000AA', reason: 'not_jpeg')]);
    expect(find.text('Photo uploaded, being checked'), findsOneWidget);
    expect(find.textContaining('Photo refused'), findsNothing);

    await serverHas([record(first, reason: 'unreadable')]);
    expect(
      find.text(
        'Photo refused: The photo was damaged and could not be read. '
        'Retake the photo.',
      ),
      findsOneWidget,
    );

    await serverHas([record(first)]);
    expect(find.text('Photo accepted'), findsOneWidget);
    expect(find.textContaining('Photo refused'), findsNothing);
    expect(find.textContaining('no people, faces'), findsOneWidget);

    camera.shots.add([0x89, 0x50, 0x4e, 0x47]);
    await tester.runAsync(() async {
      await tester.tap(find.text('Retake photo'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(
      find.text('The camera returned a format other than JPEG. Take it again.'),
      findsOneWidget,
    );
  });
}
