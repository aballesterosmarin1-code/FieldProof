import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:fieldproof_mobile/inspections/inspection_repository.dart';
import 'package:fieldproof_mobile/inspections/runner_page.dart';
import 'package:fieldproof_mobile/inspections/submission.dart';
import 'package:fieldproof_mobile/sync/sync_queue.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_inspection_repository.dart';

const _session = ActiveSession(
  uid: 'u1',
  email: 'luis.technician@acme-demo.example',
  membership: OrgMembership(orgId: 'acme', role: Role.technician),
);

/// Records calls; answers with [next] (a result or a refusal).
final class FakeSubmissionService implements SubmissionService {
  final List<(String, int)> calls = [];
  Object next = const SubmitResult(
    result: 'pass_with_findings',
    reinspectionDue: '2027-02-02',
    created: true,
  );

  @override
  Future<SubmitResult> submit({
    required String inspectionId,
    required int revision,
  }) async {
    calls.add((inspectionId, revision));
    final next = this.next;
    if (next is SubmitRefused) throw next;
    return next as SubmitResult;
  }
}

/// Luis's five answers, all received by the server.
FakeInspectionRepository _answered() {
  final repo = FakeInspectionRepository(
    assignments: [inspection('i1', status: 'in_progress', revision: 5)],
  );
  const answers = {
    'accessible': true,
    'pressure_bar': 12,
    'seal_condition': 'intact',
    'hose_ok': true,
    'label_readable': true,
  };
  var n = 1;
  for (final MapEntry(:key, :value) in answers.entries) {
    repo.addStored(
      'i1',
      StoredEvent(
        id: '01JF000000000000000000000$n',
        type: EventType.answer,
        questionId: key,
        value: value,
        authorUid: 'u1',
        receivedAt: DateTime.utc(2026, 12, 4, 8, n++),
      ),
    );
  }
  return repo;
}

Future<void> _pump(
  WidgetTester tester,
  FakeInspectionRepository repo,
  FakeSubmissionService service,
) async {
  tester.view.physicalSize = const Size(1080, 9000);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        inspectionRepositoryProvider.overrideWithValue(repo),
        clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 4, 9)),
        syncQueueStoreProvider.overrideWithValue(
          MemorySyncQueueStore(installId: 'dev-test'),
        ),
        submissionServiceProvider.overrideWithValue(service),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: RunnerPage(
            session: _session,
            inspection: repo.assignments.single,
            asset: extinguisher,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder get _submitButton =>
    find.widgetWithText(FilledButton, 'Submit inspection');

Future<void> _submitAndConfirm(WidgetTester tester) async {
  await tester.ensureVisible(_submitButton);
  await tester.tap(_submitButton);
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(FilledButton, 'Submit'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('submits at the revision the technician saw and shows the '
      'server result', (tester) async {
    final service = FakeSubmissionService();
    await _pump(tester, _answered(), service);
    await _submitAndConfirm(tester);
    expect(service.calls, [('i1', 5)]);
    expect(
      find.text(
        'Submitted. Server result: Pass with findings · next inspection '
        '2027-02-02.',
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('submit-card')), findsNothing);
  });

  testWidgets('sends nothing when the confirmation is cancelled', (
    tester,
  ) async {
    final service = FakeSubmissionService();
    await _pump(tester, _answered(), service);
    await tester.ensureVisible(_submitButton);
    await tester.tap(_submitButton);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(service.calls, isEmpty);
  });

  testWidgets('waits while the server has not folded every event', (
    tester,
  ) async {
    final repo = FakeInspectionRepository(
      assignments: [inspection('i1', status: 'in_progress', revision: 4)],
    );
    final service = FakeSubmissionService();
    final answered = _answered();
    // Same five events, but the inspection still says revision 4.
    await _pump(tester, repo..copyEventsFrom(answered, 'i1'), service);
    expect(
      find.text('The server is still checking the latest answers.'),
      findsOneWidget,
    );
    expect(tester.widget<FilledButton>(_submitButton).onPressed, isNull);
  });

  testWidgets('explains a refusal with the missing questions', (tester) async {
    final service = FakeSubmissionService()
      ..next = const SubmitRefused(
        SubmitRefusalReason.incomplete,
        missingPhotos: ['seal_condition'],
      );
    await _pump(tester, _answered(), service);
    await _submitAndConfirm(tester);
    expect(
      find.text('Some required answers or photos are missing.'),
      findsOneWidget,
    );
    expect(
      find.text('• Photo missing: Condition of the tamper seal'),
      findsOneWidget,
    );
    // Still open: the technician can fix it and try again.
    expect(tester.widget<FilledButton>(_submitButton).onPressed, isNotNull);
  });

  testWidgets('says submitting needs a connection when offline', (
    tester,
  ) async {
    final service = FakeSubmissionService()
      ..next = const SubmitRefused(SubmitRefusalReason.offline);
    await _pump(tester, _answered(), service);
    await _submitAndConfirm(tester);
    expect(
      find.textContaining('Submitting needs a connection. Your answers'),
      findsOneWidget,
    );
  });

  testWidgets('offers no submission on a submitted inspection', (tester) async {
    final repo = FakeInspectionRepository(
      assignments: [inspection('i1', status: 'submitted', revision: 5)],
    );
    await _pump(tester, repo, FakeSubmissionService());
    expect(find.byKey(const ValueKey('submit-card')), findsNothing);
    expect(
      find.text('This inspection can no longer be changed.'),
      findsOneWidget,
    );
  });

  testWidgets('the preview counts photos the server accepted', (tester) async {
    final repo = _answered();
    await _pump(tester, repo, FakeSubmissionService());
    expect(find.text('1 required photo missing.'), findsOneWidget);
    expect(find.text('Preview: Incomplete'), findsOneWidget);
    PhotoRecord record(String id, PhotoRecordStatus status) => PhotoRecord(
      photoId: id,
      status: status,
      questionId: 'seal_condition',
      uploadedBy: 'u1',
      uploadedAt: DateTime.utc(2026, 12, 4, 8),
      processedAt: DateTime.utc(2026, 12, 4, 8),
      reason: status == PhotoRecordStatus.rejected
          ? PhotoRejectionReason.tooLarge
          : null,
      photoPath: status == PhotoRecordStatus.accepted ? 'p.jpg' : null,
      thumbPath: status == PhotoRecordStatus.accepted ? 't.jpg' : null,
    );
    repo.setPhotoRecords('i1', [
      record('01JFPH0T0000000000000000AA', PhotoRecordStatus.rejected),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('1 required photo missing.'), findsOneWidget);
    repo.setPhotoRecords('i1', [
      record('01JFPH0T0000000000000000AA', PhotoRecordStatus.rejected),
      record('01JFPH0T0000000000000000AB', PhotoRecordStatus.accepted),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('1 required photo missing.'), findsNothing);
    expect(find.text('Preview: Pass'), findsOneWidget);
  });

  test('maps unknown refusal reasons to other', () {
    expect(
      SubmitRefusalReason.fromWire('stale_revision'),
      SubmitRefusalReason.staleRevision,
    );
    expect(SubmitRefusalReason.fromWire('nope'), SubmitRefusalReason.other);
    expect(SubmitRefusalReason.fromWire(null), SubmitRefusalReason.other);
  });
}
