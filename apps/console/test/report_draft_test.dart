import 'package:fieldproof_console/reports/firebase_report_draft_repository.dart';
import 'package:fieldproof_console/reports/report_draft_page.dart';
import 'package:fieldproof_console/reports/report_draft_repository.dart';
import 'package:fieldproof_console/review/review_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_report_draft_repository.dart';

const _item = ReviewItem(
  inspectionId: 'insp_1',
  assetId: 'EXT-0412',
  templateId: 'extinguisher-quarterly',
  templateVersion: 1,
  status: 'submitted',
  assignees: ['luis', 'mara'],
  dueAt: null,
  result: 'fail',
  reinspectionDue: '2026-12-21',
);

const _content = ReportDraftContent(
  summary:
      'Failed with 2 findings; the most serious is critical. '
      'Next inspection is due 2026-12-21.',
  findings: [
    ReportFinding(
      questionId: 'pressure_bar',
      text: 'Gauge pressure Recorded answer: 6 bar.',
    ),
    ReportFinding(
      questionId: 'seal_condition',
      text: 'Condition of the tamper seal Recorded answer: Damaged.',
    ),
  ],
  nextSteps: [
    'Take out of service and recharge',
    'Inspect contents and replace the seal',
  ],
  limitations: ['Based only on the recorded answers and notes.'],
  reinspectionDue: '2026-12-21',
);

ReportDraft _draft({
  String id = 'rpt_1',
  ReportDraftStatus status = ReportDraftStatus.draft,
  ReportDraftContent? content = _content,
  List<DraftIssue> issues = const [],
}) => ReportDraft(
  draftId: id,
  inspectionId: 'insp_1',
  status: status,
  model: 'mock-report@1',
  promptVersion: 'report-draft.v1',
  content: content,
  issues: issues,
  allowedActions: const [
    'Take out of service and recharge',
    'Inspect contents and replace the seal',
  ],
  prompts: const {
    'pressure_bar': 'Gauge pressure',
    'seal_condition': 'Condition of the tamper seal',
  },
);

Future<FakeReportDraftRepository> _open(
  WidgetTester tester, {
  List<ReportDraft> drafts = const [],
}) async {
  final repo = FakeReportDraftRepository();
  drafts.forEach(repo.add);
  tester.view.physicalSize = const Size(1280, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [reportDraftRepositoryProvider.overrideWithValue(repo)],
      child: const MaterialApp(
        home: ReportDraftPage(orgId: 'acme', item: _item),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return repo;
}

void main() {
  test('explains an exhausted AI budget', () {
    final reason = DraftRefusalReason.fromWire('ai_budget_exhausted');
    expect(reason, DraftRefusalReason.aiBudgetExhausted);
    expect(reason.explanation, contains('budget'));
    expect(reason.explanation, contains('yourself'));
  });

  testWidgets('requests a draft and shows it with the AI label', (
    tester,
  ) async {
    final repo = await _open(tester);
    expect(find.byKey(const ValueKey('draft-label')), findsNothing);
    repo.nextDraft = _draft();
    await tester.tap(find.byKey(const ValueKey('request-draft')));
    await tester.pumpAndSettle();
    expect(repo.requests, 1);
    expect(find.text(draftLabel), findsOneWidget);
    expect(find.text('Gauge pressure'), findsOneWidget);
    expect(find.textContaining('Next inspection: 2026-12-21'), findsOneWidget);
  });

  testWidgets('approves unchanged content without sending it', (tester) async {
    final repo = await _open(tester, drafts: [_draft()]);
    await tester.tap(find.byKey(const ValueKey('approve-draft')));
    await tester.pumpAndSettle();
    expect(repo.reviews.single, (
      draftId: 'rpt_1',
      approve: true,
      content: null,
      note: null,
    ));
    expect(find.byKey(const ValueKey('approved-draft')), findsOneWidget);
    expect(find.text('Approved by u-priya'), findsOneWidget);
  });

  testWidgets('sends edits and unchecked next steps', (tester) async {
    final repo = await _open(tester, drafts: [_draft()]);
    await tester.enterText(
      find.byKey(const ValueKey('finding-pressure_bar')),
      'Gauge in the red zone at 6 bar.',
    );
    await tester.tap(
      find.byKey(const ValueKey('step-Inspect contents and replace the seal')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('approve-draft')));
    await tester.pumpAndSettle();
    final sent = repo.reviews.single.content!;
    expect(sent.findings.first.text, 'Gauge in the red zone at 6 bar.');
    expect(sent.nextSteps, ['Take out of service and recharge']);
    expect(sent.summary, _content.summary);
    expect(find.text('Approved by u-priya with edits'), findsOneWidget);
  });

  testWidgets('explains refused edits issue by issue', (tester) async {
    final repo = await _open(tester, drafts: [_draft()]);
    repo.editRefusal = const DraftRefused(
      DraftRefusalReason.invalidEdit,
      'invalid',
      issues: [
        DraftIssue(code: 'contradicts_result', path: 'summary', ref: 'fail'),
      ],
    );
    await tester.enterText(
      find.byKey(const ValueKey('draft-summary')),
      'No defects found.',
    );
    await tester.tap(find.byKey(const ValueKey('approve-draft')));
    await tester.pumpAndSettle();
    expect(
      find.text(DraftRefusalReason.invalidEdit.explanation),
      findsOneWidget,
    );
    expect(
      find.text('• summary contradicts the inspection result.'),
      findsOneWidget,
    );
    // Still editable.
    expect(find.byKey(const ValueKey('approve-draft')), findsOneWidget);
  });

  testWidgets('rejects only with a reason', (tester) async {
    final repo = await _open(tester, drafts: [_draft()]);
    await tester.tap(find.byKey(const ValueKey('reject-draft')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reject-confirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reject-reason')), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('reject-reason')),
      'Too vague',
    );
    await tester.tap(find.byKey(const ValueKey('reject-confirm')));
    await tester.pumpAndSettle();
    expect(repo.reviews.single.note, 'Too vague');
    expect(repo.reviews.single.approve, isFalse);
    // Back to requesting, with the rejected draft in the history.
    expect(find.byKey(const ValueKey('request-draft')), findsOneWidget);
    expect(find.textContaining('Note: Too vague'), findsOneWidget);
  });

  testWidgets('points to the manual path when drafting fails', (tester) async {
    final repo = await _open(tester);
    repo.nextRefusal = const DraftRefused(
      DraftRefusalReason.modelUnavailable,
      'down',
    );
    await tester.tap(find.byKey(const ValueKey('request-draft')));
    await tester.pumpAndSettle();
    expect(
      find.text(DraftRefusalReason.modelUnavailable.explanation),
      findsOneWidget,
    );

    repo.nextDraft = _draft(
      id: 'rpt_inv_1',
      status: ReportDraftStatus.invalid,
      content: null,
      issues: const [
        DraftIssue(
          code: 'missing_finding',
          path: 'findings',
          ref: 'pressure_bar',
        ),
      ],
    );
    await tester.tap(find.byKey(const ValueKey('request-draft')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('draft-refused')), findsOneWidget);
    expect(
      find.text('• No finding for failed question pressure_bar.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('draft-label')), findsNothing);
  });

  test('reads stored drafts defensively', () {
    final draft = reportDraftFrom('rpt_x', {
      'inspectionId': 'insp_1',
      'status': 'draft',
      'model': 'mock-report@1',
      'promptVersion': 'report-draft.v1',
      'content': _content.toJson(),
      'issues': [
        {'code': 'too_long', 'path': 'summary'},
        'junk',
      ],
      'facts': {
        'allowedActions': ['A'],
        'questions': [
          {'questionId': 'q1', 'prompt': 'Q one'},
        ],
      },
      'decision': null,
    });
    expect(draft.content, _content);
    expect(draft.issues.single.code, 'too_long');
    expect(draft.allowedActions, ['A']);
    expect(draft.prompts, {'q1': 'Q one'});
    expect(
      reportDraftFrom('rpt_y', {'status': 42}).status,
      ReportDraftStatus.unknown,
    );
    expect(draft.report, isNull);
    final locked = reportDraftFrom('rpt_z', {
      'status': 'approved',
      'report': {'reportId': 'rep_1', 'sha256': 'f' * 64},
    });
    expect(locked.report?.reportId, 'rep_1');
    expect(locked.report?.sha256, 'f' * 64);
    expect(
      reportDraftFrom('rpt_w', {
        'report': {'reportId': 7},
      }).report,
      isNull,
    );
  });

  Future<FakeReportDraftRepository> openApproved(WidgetTester tester) async {
    final repo = await _open(tester, drafts: [_draft()]);
    await tester.tap(find.byKey(const ValueKey('approve-draft')));
    await tester.pumpAndSettle();
    return repo;
  }

  testWidgets('approves the report after confirmation and shows its hash', (
    tester,
  ) async {
    final repo = await openApproved(tester);
    await tester.tap(find.byKey(const ValueKey('approve-report')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(repo.approvals, isEmpty);

    await tester.tap(find.byKey(const ValueKey('approve-report')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('approve-report-confirm')));
    await tester.pumpAndSettle();
    expect(repo.approvals, ['rpt_1']);
    expect(find.byKey(const ValueKey('locked-report')), findsOneWidget);
    expect(find.text('PDF SHA-256: ${'ab12' * 16}'), findsOneWidget);
    expect(find.byKey(const ValueKey('approve-report')), findsNothing);
  });

  testWidgets('explains a refused report approval', (tester) async {
    final repo = await openApproved(tester);
    repo.approveRefusal = const DraftRefused(
      DraftRefusalReason.alreadyApproved,
      'already approved',
    );
    await tester.tap(find.byKey(const ValueKey('approve-report')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('approve-report-confirm')));
    await tester.pumpAndSettle();
    expect(
      find.text(DraftRefusalReason.alreadyApproved.explanation),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('locked-report')), findsNothing);
  });
}
