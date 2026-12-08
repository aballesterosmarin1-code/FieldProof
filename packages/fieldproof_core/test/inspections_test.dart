import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:test/test.dart';

TemplateVersion _template() => TemplateVersion.fromJson(
  jsonDecode(
    File(
      '../../fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json',
    ).readAsStringSync(),
  ),
);

Inspection _inspection(
  String id, {
  required DateTime dueAt,
  String status = 'assigned',
}) => Inspection.fromMap(id, {
  'assetId': 'a1',
  'siteId': 's1',
  'templateId': 'extinguisher-quarterly',
  'templateVersion': 1,
  'assignees': ['u1'],
  'status': status,
  'dueAt': dueAt,
  'revision': 0,
})!;

void main() {
  group('UlidGenerator', () {
    test('produces 26-character IDs that match the rules pattern', () {
      final ids = UlidGenerator();
      for (var i = 0; i < 50; i++) {
        expect(ulidPattern.hasMatch(ids.next()), isTrue);
      }
    });

    test('encodes the time in the first 10 characters', () {
      final ids = UlidGenerator(
        clock: () => DateTime.utc(2026, 12, 4, 9),
        random: Random(1),
      );
      final a = ids.next();
      final later = UlidGenerator(
        clock: () => DateTime.utc(2026, 12, 4, 9, 0, 1),
        random: Random(1),
      ).next();
      expect(a.substring(0, 10).compareTo(later.substring(0, 10)), lessThan(0));
    });

    test('stays in creation order within a millisecond and if the clock '
        'goes back', () {
      var now = DateTime.utc(2026, 12, 4, 9);
      final ids = UlidGenerator(clock: () => now, random: Random(7));
      final generated = [ids.next(), ids.next(), ids.next()];
      now = now.subtract(const Duration(minutes: 5));
      generated.add(ids.next());
      final sorted = [...generated]..sort();
      expect(sorted, generated);
      expect(generated.toSet(), hasLength(4));
    });
  });

  group('Signature', () {
    test('normalizes pad coordinates and round-trips through text', () {
      final signature = Signature.fromPad(
        [
          [(0, 0), (50, 25), (100, 50)],
          [(120, -10)],
        ],
        width: 100,
        height: 50,
      );
      expect(signature.encode(), '0,0 500,500 1000,1000;1000,0');
      expect(Signature.decode(signature.encode()).encode(), signature.encode());
    });

    test('refuses malformed text', () {
      for (final text in ['', '1,2,3', 'a,b', '1001,0', '-1,5', '1,2;']) {
        expect(
          () => Signature.decode(text),
          throwsFormatException,
          reason: text,
        );
      }
    });

    test('compacts long signatures under the rules limit', () {
      final stroke = [for (var i = 0; i < 6000; i++) (i % 1000 * 1.0, 10.0)];
      final signature = Signature.fromPad(
        [stroke, stroke],
        width: 1000,
        height: 1000,
      );
      expect(
        signature.encode().length,
        greaterThan(Signature.maxEncodedLength),
      );
      final compact = signature.compact();
      expect(
        compact.encode().length,
        lessThanOrEqualTo(Signature.maxEncodedLength),
      );
      expect(compact.strokes, hasLength(2));
      expect(compact.strokes.first.last, signature.strokes.first.last);
    });
  });

  group('QR lookup', () {
    const token = 'Hk2mP9qL4wR7tY1cV8bN3xZ6';
    final asset = AssetRecord.fromMap('acme-asset-001', {
      'siteId': 'acme-harbor-a',
      'type': 'fire_extinguisher',
      'serial': 'FE-AC10001',
      'qrToken': token,
    })!;
    final index = AssetIndex([asset]);

    test('accepts the bare token or the label URL', () {
      for (final raw in [token, '  $token\n', '$qrLabelPrefix$token']) {
        final result = index.lookup(raw);
        expect(result, isA<QrFound>(), reason: raw);
        expect((result as QrFound).asset.id, 'acme-asset-001');
      }
    });

    test('never resolves a serial number or a malformed code', () {
      for (final raw in ['FE-AC10001', '', 'https://example.com/x', 'short']) {
        expect(index.lookup(raw), isA<QrNotALabel>(), reason: raw);
      }
    });

    test('compares tokens exactly', () {
      final result = index.lookup(token.toLowerCase());
      expect(result, isA<QrUnknownAsset>());
    });

    test('skips malformed asset documents', () {
      expect(AssetRecord.fromMap('x', {'siteId': 's', 'type': 1}), isNull);
      expect(asset.typeLabel, 'Fire extinguisher');
    });
  });

  group('Inspection', () {
    test('reads a stored inspection and refuses malformed ones', () {
      final i = _inspection('i1', dueAt: DateTime.utc(2026, 12, 5));
      expect(i.status, InspectionStatus.assigned);
      expect(i.isAssignedTo('u1'), isTrue);
      expect(Inspection.fromMap('i2', {'assetId': 'a'}), isNull);
      expect(
        Inspection.fromMap('i3', {
          ...{
            'assetId': 'a1',
            'siteId': 's1',
            'templateId': 't',
            'templateVersion': 1,
            'assignees': ['u1'],
            'dueAt': DateTime.utc(2026),
            'revision': 0,
          },
          'status': 'archived',
        }),
        isNull,
      );
    });

    test('sorts open work by deadline, then closed work newest first', () {
      final sorted = sortAssignments([
        _inspection(
          'done-old',
          dueAt: DateTime.utc(2026, 11, 1),
          status: 'approved',
        ),
        _inspection('later', dueAt: DateTime.utc(2026, 12, 9)),
        _inspection(
          'done-new',
          dueAt: DateTime.utc(2026, 11, 20),
          status: 'submitted',
        ),
        _inspection(
          'overdue',
          dueAt: DateTime.utc(2026, 12, 1),
          status: 'in_progress',
        ),
        _inspection('b-same', dueAt: DateTime.utc(2026, 12, 5)),
        _inspection('a-same', dueAt: DateTime.utc(2026, 12, 5)),
      ]);
      expect(sorted.map((i) => i.id), [
        'overdue',
        'a-same',
        'b-same',
        'later',
        'done-new',
        'done-old',
      ]);
    });

    test('is overdue only while still open', () {
      final now = DateTime.utc(2026, 12, 4, 12);
      expect(
        _inspection('a', dueAt: DateTime.utc(2026, 12, 4)).isOverdue(now),
        isTrue,
      );
      expect(
        _inspection(
          'b',
          dueAt: DateTime.utc(2026, 12, 4),
          status: 'submitted',
        ).isOverdue(now),
        isFalse,
      );
    });
  });

  group('events', () {
    final template = _template();
    final context = EventContext(
      authorUid: 'u1',
      deviceId: 'dev-1',
      baseRevision: 3,
      now: () => DateTime.utc(2026, 12, 4, 10),
    );
    final ids = UlidGenerator(clock: () => DateTime.utc(2026, 12, 4, 10));

    test('answer drafts carry the fields the rules check', () {
      final draft = InspectionEventDraft.answer(
        ids: ids,
        question: template.question('pressure_bar')!,
        value: 12,
        context: context,
      );
      expect(ulidPattern.hasMatch(draft.id), isTrue);
      expect(draft.toFields(), {
        'type': 'answer',
        'questionId': 'pressure_bar',
        'value': 12,
        'authorUid': 'u1',
        'deviceId': 'dev-1',
        'baseRevision': 3,
        'clientCreatedAt': DateTime.utc(2026, 12, 4, 10),
      });
    });

    test('every rewrite of a draft carries the same content fields', () {
      final drafts = [
        InspectionEventDraft.answer(
          ids: ids,
          question: template.question('pressure_bar')!,
          value: 12,
          context: context,
        ),
        InspectionEventDraft.note(ids: ids, text: ' Kinked ', context: context),
        InspectionEventDraft.signature(
          ids: ids,
          signature: Signature([
            [for (var i = 0; i < 12; i++) SignaturePoint(i * 3, i * 2)],
          ]),
          context: context,
        ),
      ];
      for (final draft in drafts) {
        final first = draft.toFields();
        expect(eventContentFields.containsAll(first.keys), isTrue);
        expect(first.containsKey('receivedAt'), isFalse);
        // A retry later (other clock, same draft) must not change anything,
        // or the rules refuse the confirming rewrite.
        expect(draft.toFields(), first);
      }
      expect(drafts.map((d) => d.id).toSet(), hasLength(3));
    });

    test('invalid answers and empty notes are refused before writing', () {
      expect(
        () => InspectionEventDraft.answer(
          ids: ids,
          question: template.question('pressure_bar')!,
          value: 31,
          context: context,
        ),
        throwsA(isA<InvalidEventException>()),
      );
      expect(
        () => InspectionEventDraft.answer(
          ids: ids,
          question: template.question('seal_condition')!,
          value: 'cracked',
          context: context,
        ),
        throwsA(isA<InvalidEventException>()),
      );
      expect(
        () =>
            InspectionEventDraft.note(ids: ids, text: '   ', context: context),
        throwsA(isA<InvalidEventException>()),
      );
    });

    test('a tap is not a signature', () {
      expect(
        () => InspectionEventDraft.signature(
          ids: ids,
          signature: Signature([
            [const SignaturePoint(1, 1)],
          ]),
          context: context,
        ),
        throwsA(isA<InvalidEventException>()),
      );
    });

    StoredEvent answer(String id, String q, Object v, DateTime? at) =>
        StoredEvent(
          id: id,
          type: EventType.answer,
          questionId: q,
          value: v,
          authorUid: 'u1',
          receivedAt: at,
        );

    test('the runner applies events in server order, pending ones last', () {
      final state = RunnerState.fromEvents(template, [
        answer('01J00000000000000000000003', 'accessible', true, null),
        answer(
          '01J00000000000000000000002',
          'accessible',
          false,
          DateTime.utc(2026, 12, 4, 9, 1),
        ),
        answer(
          '01J00000000000000000000009',
          'hose_ok',
          false,
          DateTime.utc(2026, 12, 4, 9),
        ),
        answer(
          '01J00000000000000000000001',
          'hose_ok',
          true,
          DateTime.utc(2026, 12, 4, 9, 2),
        ),
        answer(
          '01J00000000000000000000004',
          'pressure_bar',
          99,
          DateTime.utc(2026, 12, 4, 9, 3),
        ),
        answer(
          '01J00000000000000000000005',
          'unknown',
          true,
          DateTime.utc(2026, 12, 4, 9, 3),
        ),
      ]);
      expect(state.answers, {'accessible': true, 'hose_ok': true});
      expect(state.pendingCount, 1);
    });

    test('previews the score from the folded answers', () {
      final state = RunnerState.fromEvents(template, [
        answer(
          '01J00000000000000000000001',
          'accessible',
          true,
          DateTime.utc(2026, 12, 4),
        ),
        answer(
          '01J00000000000000000000002',
          'pressure_bar',
          6,
          DateTime.utc(2026, 12, 4),
        ),
        answer(
          '01J00000000000000000000003',
          'seal_condition',
          'intact',
          DateTime.utc(2026, 12, 4),
        ),
        answer(
          '01J00000000000000000000004',
          'hose_ok',
          true,
          DateTime.utc(2026, 12, 4),
        ),
      ]);
      final result = scoreInspection(
        template,
        state.scoringInput(LocalDate.parse('2026-12-04')),
      );
      // The seal photo is still missing, so the preview is incomplete but
      // already lists the critical low-pressure finding.
      expect(result.result, InspectionResult.incomplete);
      expect(result.missingPhotos, ['seal_condition']);
      expect(
        result.failedRules.map((f) => f.rule.id),
        contains('low_pressure'),
      );
    });

    test('reads notes and the latest valid signature', () {
      final state = RunnerState.fromEvents(template, [
        StoredEvent.fromMap('01J00000000000000000000001', {
          'type': 'note',
          'value': 'Cabinet door sticks',
          'authorUid': 'u1',
          'receivedAt': DateTime.utc(2026, 12, 4),
        })!,
        StoredEvent.fromMap('01J00000000000000000000002', {
          'type': 'signature',
          'value': '0,0 10,10',
          'authorUid': 'u1',
          'receivedAt': DateTime.utc(2026, 12, 4),
        })!,
        StoredEvent.fromMap('01J00000000000000000000003', {
          'type': 'signature',
          'value': 'broken',
          'authorUid': 'u1',
          'receivedAt': DateTime.utc(2026, 12, 4),
        })!,
      ]);
      expect(state.notes.single.value, 'Cabinet door sticks');
      expect(state.signature!.encode(), '0,0 10,10');
      expect(
        StoredEvent.fromMap('x', {
          'type': 'teleport',
          'value': 1,
          'authorUid': 'u',
        }),
        isNull,
      );
    });
  });
}
