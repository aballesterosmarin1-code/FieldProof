import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:fieldproof_mobile/inspections/assignments_page.dart';
import 'package:fieldproof_mobile/inspections/inspection_repository.dart';
import 'package:fieldproof_mobile/inspections/runner_page.dart';
import 'package:fieldproof_mobile/inspections/scan_page.dart';
import 'package:fieldproof_mobile/sync/sync_queue.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_inspection_repository.dart';

const session = ActiveSession(
  uid: 'u1',
  email: 'luis.technician@acme-demo.example',
  membership: OrgMembership(orgId: 'acme', role: Role.technician),
);

final now = DateTime.utc(2026, 12, 4, 9);

Future<void> pump(
  WidgetTester tester,
  FakeInspectionRepository repo,
  Widget child,
) async {
  // A tall screen, so the whole checklist is built.
  tester.view.physicalSize = const Size(1080, 8000);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        inspectionRepositoryProvider.overrideWithValue(repo),
        clockProvider.overrideWithValue(() => now),
        syncQueueStoreProvider.overrideWithValue(
          MemorySyncQueueStore(installId: 'dev-test'),
        ),
      ],
      child: MaterialApp(home: Scaffold(body: child)),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> pumpRunner(
  WidgetTester tester,
  FakeInspectionRepository repo,
  Inspection i,
) => pump(
  tester,
  repo,
  RunnerPage(session: session, inspection: i, asset: extinguisher),
);

/// Scrolls the runner until [finder] is visible.
Future<void> reveal(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

/// Signs on the pad with one stroke of [moves] small steps.
Future<void> sign(WidgetTester tester, {int moves = 15}) async {
  final pad = find.byKey(const Key('signature-pad'));
  final gesture = await tester.startGesture(
    tester.getTopLeft(pad) + const Offset(20, 40),
  );
  for (var i = 0; i < moves; i++) {
    await gesture.moveBy(Offset(12, i.isEven ? 6 : -4));
  }
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  group('assignments', () {
    testWidgets('lists only my assignments, overdue first', (tester) async {
      final repo = FakeInspectionRepository(
        assignments: [
          inspection('later', dueAt: DateTime.utc(2026, 12, 9)),
          inspection(
            'late',
            dueAt: DateTime.utc(2026, 12, 2),
            status: 'in_progress',
          ),
          inspection('someone-else', assignees: ['u2']),
          inspection('unknown-asset', assetId: 'gone'),
        ],
      );
      await pump(tester, repo, const AssignmentsPage(session: session));

      final tiles = tester.widgetList<AssignmentTile>(
        find.byType(AssignmentTile),
      );
      expect(tiles.map((t) => t.inspection.id), [
        'late',
        'later',
        'unknown-asset',
      ]);
      expect(find.text('Overdue'), findsOneWidget);
      expect(find.text('Fire extinguisher · FE-AC10001'), findsNWidgets(2));
      expect(find.text('Asset gone'), findsOneWidget);
    });

    testWidgets('explains an empty list', (tester) async {
      await pump(
        tester,
        FakeInspectionRepository(),
        const AssignmentsPage(session: session),
      );
      expect(
        find.textContaining('No inspections are assigned'),
        findsOneWidget,
      );
    });

    testWidgets('opens the runner', (tester) async {
      final repo = FakeInspectionRepository(assignments: [inspection('i1')]);
      await pump(tester, repo, const AssignmentsPage(session: session));
      await tester.tap(find.byType(AssignmentTile));
      await tester.pumpAndSettle();
      expect(find.text('Quarterly fire extinguisher check'), findsOneWidget);
    });
  });

  group('QR lookup', () {
    Future<void> lookUp(WidgetTester tester, String code) async {
      await tester.enterText(find.byType(TextField), code);
      await tester.tap(find.text('Find asset'));
      await tester.pumpAndSettle();
    }

    testWidgets('finds the asset from the label URL and lists my open '
        'inspections of it', (tester) async {
      final repo = FakeInspectionRepository(
        assignments: [
          inspection('open'),
          inspection('done', status: 'approved'),
          inspection('other-asset', assetId: 'acme-asset-002'),
        ],
      );
      await pump(tester, repo, const ScanPage(session: session));
      expect(find.text('1 assets available offline.'), findsOneWidget);

      await lookUp(tester, ' fieldproof://asset/$qrToken ');
      expect(find.text('Fire extinguisher'), findsOneWidget);
      final tiles = tester.widgetList<AssignmentTile>(
        find.byType(AssignmentTile),
      );
      expect(tiles.map((t) => t.inspection.id), ['open']);

      await tester.tap(find.byType(AssignmentTile));
      await tester.pumpAndSettle();
      expect(find.byType(RunnerPage), findsOneWidget);
    });

    testWidgets('never accepts a serial number', (tester) async {
      await pump(
        tester,
        FakeInspectionRepository(),
        const ScanPage(session: session),
      );
      await lookUp(tester, 'FE-AC10001');
      expect(find.textContaining('not a FieldProof label'), findsOneWidget);
    });

    testWidgets('explains unknown labels and assets without work', (
      tester,
    ) async {
      await pump(
        tester,
        FakeInspectionRepository(),
        const ScanPage(session: session),
      );
      await lookUp(tester, 'Zz9yX8wV7uT6sR5qP4oN3mL2');
      expect(
        find.textContaining('No asset of your organization'),
        findsOneWidget,
      );

      await lookUp(tester, qrToken);
      expect(find.textContaining('No open inspection'), findsOneWidget);
    });
  });

  group('runner', () {
    testWidgets('saves a yes/no answer at once as an answer event', (
      tester,
    ) async {
      final repo = FakeInspectionRepository(
        assignments: [inspection('i1', revision: 3)],
      );
      await pumpRunner(tester, repo, inspection('i1', revision: 3));

      expect(find.text('Preview: Incomplete'), findsOneWidget);
      await tester.tap(find.text('Yes').first);
      await tester.pumpAndSettle();

      final (id, draft) = repo.written.single;
      expect(id, 'i1');
      expect(ulidPattern.hasMatch(draft.id), isTrue);
      expect(draft.toFields(), {
        'type': 'answer',
        'questionId': 'accessible',
        'value': true,
        'authorUid': 'u1',
        'deviceId': 'dev-test',
        'baseRevision': 3,
        'clientCreatedAt': now,
      });
      expect(
        find.textContaining('1 change is saved on this device'),
        findsOneWidget,
      );

      // Tapping the selected answer again writes nothing.
      await tester.tap(find.text('Yes').first);
      await tester.pumpAndSettle();
      expect(repo.written, hasLength(1));
    });

    testWidgets('saves choices and numbers, and refuses numbers out of '
        'bounds', (tester) async {
      final repo = FakeInspectionRepository(assignments: [inspection('i1')]);
      await pumpRunner(tester, repo, inspection('i1'));

      final value = find.widgetWithText(TextField, 'Value');
      await tester.enterText(value, '31');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('Enter a number from 0 to 30.'), findsOneWidget);
      expect(repo.written, isEmpty);

      await tester.enterText(value, '6,5');
      await tester.tap(find.byTooltip('Save answer').first);
      await tester.pumpAndSettle();
      await reveal(tester, find.text('Damaged'));
      await tester.tap(find.text('Damaged'));
      await tester.pumpAndSettle();

      expect(repo.written.map((w) => (w.$2.questionId, w.$2.value)), [
        ('pressure_bar', 6.5),
        ('seal_condition', 'damaged'),
      ]);
      await reveal(tester, find.text('Preview: Incomplete'));
      expect(
        find.textContaining('CRITICAL: Take out of service'),
        findsOneWidget,
      );
      expect(find.textContaining('MAJOR: Inspect contents'), findsOneWidget);
    });

    testWidgets('shows answers already on the server', (tester) async {
      final repo = FakeInspectionRepository(assignments: [inspection('i1')])
        ..addStored(
          'i1',
          StoredEvent(
            id: '01JF0000000000000000000001',
            type: EventType.answer,
            questionId: 'pressure_bar',
            value: 12,
            authorUid: 'u2',
            receivedAt: DateTime.utc(2026, 12, 4, 8),
          ),
        );
      await pumpRunner(tester, repo, inspection('i1'));
      expect(find.widgetWithText(TextField, '12'), findsOneWidget);
      expect(find.textContaining('saved on this device'), findsNothing);
    });

    testWidgets('adds notes and a signature', (tester) async {
      final repo = FakeInspectionRepository(assignments: [inspection('i1')]);
      await pumpRunner(tester, repo, inspection('i1'));

      await reveal(tester, find.widgetWithText(TextField, 'Add a note'));
      await tester.enterText(
        find.widgetWithText(TextField, 'Add a note'),
        '  Cabinet door sticks ',
      );
      await tester.tap(find.byTooltip('Add note'));
      await tester.pumpAndSettle();
      expect(find.text('Cabinet door sticks'), findsOneWidget);

      await reveal(tester, find.text('Save signature'));
      await sign(tester);
      await tester.tap(find.text('Save signature'));
      await tester.pumpAndSettle();

      expect(repo.written.map((w) => w.$2.type), [
        EventType.note,
        EventType.signature,
      ]);
      expect(repo.written.first.$2.value, 'Cabinet door sticks');
      expect(
        Signature.decode(repo.written.last.$2.value as String).pointCount,
        greaterThanOrEqualTo(10),
      );
      expect(find.textContaining('Signed.'), findsOneWidget);
    });

    testWidgets('a tap on the pad is not saved as a signature', (tester) async {
      final repo = FakeInspectionRepository(assignments: [inspection('i1')]);
      await pumpRunner(tester, repo, inspection('i1'));
      await reveal(tester, find.text('Save signature'));
      await tester.tap(find.byKey(const Key('signature-pad')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save signature'));
      await tester.pumpAndSettle();
      expect(repo.written, isEmpty);
      expect(find.textContaining('a tap is not a signature'), findsOneWidget);
    });

    testWidgets('is read-only once submitted', (tester) async {
      final submitted = inspection('i1', status: 'submitted');
      final repo = FakeInspectionRepository(assignments: [submitted]);
      await pumpRunner(tester, repo, submitted);

      expect(
        find.text('This inspection can no longer be changed.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Yes').first);
      await tester.pumpAndSettle();
      expect(repo.written, isEmpty);
      expect(find.byKey(const Key('signature-pad')), findsNothing);
      expect(find.widgetWithText(TextField, 'Add a note'), findsNothing);
    });

    testWidgets('drops an answer the server refused and says so', (
      tester,
    ) async {
      final repo = FakeInspectionRepository(
        assignments: [inspection('i1')],
        refuseWrites: true,
      );
      await pumpRunner(tester, repo, inspection('i1'));
      await tester.tap(find.text('No').first);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('The server refused this change'),
        findsOneWidget,
      );
      expect(find.textContaining('saved on this device'), findsNothing);
    });
  });
}
