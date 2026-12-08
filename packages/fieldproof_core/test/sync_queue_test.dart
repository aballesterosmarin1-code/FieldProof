import 'dart:convert';
import 'dart:io';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:test/test.dart';

TemplateVersion _template() => TemplateVersion.fromJson(
  jsonDecode(
    File(
      '../../fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json',
    ).readAsStringSync(),
  ),
);

void main() {
  final created = DateTime.utc(2026, 12, 8, 9, 30);
  final context = EventContext(
    authorUid: 'u1',
    deviceId: 'install-1',
    baseRevision: 2,
    now: () => created,
  );
  final ids = UlidGenerator(clock: () => created);
  final question = _template().question('pressure_bar')!;

  InspectionEventDraft answer(num value) => InspectionEventDraft.answer(
    ids: ids,
    question: question,
    value: value,
    context: context,
  );

  group('queued drafts', () {
    test('survive a JSON round trip with identical fields', () {
      final drafts = [
        answer(12.5),
        InspectionEventDraft.note(
          ids: ids,
          text: 'Seal replaced',
          questionId: 'pressure_bar',
          context: context,
        ),
        InspectionEventDraft.signature(
          ids: ids,
          signature: Signature([
            [for (var i = 0; i < 12; i++) SignaturePoint(i * 3, i * 2)],
          ]),
          context: context,
        ),
      ];
      for (final draft in drafts) {
        final text = jsonEncode(draft.toJson());
        final back = InspectionEventDraft.fromJson(
          (jsonDecode(text) as Map).cast<String, Object?>(),
        );
        expect(back.id, draft.id);
        expect(back.toFields(), draft.toFields());
      }
    });

    test('refuse anything that is not a queued draft', () {
      final good = answer(3).toJson();
      final broken = <Map<String, Object?>>[
        {...good, 'id': 'not-a-ulid'},
        {...good, 'type': 'submit'},
        {...good, 'type': 'photo_ref'},
        {...good, 'type': 'unknown'},
        {...good}..remove('questionId'),
        {...good, 'value': null},
        {...good, 'value': <Object>[]},
        {...good, 'authorUid': ''},
        {...good, 'deviceId': 7},
        {...good, 'baseRevision': -1},
        {...good, 'baseRevision': 1.5},
        {...good, 'clientCreatedAt': '2026-12-08T09:30:00'},
        {...good, 'clientCreatedAt': 'yesterday'},
      ];
      for (final json in broken) {
        expect(
          () => InspectionEventDraft.fromJson(json),
          throwsFormatException,
          reason: '$json',
        );
      }
    });
  });

  group('MemorySyncQueueStore', () {
    test('keeps insertion order and ignores a second enqueue', () {
      final store = MemorySyncQueueStore();
      final a = answer(1);
      final b = answer(2);
      store.enqueue('acme', 'i1', b, created);
      store.enqueue('acme', 'i1', a, created);
      final again = store.enqueue('acme', 'i1', b, created);
      expect(again.seq, 1);
      expect([for (final e in store.all()) e.draft.id], [b.id, a.id]);
    });

    test('confirmed writes leave, refused ones stay until dismissed', () {
      final store = MemorySyncQueueStore();
      final first = store.enqueue('acme', 'i1', answer(1), created);
      final second = store.enqueue('acme', 'i1', answer(2), created);
      store.markAttempt(first.seq, created);
      store.markConfirmed(first.seq, created);
      store.markRefused(second.seq, 'permission-denied', created);
      expect(store.lastConfirmedAt, created);
      final [refused] = store.all();
      expect(refused.state, PendingState.refused);
      expect(refused.error, 'permission-denied');
      store.dismiss(refused.seq);
      expect(store.all(), isEmpty);
    });

    test('dismiss leaves waiting writes alone', () {
      final store = MemorySyncQueueStore();
      final e = store.enqueue('acme', 'i1', answer(1), created);
      store.dismiss(e.seq);
      expect(store.all(), hasLength(1));
    });
  });

  group('SyncSummary', () {
    test('counts waiting and refused writes', () {
      final store = MemorySyncQueueStore();
      store.enqueue('acme', 'i1', answer(1), created);
      final r = store.enqueue('acme', 'i1', answer(2), created);
      store.markRefused(r.seq, 'permission-denied', created);
      final summary = SyncSummary.of(
        store.all(),
        online: false,
        now: created.add(const Duration(minutes: 12)),
      );
      expect(summary.waiting, 1);
      expect(summary.refused, 1);
      expect(summary.oldestWaiting, const Duration(minutes: 12));
      expect(summary.allSynced, isFalse);
    });

    test('a clock set back after queuing gives age zero, not negative', () {
      final store = MemorySyncQueueStore();
      store.enqueue('acme', 'i1', answer(1), created);
      final summary = SyncSummary.of(
        store.all(),
        online: true,
        now: created.subtract(const Duration(hours: 3)),
      );
      expect(summary.oldestWaiting, Duration.zero);
      expect(describeAge(summary.oldestWaiting!), 'just now');
    });

    test('oldest means first queued, whatever the clock said', () {
      final store = MemorySyncQueueStore();
      // Queued first while the clock was an hour fast, then corrected.
      store.enqueue(
        'acme',
        'i1',
        answer(1),
        created.add(const Duration(hours: 1)),
      );
      store.enqueue('acme', 'i1', answer(2), created);
      final summary = SyncSummary.of(
        store.all(),
        online: false,
        now: created.add(const Duration(hours: 2)),
      );
      expect(summary.oldestWaiting, const Duration(hours: 1));
    });

    test('nothing queued is all synced', () {
      final summary = SyncSummary.of(const [], online: true, now: created);
      expect(summary.allSynced, isTrue);
      expect(summary.oldestWaiting, isNull);
    });
  });

  test('describeAge', () {
    expect(describeAge(const Duration(seconds: 59)), 'just now');
    expect(describeAge(const Duration(minutes: 4)), '4 min');
    expect(describeAge(const Duration(hours: 2, minutes: 59)), '2 h');
    expect(describeAge(const Duration(days: 1, hours: 3)), '1 day');
    expect(describeAge(const Duration(days: 3)), '3 days');
  });
}
