import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:fieldproof_auth/testing.dart';
import 'package:fieldproof_console/app.dart';
import 'package:fieldproof_console/conflicts/conflict_repository.dart';
import 'package:fieldproof_console/photos/photo_repository.dart';
import 'package:fieldproof_console/review/firebase_review_repository.dart';
import 'package:fieldproof_console/review/review_repository.dart';
import 'package:fieldproof_console/templates/template_repository.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_conflict_repository.dart';
import 'support/fake_photo_repository.dart';
import 'support/fake_review_repository.dart';
import 'support/fake_template_repository.dart';

const _supervisor = ActiveSession(
  uid: 'u-priya',
  email: 'priya.supervisor@acme-demo.example',
  membership: OrgMembership(orgId: 'acme', role: Role.supervisor),
);

final _now = DateTime.utc(2026, 12, 11, 12);

ReviewItem _item(
  String id, {
  String status = 'in_progress',
  DateTime? dueAt,
  DateTime? submittedAt,
  String? submittedBy,
  String? result,
  String? reinspectionDue,
  int openConflicts = 0,
}) => ReviewItem(
  inspectionId: id,
  assetId: 'asset-$id',
  templateId: 'extinguisher-quarterly',
  templateVersion: 1,
  status: status,
  assignees: const ['luis', 'mara'],
  dueAt: dueAt,
  submittedAt: submittedAt,
  submittedBy: submittedBy,
  result: result,
  reinspectionDue: reinspectionDue,
  openConflicts: openConflicts,
);

Future<FakeReviewRepository> _open(WidgetTester tester) async {
  final review = FakeReviewRepository();
  review.submitted.addAll([
    _item(
      'late',
      status: 'submitted',
      submittedAt: DateTime.utc(2026, 12, 11, 9, 4),
      submittedBy: 'mara',
      result: 'fail',
      reinspectionDue: '2026-12-18',
    ),
    _item(
      'early',
      status: 'submitted',
      submittedAt: DateTime.utc(2026, 12, 10, 16, 30),
      submittedBy: 'luis',
      result: 'pass_with_findings',
      reinspectionDue: '2027-02-08',
    ),
  ]);
  review.open.addAll([
    _item('future', dueAt: DateTime.utc(2026, 12, 12)),
    _item('days', status: 'assigned', dueAt: DateTime.utc(2026, 12, 8, 12)),
    _item('hours', dueAt: DateTime.utc(2026, 12, 11, 7), openConflicts: 2),
  ]);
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
        conflictRepositoryProvider.overrideWithValue(FakeConflictRepository()),
        templateRepositoryProvider.overrideWithValue(FakeTemplateRepository()),
        reviewRepositoryProvider.overrideWithValue(review),
        reviewClockProvider.overrideWithValue(() => _now),
      ],
      child: const FieldProofConsoleApp(),
    ),
  );
  await tester.pumpAndSettle();
  return review;
}

List<String> _tileKeys(WidgetTester tester, String prefix) => [
  for (final tile in tester.widgetList<ListTile>(find.byType(ListTile)))
    if (tile.key case ValueKey<String>(:final value)
        when value.startsWith(prefix))
      value,
];

void main() {
  group('review queue', () {
    testWidgets('shows counts and the submitted queue, oldest first', (
      tester,
    ) async {
      await _open(tester);
      expect(find.text('Submitted (2)'), findsOneWidget);
      expect(find.text('Conflicts (0)'), findsOneWidget);
      expect(find.text('Overdue (2)'), findsOneWidget);

      expect(_tileKeys(tester, 'submitted-'), [
        'submitted-early',
        'submitted-late',
      ]);
      expect(
        find.text('Asset asset-early · Pass with findings'),
        findsOneWidget,
      );
      expect(
        find.text(
          'Submitted 2026-12-11 09:04 UTC by mara · next inspection '
          '2026-12-18 · extinguisher-quarterly v1',
        ),
        findsOneWidget,
      );
    });

    testWidgets('lists overdue open inspections, most overdue first', (
      tester,
    ) async {
      await _open(tester);
      await tester.tap(find.text('Overdue (2)'));
      await tester.pumpAndSettle();
      expect(_tileKeys(tester, 'overdue-'), ['overdue-days', 'overdue-hours']);
      expect(
        find.text(
          'Not started · overdue by 3 days (due 2026-12-08 12:00 UTC) · '
          'luis, mara',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'In progress · overdue by 5 hours (due 2026-12-11 07:00 UTC) · '
          'blocked by conflicts · luis, mara',
        ),
        findsOneWidget,
      );
    });

    testWidgets('follows live changes', (tester) async {
      final review = await _open(tester);
      review.submitted.clear();
      review.emit();
      await tester.pumpAndSettle();
      expect(find.text('Submitted (0)'), findsOneWidget);
      expect(find.text('Nothing waiting for review.'), findsOneWidget);
    });

    testWidgets('opens the photos of a submitted inspection', (tester) async {
      await _open(tester);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('submitted-late')),
          matching: find.text('Photos'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('asset-late'), findsWidgets);
    });
  });

  group('queue helpers', () {
    test('overdue: open, past due only; submitted never', () {
      final items = [
        _item('a', dueAt: _now),
        _item('b', dueAt: _now.subtract(const Duration(seconds: 1))),
        _item('c', status: 'submitted', dueAt: DateTime.utc(2026)),
        _item('d'),
        _item('e', status: 'assigned', dueAt: DateTime.utc(2026)),
      ];
      expect(
        [for (final i in overdueItems(items, _now)) i.inspectionId],
        ['e', 'b'],
      );
    });

    test('overdue wording', () {
      expect(overdueBy(_now, _now), 'overdue by 1 minute');
      expect(
        overdueBy(_now.subtract(const Duration(minutes: 59)), _now),
        'overdue by 59 minutes',
      );
      expect(
        overdueBy(_now.subtract(const Duration(hours: 1)), _now),
        'overdue by 1 hour',
      );
      expect(
        overdueBy(_now.subtract(const Duration(hours: 49)), _now),
        'overdue by 2 days',
      );
    });

    test('submitted: oldest first, unknown times last', () {
      final items = sortSubmitted([
        _item('x', status: 'submitted'),
        _item('y', status: 'submitted', submittedAt: DateTime.utc(2026, 12, 2)),
        _item('z', status: 'submitted', submittedAt: DateTime.utc(2026, 12, 1)),
        _item('w', status: 'in_progress', submittedAt: DateTime.utc(2026)),
      ]);
      expect([for (final i in items) i.inspectionId], ['z', 'y', 'x']);
    });

    test('reads stored inspections defensively', () {
      final item = reviewItemFrom('insp_1', {
        'assetId': 'acme-asset-007',
        'templateId': 'extinguisher-quarterly',
        'templateVersion': 2,
        'status': 'submitted',
        'assignees': ['luis', 7],
        'dueAt': Timestamp.fromDate(DateTime.utc(2026, 12, 20)),
        'submittedAt': Timestamp.fromDate(DateTime.utc(2026, 12, 11, 9)),
        'submittedBy': 'luis',
        'result': 'pass',
        'reinspectionDue': '2027-03-11',
        'openConflicts': 0,
      });
      expect(item.assignees, ['luis']);
      expect(item.submittedAt, DateTime.utc(2026, 12, 11, 9));
      expect(item.templateVersion, 2);
      final broken = reviewItemFrom('insp_2', {
        'templateVersion': 'two',
        'dueAt': '2026-12-20',
        'result': 3,
      });
      expect(broken.templateVersion, 0);
      expect(broken.dueAt, isNull);
      expect(broken.result, isNull);
      expect(resultLabel(null), 'No result');
    });
  });
}
