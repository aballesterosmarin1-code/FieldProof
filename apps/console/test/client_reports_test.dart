import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fieldproof_console/client/client_report_repository.dart';
import 'package:fieldproof_console/client/client_reports_page.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_client_report_repository.dart';

final Uint8List _pdf = Uint8List.fromList(utf8.encode('%PDF-1.4\nreport\n'));
final String _sha = sha256.convert(_pdf).toString();
final String _id = 'rep_${_sha.substring(0, 40)}';
final String _path = 'orgs/acme/inspections/insp_1/reports/$_id.pdf';

Map<String, Object?> _stored({
  String approvedOn = '2026-12-14',
  String? sha,
  String? pdfPath,
}) => {
  'inspectionId': 'insp_1',
  'draftId': 'rpt_abc',
  'assetId': 'EXT-0412',
  'clientId': 'harbor-properties',
  'templateId': 'extinguisher-quarterly',
  'templateVersion': 1,
  'result': 'fail',
  'completedOn': '2026-12-14',
  'reinspectionDue': '2026-12-21',
  'content': {
    'summary': 'The extinguisher failed its quarterly inspection.',
    'findings': [
      {'questionId': 'pressure_bar', 'text': 'Pressure was 6 bar.'},
    ],
    'nextSteps': ['Replace the extinguisher.'],
    'limitations': ['Visual inspection only.'],
    'reinspectionDue': '2026-12-21',
  },
  'approvedBy': 'priya',
  'approverName': 'Priya Shah',
  'approvedOn': approvedOn,
  'pdfPath': pdfPath ?? _path,
  'sha256': sha ?? _sha,
  'bytes': _pdf.length,
  'renderer': 'fieldproof-pdf.v1',
};

ClientReport _report() => clientReportFrom(_id, _stored())!;

ActiveSession _viewer({String? clientId = 'harbor-properties'}) =>
    ActiveSession(
      uid: 'u-daniel',
      email: 'daniel.client@acme-demo.example',
      membership: OrgMembership(
        orgId: 'acme',
        role: Role.clientViewer,
        clientId: clientId,
      ),
    );

Future<FakeClientReportRepository> _pump(
  WidgetTester tester,
  ActiveSession session, {
  List<ClientReport> reports = const [],
}) async {
  tester.view.physicalSize = const Size(1280, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final repo = FakeClientReportRepository()
    ..reports['harbor-properties'] = List.of(reports);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [clientReportRepositoryProvider.overrideWithValue(repo)],
      child: MaterialApp(
        home: Scaffold(body: ClientReportsPage(session: session)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return repo;
}

void main() {
  group('clientReportFrom', () {
    test('reads a report as approveReport stores it', () {
      final report = _report();
      expect(report.reportId, _id);
      expect(report.sha256, _sha);
      expect(report.content.findings.single.text, 'Pressure was 6 bar.');
      expect(report.approverName, 'Priya Shah');
    });

    test('leaves out documents whose ID, hash or path do not agree', () {
      expect(clientReportFrom('rep_${'0' * 40}', _stored()), isNull);
      expect(clientReportFrom(_id, _stored(sha: 'X' * 64)), isNull);
      expect(
        clientReportFrom(_id, _stored(pdfPath: 'orgs/acme/x.pdf')),
        isNull,
      );
      expect(clientReportFrom(_id, {..._stored(), 'content': null}), isNull);
      expect(clientReportFrom(_id, {..._stored(), 'result': 7}), isNull);
    });
  });

  group('checkReportPdf', () {
    test('accepts the approved bytes only', () {
      expect(checkReportPdf(_report(), _pdf), PdfCheck.matches);
      final changed = Uint8List.fromList([..._pdf, 0x20]);
      expect(checkReportPdf(_report(), changed), PdfCheck.mismatch);
      expect(checkReportPdf(_report(), Uint8List(0)), PdfCheck.mismatch);
      expect(checkReportPdf(_report(), null), PdfCheck.unavailable);
    });
  });

  test('sortClientReports puts the newest approval first', () {
    final older = clientReportFrom(_id, _stored(approvedOn: '2026-11-02'))!;
    final newer = _report();
    final list = [older, newer];
    sortClientReports(list);
    expect(list.map((r) => r.approvedOn), ['2026-12-14', '2026-11-02']);
  });

  testWidgets('lists only the viewer\'s client and opens a report', (
    tester,
  ) async {
    final repo = await _pump(tester, _viewer(), reports: [_report()]);

    expect(repo.queriedClients, ['harbor-properties']);
    expect(find.text('Approved reports'), findsOneWidget);
    expect(find.text('Asset EXT-0412 · Fail'), findsOneWidget);
    expect(find.textContaining('next inspection due 2026-12-21'), findsOne);

    await tester.tap(find.text('Asset EXT-0412 · Fail'));
    await tester.pumpAndSettle();
    expect(
      find.text('The extinguisher failed its quarterly inspection.'),
      findsOneWidget,
    );
    expect(find.text('• Pressure was 6 bar.'), findsOneWidget);
    expect(find.text('• Replace the extinguisher.'), findsOneWidget);
    expect(
      find.textContaining('Approved by Priya Shah on 2026-12-14'),
      findsOne,
    );
    expect(find.text(_sha), findsOneWidget);
    // Nothing of the review behind it.
    expect(find.textContaining('AI draft'), findsNothing);
    expect(find.textContaining('rpt_abc'), findsNothing);

    await tester.tap(find.text('All reports'));
    await tester.pumpAndSettle();
    expect(find.text('Asset EXT-0412 · Fail'), findsOneWidget);
  });

  testWidgets('Verify PDF downloads the PDF and checks its hash', (
    tester,
  ) async {
    final repo = await _pump(tester, _viewer(), reports: [_report()]);
    await tester.tap(find.text('Asset EXT-0412 · Fail'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Verify PDF'));
    await tester.pumpAndSettle();
    expect(repo.loaded, [_path]);
    expect(
      find.text('The PDF could not be downloaded. Try again later.'),
      findsOne,
    );

    repo.pdfs[_path] = Uint8List.fromList([..._pdf, 0x0a]);
    await tester.tap(find.text('Verify PDF'));
    await tester.pumpAndSettle();
    expect(find.textContaining('does not match the approved report'), findsOne);

    repo.pdfs[_path] = _pdf;
    await tester.tap(find.text('Verify PDF'));
    await tester.pumpAndSettle();
    expect(find.text('The PDF matches the approved report.'), findsOne);
  });

  testWidgets('says when there are no reports yet', (tester) async {
    await _pump(tester, _viewer());
    expect(find.textContaining('No approved reports yet'), findsOne);
  });

  testWidgets('a viewer without a client sees no report and is not queried', (
    tester,
  ) async {
    final repo = await _pump(
      tester,
      _viewer(clientId: null),
      reports: [_report()],
    );
    expect(find.text('Your account is not linked to a client yet'), findsOne);
    expect(find.text('Asset EXT-0412 · Fail'), findsNothing);
    expect(repo.queriedClients, isEmpty);
  });
}
