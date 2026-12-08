import 'dart:io';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:fieldproof_mobile/app.dart';
import 'package:fieldproof_mobile/inspections/assignments_page.dart';
import 'package:fieldproof_mobile/inspections/inspection_repository.dart';
import 'package:fieldproof_mobile/sync/sqlite_sync_queue_store.dart';
import 'package:fieldproof_mobile/sync/sync_queue.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlite3/sqlite3.dart';

import 'support/fake_inspection_repository.dart';

const session = ActiveSession(
  uid: 'u1',
  email: 'luis.technician@acme-demo.example',
  membership: OrgMembership(orgId: 'acme', role: Role.technician),
);

/// A device clock the test can move, also backwards.
final class TestClock {
  TestClock(this.now);

  DateTime now;

  DateTime call() => now;
}

final start = DateTime.utc(2026, 12, 8, 9);

/// Answer drafts for the extinguisher template, written by [uid].
final class Drafts {
  Drafts(this.clock, {this.uid = 'u1'});

  final TestClock clock;
  final String uid;
  late final ids = UlidGenerator(clock: clock.call);
  final template = extinguisherTemplate();

  InspectionEventDraft pressure(num bar, {int baseRevision = 0}) =>
      InspectionEventDraft.answer(
        ids: ids,
        question: template.question('pressure_bar')!,
        value: bar,
        context: EventContext(
          authorUid: uid,
          deviceId: 'inst-test',
          baseRevision: baseRevision,
          now: clock.call,
        ),
      );
}

ProviderContainer container(
  FakeInspectionRepository repo,
  SyncQueueStore store,
  TestClock clock,
) {
  final c = ProviderContainer(
    overrides: [
      inspectionRepositoryProvider.overrideWithValue(repo),
      syncQueueStoreProvider.overrideWithValue(store),
      clockProvider.overrideWithValue(clock.call),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

/// Lets pending futures (the fake's writes) run.
Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('am-sync-'));
  tearDown(() => dir.deleteSync(recursive: true));

  String dbPath() => '${dir.path}/sync_queue.sqlite';

  group('SqliteSyncQueueStore', () {
    test('keeps the install ID and queued writes across restarts', () {
      final clock = TestClock(start);
      final drafts = Drafts(clock);
      final first = SqliteSyncQueueStore.open(dbPath());
      final id = first.installId;
      expect(id, matches(RegExp(r'^inst-[0-9a-z]{20}$')));
      final a = drafts.pressure(12);
      final b = drafts.pressure(13);
      first.enqueue('acme', 'i1', a, start);
      first.enqueue('acme', 'i1', b, start);
      first.markAttempt(1, start);
      // The process dies here: nothing else is written or closed.

      final second = SqliteSyncQueueStore.open(dbPath());
      addTearDown(second.close);
      expect(second.installId, id);
      final entries = second.all();
      expect([for (final e in entries) e.draft.id], [a.id, b.id]);
      expect(entries.first.attempts, 1);
      expect(entries.first.draft.toFields(), a.toFields());
      expect(entries.first.queuedAt, start);
      first.close();
    });

    test('a second install gets another ID', () {
      final a = SqliteSyncQueueStore.inMemory();
      final b = SqliteSyncQueueStore.inMemory();
      addTearDown(a.close);
      addTearDown(b.close);
      expect(a.installId, isNot(b.installId));
    });

    test('confirm removes, refuse keeps until dismissed', () {
      final drafts = Drafts(TestClock(start));
      final store = SqliteSyncQueueStore.inMemory();
      addTearDown(store.close);
      final a = store.enqueue('acme', 'i1', drafts.pressure(1), start);
      final b = store.enqueue('acme', 'i1', drafts.pressure(2), start);
      expect(store.enqueue('acme', 'i1', a.draft, start).seq, a.seq);
      store.markConfirmed(a.seq, start.add(const Duration(minutes: 1)));
      store.markRefused(b.seq, 'permission-denied', start);
      // A refused write is not attempted again or marked failed.
      store.markAttempt(b.seq, start);
      store.markFailed(b.seq, 'StateError');
      expect(store.lastConfirmedAt, start.add(const Duration(minutes: 1)));
      final [refused] = store.all();
      expect(refused.state, PendingState.refused);
      expect(refused.error, 'permission-denied');
      expect(refused.attempts, 0);
      store.dismiss(refused.seq);
      expect(store.all(), isEmpty);
    });

    test('never sends a row it cannot read back', () {
      final drafts = Drafts(TestClock(start));
      final store = SqliteSyncQueueStore.open(dbPath());
      store.enqueue('acme', 'i1', drafts.pressure(1), start);
      store.close();
      final raw = sqlite3.open(dbPath());
      raw.execute(
        'INSERT INTO pending_writes (event_id, org_id, inspection_id, '
        'draft_json, queued_at) VALUES (?, ?, ?, ?, ?)',
        ['X', 'acme', 'i1', '{"id":1}', '2026-12-08T09:00:00.000Z'],
      );
      raw.close();
      final reopened = SqliteSyncQueueStore.open(dbPath());
      addTearDown(reopened.close);
      expect(reopened.all(), hasLength(1));
      expect(reopened.unreadableCount, 1);
    });

    test('refuses a queue written by a newer app version', () {
      final raw = sqlite3.open(dbPath());
      raw.execute('PRAGMA user_version = 99');
      raw.close();
      expect(() => SqliteSyncQueueStore.open(dbPath()), throwsStateError);
    });
  });

  group('SyncQueue', () {
    test(
      'airplane mode: writes wait on the device, then sync in order',
      () async {
        final clock = TestClock(start);
        final drafts = Drafts(clock);
        final repo = FakeInspectionRepository(online: false);
        final store = MemorySyncQueueStore();
        final c = container(repo, store, clock);
        final queue = c.read(syncQueueProvider.notifier);

        final results = [
          for (final bar in [10, 11, 12])
            queue.submit('acme', 'i1', drafts.pressure(bar)),
        ];
        await settle();
        expect(c.read(syncQueueProvider), hasLength(3));
        expect(repo.waitingWrites, 3);
        expect(store.all().every((e) => e.attempts == 1), isTrue);

        // Retrying while the writes are still pending does not send twice.
        queue.resume(orgId: 'acme', uid: 'u1');
        await settle();
        expect(repo.waitingWrites, 3);

        clock.now = start.add(const Duration(minutes: 40));
        repo.goOnline();
        expect(await Future.wait(results), [
          for (var i = 0; i < 3; i++) QueuedWriteResult.confirmed,
        ]);
        expect([for (final (_, d) in repo.written) d.value], [10, 11, 12]);
        expect(c.read(syncQueueProvider), isEmpty);
        expect(store.lastConfirmedAt, clock.now);
      },
    );

    for (final serverHadIt in [true, false]) {
      test('app killed mid-sync: the write is sent again on the next start '
          '(server ${serverHadIt ? 'had' : 'missed'} it)', () async {
        final clock = TestClock(start);
        final drafts = Drafts(clock);
        final draft = drafts.pressure(12);

        // First run: the write is queued and handed to Firestore, then
        // the app is killed before any acknowledgement.
        final firstStore = SqliteSyncQueueStore.open(dbPath());
        final firstRepo = FakeInspectionRepository(online: false);
        final first = container(firstRepo, firstStore, clock);
        final lost = first
            .read(syncQueueProvider.notifier)
            .submit('acme', 'i1', draft);
        await settle();
        first.dispose();
        firstStore.close();

        // Next start: the server may already hold the event.
        final store = SqliteSyncQueueStore.open(dbPath());
        addTearDown(store.close);
        final repo = FakeInspectionRepository();
        if (serverHadIt) {
          repo.addStored(
            'i1',
            StoredEvent(
              id: draft.id,
              type: EventType.answer,
              questionId: 'pressure_bar',
              value: 12,
              authorUid: 'u1',
              receivedAt: start,
            ),
          );
        }
        final c = container(repo, store, clock);
        expect(c.read(syncQueueProvider), hasLength(1));
        c.read(syncQueueProvider.notifier).resume(orgId: 'acme', uid: 'u1');
        await settle();
        await settle();
        expect(store.all(), isEmpty);
        final [(_, sent)] = repo.written;
        expect(sent.id, draft.id);
        expect(sent.toFields(), draft.toFields());
        expect(store.lastConfirmedAt, isNotNull);
        // The killed run's future never completes; nothing depends on it.
        expect(lost, isA<Future<QueuedWriteResult>>());
      });
    }

    test('device clock changes do not reorder or corrupt the queue', () async {
      final clock = TestClock(start);
      final drafts = Drafts(clock);
      final repo = FakeInspectionRepository(online: false);
      final store = MemorySyncQueueStore();
      final c = container(repo, store, clock);
      final queue = c.read(syncQueueProvider.notifier);

      final a = drafts.pressure(10);
      unawaitedSubmit(queue, a);
      // The technician sets the clock back two hours, then a day ahead.
      clock.now = start.subtract(const Duration(hours: 2));
      final b = drafts.pressure(11);
      unawaitedSubmit(queue, b);
      clock.now = start.add(const Duration(days: 1));
      final d = drafts.pressure(12);
      unawaitedSubmit(queue, d);
      await settle();

      // IDs stay increasing although the clock went back.
      expect(a.id.compareTo(b.id), lessThan(0));
      expect(b.id.compareTo(d.id), lessThan(0));
      expect([for (final e in store.all()) e.draft.id], [a.id, b.id, d.id]);

      final summary = SyncSummary.of(
        store.all(),
        online: false,
        now: start.subtract(const Duration(hours: 3)),
      );
      expect(summary.oldestWaiting, Duration.zero);

      repo.goOnline();
      await settle();
      await settle();
      expect([for (final (_, e) in repo.written) e.id], [a.id, b.id, d.id]);
      expect(store.all(), isEmpty);
    });

    test('a refused write stays visible until dismissed', () async {
      final clock = TestClock(start);
      final repo = FakeInspectionRepository(refuseWrites: true);
      final store = MemorySyncQueueStore();
      final c = container(repo, store, clock);
      final queue = c.read(syncQueueProvider.notifier);
      final draft = Drafts(clock).pressure(9);

      expect(
        await queue.submit('acme', 'i1', draft),
        QueuedWriteResult.refused,
      );
      final [entry] = c.read(syncQueueProvider);
      expect(entry.state, PendingState.refused);
      expect(entry.error, 'permission-denied');
      // Neither resubmitting nor resuming sends it again.
      expect(
        await queue.submit('acme', 'i1', draft),
        QueuedWriteResult.refused,
      );
      queue.resume(orgId: 'acme', uid: 'u1');
      await settle();
      expect(store.all().single.attempts, 1);
      queue.dismiss(entry);
      expect(c.read(syncQueueProvider), isEmpty);
    });

    test('a temporary error keeps the write waiting for a retry', () async {
      final clock = TestClock(start);
      final repo = FakeInspectionRepository()
        ..failNext.add(StateError('unavailable'));
      final store = MemorySyncQueueStore();
      final c = container(repo, store, clock);
      final queue = c.read(syncQueueProvider.notifier);

      expect(
        await queue.submit('acme', 'i1', Drafts(clock).pressure(9)),
        QueuedWriteResult.retryLater,
      );
      final [entry] = store.all();
      expect(entry.state, PendingState.waiting);
      expect(entry.error, 'StateError');
      queue.resume(orgId: 'acme', uid: 'u1');
      await settle();
      await settle();
      expect(store.all(), isEmpty);
      expect(repo.written, hasLength(1));
    });

    test('resume only sends the signed-in technician\'s writes', () async {
      final clock = TestClock(start);
      final store = MemorySyncQueueStore()
        ..enqueue('acme', 'i1', Drafts(clock, uid: 'u2').pressure(1), start)
        ..enqueue('globex', 'i9', Drafts(clock).pressure(2), start)
        ..enqueue('acme', 'i1', Drafts(clock).pressure(3), start);
      final repo = FakeInspectionRepository();
      final c = container(repo, store, clock);
      c.read(syncQueueProvider.notifier).resume(orgId: 'acme', uid: 'u1');
      await settle();
      await settle();
      expect([for (final (_, d) in repo.written) d.value], [3]);
      expect(store.all(), hasLength(2));
      expect(writesOf(store.all(), orgId: 'acme', uid: 'u1'), isEmpty);
    });
  });

  group('sync status UI', () {
    Future<(FakeInspectionRepository, MemorySyncQueueStore)> pumpShell(
      WidgetTester tester, {
      required bool online,
      void Function(MemorySyncQueueStore store, Drafts drafts)? seed,
    }) async {
      final clock = TestClock(start.add(const Duration(minutes: 5)));
      final repo = FakeInspectionRepository(online: online);
      final store = MemorySyncQueueStore(installId: 'inst-abc');
      seed?.call(store, Drafts(TestClock(start)));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            inspectionRepositoryProvider.overrideWithValue(repo),
            syncQueueStoreProvider.overrideWithValue(store),
            clockProvider.overrideWithValue(clock.call),
          ],
          child: const MaterialApp(home: MobileShell(session: session)),
        ),
      );
      await tester.pumpAndSettle();
      return (repo, store);
    }

    testWidgets('no banner while online with nothing to send', (tester) async {
      await pumpShell(tester, online: true);
      expect(find.textContaining('Offline'), findsNothing);
      expect(find.textContaining('Syncing'), findsNothing);
      expect(find.byTooltip('Sync status'), findsOneWidget);
    });

    testWidgets('offline banner says work is saved on the device', (
      tester,
    ) async {
      await pumpShell(tester, online: false);
      expect(
        find.text(
          'Offline. You can keep working; changes are saved on this device.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('queued writes survive a restart and sync when back online', (
      tester,
    ) async {
      final (repo, store) = await pumpShell(
        tester,
        online: false,
        seed: (store, drafts) {
          store.enqueue('acme', 'i1', drafts.pressure(12), start);
          store.enqueue('acme', 'i1', drafts.pressure(7.5), start);
        },
      );
      // The shell resent the queue on start; offline it waits.
      expect(repo.waitingWrites, 2);
      expect(
        find.text(
          'Offline. 2 changes saved on this device will sync when you are '
          'back online.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.textContaining('Offline. 2 changes'));
      await tester.pumpAndSettle();
      expect(find.text('Sync status'), findsOneWidget);
      expect(find.text('Offline'), findsOneWidget);
      expect(find.text('Waiting to sync (2)'), findsOneWidget);
      expect(find.text('Answer to pressure_bar: 12'), findsOneWidget);
      expect(find.text('Answer to pressure_bar: 7.5'), findsOneWidget);
      expect(
        find.textContaining('saved 5 min ago · sending'),
        findsNWidgets(2),
      );
      expect(find.text('Nothing synced from this device yet.'), findsOneWidget);
      expect(find.text('Device ID: inst-abc'), findsOneWidget);

      repo.goOnline();
      await tester.pumpAndSettle();
      expect(store.all(), isEmpty);
      expect(repo.written, hasLength(2));
      expect(find.text('Connected'), findsOneWidget);
      expect(find.text('Waiting to sync (0)'), findsOneWidget);
      expect(find.text('Last change synced just now.'), findsOneWidget);
      expect(find.text('Retry now'), findsNothing);
    });

    testWidgets('refused writes are listed until dismissed', (tester) async {
      await pumpShell(
        tester,
        online: true,
        seed: (store, drafts) {
          final e = store.enqueue('acme', 'i1', drafts.pressure(12), start);
          store.markRefused(e.seq, 'permission-denied', start);
        },
      );
      expect(
        find.text('1 change refused by the server. Review.'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Sync status'));
      await tester.pumpAndSettle();
      expect(find.text('Refused (1)'), findsOneWidget);
      expect(find.text('Inspection i1 · permission-denied'), findsOneWidget);
      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      expect(find.text('Refused (1)'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.textContaining('refused by the server'), findsNothing);
    });

    testWidgets('Retry now sends writes that failed for a moment', (
      tester,
    ) async {
      final (repo, store) = await pumpShell(
        tester,
        online: true,
        seed: (store, drafts) =>
            store.enqueue('acme', 'i1', drafts.pressure(12), start),
      );
      // The start-up resend already delivered it; queue another that fails.
      expect(store.all(), isEmpty);
      repo.failNext.add(StateError('unavailable'));
      final drafts = Drafts(TestClock(start));
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MobileShell)),
      );
      await container
          .read(syncQueueProvider.notifier)
          .submit('acme', 'i1', drafts.pressure(13));
      await tester.pumpAndSettle();
      expect(find.text('Syncing 1 change…'), findsOneWidget);

      await tester.tap(find.text('Syncing 1 change…'));
      await tester.pumpAndSettle();
      expect(find.textContaining('last error: StateError'), findsOneWidget);
      await tester.tap(find.text('Retry now'));
      await tester.pumpAndSettle();
      expect(store.all(), isEmpty);
      expect(find.text('Waiting to sync (0)'), findsOneWidget);
    });
  });
  group('network toggling during a session', () {
    testWidgets('a runner session across drops and returns sends every '
        'answer exactly once, in order', (tester) async {
      tester.view.physicalSize = const Size(1080, 8000);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      final clock = TestClock(start);
      final repo = FakeInspectionRepository(assignments: [inspection('i1')]);
      final store = MemorySyncQueueStore(installId: 'inst-net');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            inspectionRepositoryProvider.overrideWithValue(repo),
            syncQueueStoreProvider.overrideWithValue(store),
            clockProvider.overrideWithValue(clock.call),
          ],
          child: const MaterialApp(home: MobileShell(session: session)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(AssignmentTile));
      await tester.pumpAndSettle();

      List<(String?, Object?)> sent() => [
        for (final (_, d) in repo.written) (d.questionId, d.value),
      ];
      const offlineBanner =
          'Offline. You can keep working; changes are saved on this device.';

      // Online: the first answer goes straight through.
      await tester.tap(find.text('Yes').first);
      await tester.pumpAndSettle();
      expect(sent(), [('accessible', true)]);
      expect(store.all(), isEmpty);

      // The connection drops: answers keep being recorded on the device.
      repo.goOffline();
      await tester.pumpAndSettle();
      expect(find.text(offlineBanner), findsOneWidget);
      clock.now = start.add(const Duration(minutes: 2));
      await tester.enterText(find.widgetWithText(TextField, 'Value'), '12');
      await tester.tap(find.byTooltip('Save answer').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Intact'));
      await tester.pumpAndSettle();
      expect(repo.waitingWrites, 2);
      expect(store.all(), hasLength(2));
      expect(sent(), hasLength(1));
      expect(
        find.text(
          'Offline. 2 changes saved on this device will sync when you are '
          'back online.',
        ),
        findsOneWidget,
      );

      // Back online: the waiting writes complete, nothing is sent twice
      // although the shell also resumes the queue on reconnect.
      repo.goOnline();
      await tester.pumpAndSettle();
      expect(sent(), [
        ('accessible', true),
        ('pressure_bar', 12),
        ('seal_condition', 'intact'),
      ]);
      expect(store.all(), isEmpty);
      expect(find.textContaining('Offline'), findsNothing);

      // Offline again; on the return the first attempt fails (the network
      // is not really usable yet), so the write stays waiting.
      repo.goOffline();
      await tester.pumpAndSettle();
      clock.now = start.add(const Duration(minutes: 5));
      await reveal(tester, find.text('No').at(1));
      await tester.tap(find.text('No').at(1));
      await tester.pumpAndSettle();
      repo.failNext.add(StateError('unavailable'));
      repo.goOnline();
      await tester.pumpAndSettle();
      final [stuck] = store.all();
      expect(stuck.state, PendingState.waiting);
      expect(stuck.error, 'StateError');
      expect(find.text('Syncing 1 change…'), findsOneWidget);

      // A short drop and return resends it automatically.
      repo.goOffline();
      await tester.pumpAndSettle();
      repo.goOnline();
      await tester.pumpAndSettle();
      expect(store.all(), isEmpty);
      expect(sent(), [
        ('accessible', true),
        ('pressure_bar', 12),
        ('seal_condition', 'intact'),
        ('hose_ok', false),
      ]);
      final ids = [for (final (_, d) in repo.written) d.id];
      expect(ids.toSet(), hasLength(ids.length));
      expect([...ids]..sort(), ids, reason: 'IDs follow creation order');
      expect(store.lastConfirmedAt, start.add(const Duration(minutes: 5)));
      expect(find.textContaining('Offline'), findsNothing);
      expect(find.textContaining('Syncing'), findsNothing);
    });
  });
}

/// Scrolls until [finder] is visible.
Future<void> reveal(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

void unawaitedSubmit(SyncQueue queue, InspectionEventDraft draft) {
  queue.submit('acme', 'i1', draft).ignore();
}
