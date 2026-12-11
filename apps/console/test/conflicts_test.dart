import 'dart:convert';
import 'dart:io';

import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:fieldproof_auth/testing.dart';
import 'package:fieldproof_console/app.dart';
import 'package:fieldproof_console/conflicts/answer_text.dart';
import 'package:fieldproof_console/conflicts/conflict_repository.dart';
import 'package:fieldproof_console/photos/photo_repository.dart';
import 'package:fieldproof_console/review/review_repository.dart';
import 'package:fieldproof_console/templates/template_repository.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_conflict_repository.dart';
import 'support/fake_review_repository.dart';
import 'support/fake_photo_repository.dart';
import 'support/fake_template_repository.dart';

const _supervisor = ActiveSession(
  uid: 'u-priya',
  email: 'priya.supervisor@acme-demo.example',
  membership: OrgMembership(orgId: 'acme', role: Role.supervisor),
);

Map<String, Object?> _extinguisher() => jsonDecode(
  File('../../fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json')
      .readAsStringSync(),
) as Map<String, Object?>;

const _inspection = InspectionWithConflicts(
  inspectionId: 'insp_1',
  assetId: 'acme-asset-007',
  templateId: 'extinguisher-quarterly',
  templateVersion: 1,
  assignees: ['luis', 'mara'],
  openConflicts: 1,
);

ConflictCandidate _candidate(
  String eventId,
  String author,
  Object value,
  int revision,
  int baseRevision,
) => ConflictCandidate(
  eventId: eventId,
  authorUid: author,
  deviceId: '$author-phone',
  value: value,
  revision: revision,
  baseRevision: baseRevision,
  receivedAt: DateTime.utc(2026, 12, 9, 9, revision),
);

OpenConflict _hose({String digest = 'd1', bool withAna = false}) =>
    OpenConflict(
      conflictId: 'C-HOSE',
      questionId: 'hose_ok',
      digest: digest,
      openedAtRevision: 6,
      candidates: [
        _candidate('E-LUIS', 'luis', true, 4, 3),
        _candidate('E-MARA', 'mara', false, 6, 0),
        if (withAna) _candidate('E-ANA', 'ana', true, 7, 1),
      ],
    );

Future<FakeConflictRepository> _open(
  WidgetTester tester, {
  List<OpenConflict>? conflicts,
  bool foldImmediately = false,
  bool withTemplate = true,
}) async {
  final repo = FakeConflictRepository()..foldImmediately = foldImmediately;
  repo.seed(_inspection, conflicts ?? [_hose()]);
  final templates = FakeTemplateRepository();
  if (withTemplate) templates.seed('acme', _extinguisher());
  tester.view.physicalSize = const Size(1280, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authGatewayProvider.overrideWithValue(
          FakeAuthGateway(initial: _supervisor),
        ),
        photoRepositoryProvider.overrideWithValue(FakePhotoRepository()),
        reviewRepositoryProvider.overrideWithValue(FakeReviewRepository()),
        conflictRepositoryProvider.overrideWithValue(repo),
        templateRepositoryProvider.overrideWithValue(templates),
      ],
      child: const FieldProofConsoleApp(),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.textContaining('Conflicts ('));
  await tester.pumpAndSettle();
  return repo;
}

Future<void> _openResolver(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FilledButton, 'Resolve'));
  await tester.pumpAndSettle();
}

Finder _choose(String eventId) => find.descendant(
  of: find.byKey(ValueKey('candidate-$eventId')),
  matching: find.widgetWithText(OutlinedButton, 'Choose'),
);

Future<void> _chooseAndConfirm(WidgetTester tester, String eventId) async {
  await tester.tap(_choose(eventId));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(FilledButton, 'Use this answer'));
  await tester.pumpAndSettle();
}

void main() {
  group('Assignments area', () {
    testWidgets('lists inspections with open conflicts', (tester) async {
      await _open(tester);
      expect(find.text('Review queue'), findsOneWidget);
      expect(find.text('Conflicts (1)'), findsOneWidget);
      expect(find.text('Asset acme-asset-007'), findsOneWidget);
      expect(
        find.text('1 open conflict · extinguisher-quarterly v1 · luis, mara'),
        findsOneWidget,
      );
    });

    testWidgets('says when nothing is waiting', (tester) async {
      await _open(tester, conflicts: []);
      expect(find.text('No open conflicts.'), findsOneWidget);
    });
  });

  group('resolver', () {
    testWidgets('shows each answer with its author, device and time', (
      tester,
    ) async {
      await _open(tester);
      await _openResolver(tester);

      expect(
        find.text('Is the hose free of cracks and blockages?'),
        findsOneWidget,
      );
      expect(find.text('hose_ok · 2 different answers'), findsOneWidget);
      expect(find.text('Yes'), findsOneWidget);
      expect(find.text('No'), findsOneWidget);
      expect(
        find.text(
          'by mara on mara-phone · received 2026-12-09 09:06 UTC · had seen '
          'revision 0',
        ),
        findsOneWidget,
      );
    });

    testWidgets('shows question IDs and raw values without the template', (
      tester,
    ) async {
      await _open(tester, withTemplate: false);
      await _openResolver(tester);
      expect(find.text('hose_ok'), findsOneWidget);
      expect(find.text('true'), findsOneWidget);
      expect(find.text('false'), findsOneWidget);
    });

    testWidgets('sends nothing when the confirmation is cancelled', (
      tester,
    ) async {
      final repo = await _open(tester);
      await _openResolver(tester);
      await tester.tap(_choose('E-MARA'));
      await tester.pumpAndSettle();
      expect(find.textContaining('“No” by mara becomes the answer'), findsOne);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(repo.calls, isEmpty);
    });

    testWidgets('records the choice and drops the conflict once folded', (
      tester,
    ) async {
      final repo = await _open(tester, foldImmediately: true);
      await _openResolver(tester);
      await _chooseAndConfirm(tester, 'E-MARA');

      expect(repo.decisions, {'C-HOSE': 'E-MARA'});
      expect(
        find.text('No open conflicts left on this inspection.'),
        findsOneWidget,
      );
    });

    testWidgets('locks the conflict while the server has not folded yet', (
      tester,
    ) async {
      final repo = await _open(tester);
      await _openResolver(tester);
      await _chooseAndConfirm(tester, 'E-LUIS');

      expect(find.textContaining('Decision saved.'), findsOneWidget);
      expect(
        tester.widget<OutlinedButton>(_choose('E-MARA')).onPressed,
        isNull,
      );
      expect(repo.calls, hasLength(1));
    });

    testWidgets('explains a stale conflict and decides on the updated one', (
      tester,
    ) async {
      final repo = await _open(tester);
      await _openResolver(tester);
      // Ana joins while the supervisor is reading; the conflict on screen
      // is replaced by the stream, but a decision already in the dialog
      // carries the old digest.
      await tester.tap(_choose('E-MARA'));
      await tester.pumpAndSettle();
      repo.conflicts['insp_1'] = [_hose(digest: 'd2', withAna: true)];
      await tester.tap(find.widgetWithText(FilledButton, 'Use this answer'));
      await tester.pumpAndSettle();

      expect(
        find.text(ResolveRefusalReason.staleConflict.explanation),
        findsOneWidget,
      );
      expect(repo.decisions, isEmpty);

      repo.replace('insp_1', _hose(digest: 'd2', withAna: true));
      await tester.pumpAndSettle();
      expect(find.text('hose_ok · 3 different answers'), findsOneWidget);
      await _chooseAndConfirm(tester, 'E-ANA');
      expect(repo.decisions, {'C-HOSE': 'E-ANA'});
      expect(
        find.text(ResolveRefusalReason.staleConflict.explanation),
        findsNothing,
      );
    });

    testWidgets('explains other refusals', (tester) async {
      final repo = await _open(tester);
      await _openResolver(tester);
      repo.nextRefusal = const ResolveRefused(
        ResolveRefusalReason.alreadyResolved,
        'already',
      );
      await _chooseAndConfirm(tester, 'E-LUIS');
      expect(
        find.text(ResolveRefusalReason.alreadyResolved.explanation),
        findsOneWidget,
      );
      // Still open for another try.
      expect(
        tester.widget<OutlinedButton>(_choose('E-LUIS')).onPressed,
        isNotNull,
      );
    });
  });

  group('answer text', () {
    final template = TemplateVersion.fromJson(_extinguisher());
    Question q(String id) => template.questions.firstWhere((q) => q.id == id);

    test('reads like the runner', () {
      expect(describeAnswer(q('hose_ok'), true), 'Yes');
      expect(describeAnswer(q('hose_ok'), false), 'No');
      expect(describeAnswer(q('seal_condition'), 'damaged'), 'Damaged');
      expect(describeAnswer(q('seal_condition'), 'gone'), 'gone');
      expect(describeAnswer(q('pressure_bar'), 12), '12 bar');
      expect(describeAnswer(q('pressure_bar'), 12.0), '12 bar');
      expect(describeAnswer(q('pressure_bar'), 12.5), '12.5 bar');
      expect(describeAnswer(q('remarks'), 'dented'), '“dented”');
      expect(describeAnswer(null, 7), '7');
      expect(describeAnswer(null, 'x'), 'x');
    });

    test('formats receipt times in UTC', () {
      expect(
        describeReceivedAt(DateTime.parse('2026-12-09T10:04:30+01:00')),
        '2026-12-09 09:04 UTC',
      );
      expect(describeReceivedAt(null), 'unknown time');
    });
  });
}
