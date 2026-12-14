import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../review/review_repository.dart' show resultLabel;
import 'client_report_repository.dart';

/// The client viewer area: approved reports of the viewer's own client.
///
/// Only approved reports exist here. Drafts, conflicts, photos and the
/// inspections behind a report are never read; the Firestore and Storage
/// rules refuse them to client viewers anyway.
class ClientReportsPage extends ConsumerStatefulWidget {
  const ClientReportsPage({super.key, required this.session});

  final ActiveSession session;

  @override
  ConsumerState<ClientReportsPage> createState() => _ClientReportsPageState();
}

class _ClientReportsPageState extends ConsumerState<ClientReportsPage> {
  String? _selected;

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final clientId = session.clientId;
    final textTheme = Theme.of(context).textTheme;
    final header = [
      Text('Approved reports', style: textTheme.headlineSmall),
      const SizedBox(height: 4),
      Text(
        clientId == null
            ? 'Signed in to ${session.orgId} as ${session.role.label}'
            : 'Reports for $clientId, approved by ${session.orgId}',
        style: textTheme.bodySmall,
      ),
      const SizedBox(height: 16),
    ];

    if (clientId == null) {
      return ListView(
        padding: const EdgeInsets.all(24),
        children: [
          ...header,
          Text(
            'Your account is not linked to a client yet',
            style: textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          const Text(
            'Ask an admin of the organization to set your client. Until then '
            'no report is shown.',
          ),
        ],
      );
    }

    final reports = ref.watch(clientReportsProvider((session.orgId, clientId)));
    return reports.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, _) => ListView(
        padding: const EdgeInsets.all(24),
        children: [
          ...header,
          const Text('Reports could not be loaded. Try again later.'),
        ],
      ),
      data: (list) {
        final selected = list.where((r) => r.reportId == _selected).firstOrNull;
        if (selected != null) {
          return ClientReportView(
            report: selected,
            onBack: () => setState(() => _selected = null),
          );
        }
        return ListView(
          padding: const EdgeInsets.all(24),
          children: [
            ...header,
            if (list.isEmpty)
              const Text(
                'No approved reports yet. Reports appear here once a '
                'supervisor has approved them.',
              ),
            for (final report in list)
              Card(
                child: ListTile(
                  leading: Icon(switch (report.result) {
                    'fail' => Icons.error_outline,
                    'pass_with_findings' => Icons.report_outlined,
                    _ => Icons.check_circle_outline,
                  }),
                  title: Text(
                    'Asset ${report.assetId ?? 'unknown'} · '
                    '${resultLabel(report.result)}',
                  ),
                  subtitle: Text(
                    'Inspected ${report.completedOn} · approved '
                    '${report.approvedOn} · next inspection due '
                    '${report.reinspectionDue}',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => setState(() => _selected = report.reportId),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// One approved report: its approved content, approval and PDF hash, with a
/// button that downloads the PDF and checks it against the stored SHA-256.
class ClientReportView extends ConsumerStatefulWidget {
  const ClientReportView({
    super.key,
    required this.report,
    required this.onBack,
  });

  final ClientReport report;
  final VoidCallback onBack;

  @override
  ConsumerState<ClientReportView> createState() => _ClientReportViewState();
}

class _ClientReportViewState extends ConsumerState<ClientReportView> {
  PdfCheck? _check;
  bool _checking = false;

  Future<void> _verify() async {
    setState(() {
      _checking = true;
      _check = null;
    });
    final report = widget.report;
    final pdf = await ref
        .read(clientReportRepositoryProvider)
        .loadPdf(report.pdfPath);
    if (!mounted) return;
    setState(() {
      _checking = false;
      _check = checkReportPdf(report, pdf);
    });
  }

  @override
  Widget build(BuildContext context) {
    final report = widget.report;
    final content = report.content;
    final textTheme = Theme.of(context).textTheme;
    Widget section(String title, List<String> items) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 16),
        Text(title, style: textTheme.titleMedium),
        const SizedBox(height: 4),
        if (items.isEmpty) const Text('None.'),
        for (final item in items) Text('• $item'),
      ],
    );

    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: widget.onBack,
            icon: const Icon(Icons.arrow_back),
            label: const Text('All reports'),
          ),
        ),
        Text(
          'Asset ${report.assetId ?? 'unknown'} · ${resultLabel(report.result)}',
          style: textTheme.headlineSmall,
        ),
        const SizedBox(height: 4),
        Text(
          'Inspection ${report.inspectionId} · checklist ${report.templateId} '
          'v${report.templateVersion} · inspected ${report.completedOn} · '
          'next inspection due ${report.reinspectionDue}',
          style: textTheme.bodySmall,
        ),
        const SizedBox(height: 16),
        Text('Summary', style: textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(content.summary),
        section('Findings', [for (final f in content.findings) f.text]),
        section('Next steps', content.nextSteps),
        section('Limitations', content.limitations),
        const SizedBox(height: 24),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Approval', style: textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(
                  'Approved by ${report.approverName} on ${report.approvedOn}. '
                  'The report and its PDF cannot be changed.',
                ),
                const SizedBox(height: 12),
                const Text('PDF SHA-256'),
                SelectableText(
                  report.sha256,
                  style: const TextStyle(fontFamily: 'monospace'),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: _checking ? null : _verify,
                      icon: const Icon(Icons.verified_outlined),
                      label: const Text('Verify PDF'),
                    ),
                    if (_checking)
                      const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    if (_check case final check?)
                      Text(switch (check) {
                        PdfCheck.matches =>
                          'The PDF matches the approved report.',
                        PdfCheck.mismatch =>
                          'The PDF does not match the approved report. Do '
                              'not rely on it; contact the organization.',
                        PdfCheck.unavailable =>
                          'The PDF could not be downloaded. Try again later.',
                      }, key: const Key('pdf-check')),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
