import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../review/review_repository.dart';
import 'report_draft_repository.dart';

/// Report drafting for one submitted inspection.
///
/// A supervisor asks for an AI draft, reads it next to the label that it is
/// a draft, edits the wording, chooses the next steps from the failed
/// rules' actions and approves or rejects it. The server checks the draft
/// and every edit against the inspection's result; when drafting is off,
/// the model is down or its draft was refused, the page says so and the
/// supervisor writes the report themselves.
class ReportDraftPage extends ConsumerStatefulWidget {
  const ReportDraftPage({super.key, required this.orgId, required this.item});

  final String orgId;
  final ReviewItem item;

  @override
  ConsumerState<ReportDraftPage> createState() => _ReportDraftPageState();
}

class _ReportDraftPageState extends ConsumerState<ReportDraftPage> {
  bool _busy = false;
  DraftRefused? _refusal;

  /// Issues of the last request whose draft was refused.
  List<DraftIssue> _requestIssues = const [];

  /// The draft the editor below was filled from.
  String? _editing;
  final _summary = TextEditingController();
  final _limitations = TextEditingController();
  final _findings = <String, TextEditingController>{};
  final _steps = <String>{};

  @override
  void dispose() {
    _summary.dispose();
    _limitations.dispose();
    for (final c in _findings.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _fill(ReportDraft draft) {
    if (_editing == draft.draftId) return;
    final content = draft.content!;
    _editing = draft.draftId;
    _summary.text = content.summary;
    _limitations.text = content.limitations.join('\n');
    for (final c in _findings.values) {
      c.dispose();
    }
    _findings
      ..clear()
      ..addAll({
        for (final f in content.findings)
          f.questionId: TextEditingController(text: f.text),
      });
    _steps
      ..clear()
      ..addAll(content.nextSteps);
  }

  ReportDraftContent _edited(ReportDraft draft) {
    final content = draft.content!;
    return ReportDraftContent(
      summary: _summary.text.trim(),
      findings: [
        for (final f in content.findings)
          ReportFinding(
            questionId: f.questionId,
            text: _findings[f.questionId]!.text.trim(),
          ),
      ],
      // In the order the rules list them.
      nextSteps: [
        for (final action in draft.allowedActions)
          if (_steps.contains(action)) action,
      ],
      limitations: [
        for (final line in _limitations.text.split('\n'))
          if (line.trim().isNotEmpty) line.trim(),
      ],
      reinspectionDue: content.reinspectionDue,
    );
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _refusal = null;
    });
    try {
      await action();
    } on DraftRefused catch (refusal) {
      if (mounted) setState(() => _refusal = refusal);
    } on Object {
      if (mounted) {
        setState(
          () => _refusal = const DraftRefused(
            DraftRefusalReason.other,
            'request failed',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _request() => _run(() async {
    final result = await ref
        .read(reportDraftRepositoryProvider)
        .requestDraft(widget.item.inspectionId);
    if (mounted) setState(() => _requestIssues = result.issues);
  });

  Future<void> _approve(ReportDraft draft) {
    final edited = _edited(draft);
    return _run(
      () => ref
          .read(reportDraftRepositoryProvider)
          .review(
            draftId: draft.draftId,
            approve: true,
            content: edited == draft.content ? null : edited,
          ),
    );
  }

  Future<void> _approveReport(BuildContext context, ReportDraft draft) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Approve the report and lock the inspection?'),
        content: const Text(
          'The approved text is rendered as a PDF and its SHA-256 recorded. '
          'Afterwards the inspection takes no more answers, photos or '
          'drafts, and the report cannot be replaced.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('approve-report-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Approve and lock'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(
      () =>
          ref.read(reportDraftRepositoryProvider).approveReport(draft.draftId),
    );
  }

  Future<void> _reject(BuildContext context, ReportDraft draft) async {
    final note = await showDialog<String>(
      context: context,
      builder: (context) => const _RejectDialog(),
    );
    if (note == null || !mounted) return;
    await _run(
      () => ref
          .read(reportDraftRepositoryProvider)
          .review(draftId: draft.draftId, approve: false, note: note),
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final drafts = ref.watch(
      reportDraftsProvider((widget.orgId, item.inspectionId)),
    );
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: Text('Report · asset ${item.assetId}')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            '${resultLabel(item.result)}'
            '${item.reinspectionDue == null ? '' : ' · next inspection ${item.reinspectionDue}'}'
            ' · ${item.templateId} v${item.templateVersion}',
            style: textTheme.titleMedium,
          ),
          const SizedBox(height: 16),
          switch (drafts) {
            AsyncData(value: final list) => _body(context, list),
            AsyncError() => const Text(
              'Report drafts could not be loaded. Check your connection and '
              'reload the page.',
            ),
            _ => const Center(child: CircularProgressIndicator()),
          },
        ],
      ),
    );
  }

  Widget _body(BuildContext context, List<ReportDraft> drafts) {
    final approved = drafts
        .where((d) => d.status == ReportDraftStatus.approved)
        .firstOrNull;
    final pending = drafts
        .where((d) => d.status == ReportDraftStatus.draft && d.content != null)
        .firstOrNull;
    if (pending != null) _fill(pending);
    final others = [
      for (final d in drafts)
        if (d != pending && d != approved) d,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (approved != null)
          _approvedCard(context, approved)
        else if (pending != null)
          _editor(context, pending)
        else
          _requestCard(context),
        _refusalText(context),
        if (others.isNotEmpty) ...[
          const SizedBox(height: 24),
          Text('Earlier drafts', style: Theme.of(context).textTheme.titleSmall),
          for (final d in others) _historyTile(d),
        ],
      ],
    );
  }

  Widget _labelBanner(BuildContext context) => Card(
    key: const ValueKey('draft-label'),
    color: Theme.of(context).colorScheme.tertiaryContainer,
    child: const ListTile(
      leading: Icon(Icons.auto_awesome_outlined),
      title: Text(draftLabel),
      subtitle: Text(
        'Written by a model from the recorded answers, rule results and '
        'notes. Check every statement against the inspection before you '
        'approve it.',
      ),
    ),
  );

  Widget _requestCard(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'No draft is waiting for review. A draft is only a starting '
            'point: you can also write the report yourself.',
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const ValueKey('request-draft'),
            onPressed: _busy ? null : _request,
            icon: const Icon(Icons.auto_awesome_outlined),
            label: const Text('Request AI draft'),
          ),
          if (_requestIssues.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Text(
              'The model\'s draft was refused because it did not agree with '
              'the inspection. Write the report yourself or try again.',
              key: ValueKey('draft-refused'),
            ),
            for (final issue in _requestIssues)
              Text('• ${describeDraftIssue(issue)}'),
          ],
        ],
      ),
    ),
  );

  Widget _editor(BuildContext context, ReportDraft draft) {
    final textTheme = Theme.of(context).textTheme;
    final content = draft.content!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _labelBanner(context),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('draft-summary'),
          controller: _summary,
          maxLines: null,
          maxLength: 1000,
          decoration: const InputDecoration(labelText: 'Summary'),
        ),
        const SizedBox(height: 8),
        Text('Findings', style: textTheme.titleSmall),
        if (content.findings.isEmpty) const Text('No failed questions.'),
        for (final f in content.findings)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: TextField(
              key: ValueKey('finding-${f.questionId}'),
              controller: _findings[f.questionId],
              maxLines: null,
              maxLength: 500,
              decoration: InputDecoration(
                labelText: draft.prompts[f.questionId] ?? f.questionId,
                helperText: f.questionId,
              ),
            ),
          ),
        const SizedBox(height: 8),
        Text('Next steps', style: textTheme.titleSmall),
        Text(
          'Only the actions of the failed rules can be listed.',
          style: textTheme.bodySmall,
        ),
        Wrap(
          spacing: 8,
          children: [
            for (final action in draft.allowedActions)
              FilterChip(
                key: ValueKey('step-$action'),
                label: Text(action),
                selected: _steps.contains(action),
                onSelected: _busy
                    ? null
                    : (on) => setState(
                        () => on ? _steps.add(action) : _steps.remove(action),
                      ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('draft-limitations'),
          controller: _limitations,
          maxLines: null,
          decoration: const InputDecoration(
            labelText: 'Limitations',
            helperText: 'One per line, up to 5.',
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Next inspection: ${content.reinspectionDue} (computed by the rules)',
        ),
        Text(
          'Model ${draft.model} · prompt ${draft.promptVersion}',
          style: textTheme.bodySmall,
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 12,
          children: [
            FilledButton(
              key: const ValueKey('approve-draft'),
              onPressed: _busy ? null : () => _approve(draft),
              child: const Text('Approve'),
            ),
            OutlinedButton(
              key: const ValueKey('reject-draft'),
              onPressed: _busy ? null : () => _reject(context, draft),
              child: const Text('Reject…'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _approvedCard(BuildContext context, ReportDraft draft) {
    final content = draft.approvedContent ?? draft.content;
    return Card(
      key: const ValueKey('approved-draft'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Approved${draft.decidedBy == null ? '' : ' by ${draft.decidedBy}'}'
              '${draft.edited ? ' with edits' : ''}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            if (content != null) ...[
              const SizedBox(height: 8),
              Text(content.summary),
              for (final f in content.findings)
                Text(
                  '• ${draft.prompts[f.questionId] ?? f.questionId}: ${f.text}',
                ),
              if (content.nextSteps.isNotEmpty)
                Text('Next steps: ${content.nextSteps.join('; ')}'),
              Text('Next inspection: ${content.reinspectionDue}'),
            ],
            const SizedBox(height: 16),
            if (draft.report case final report?)
              _lockedReport(context, report)
            else ...[
              const Text(
                'Approving the report renders it as a PDF and locks the '
                'inspection.',
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                key: const ValueKey('approve-report'),
                onPressed: _busy ? null : () => _approveReport(context, draft),
                icon: const Icon(Icons.lock_outline),
                label: const Text('Approve report…'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _lockedReport(BuildContext context, ApprovedReportRef report) =>
      Column(
        key: const ValueKey('locked-report'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.lock_outline, size: 18),
              SizedBox(width: 8),
              Text('Report approved; the inspection is locked.'),
            ],
          ),
          const SizedBox(height: 4),
          SelectableText(
            'PDF SHA-256: ${report.sha256}',
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(fontFamily: 'monospace'),
          ),
          Text(
            'Anyone holding the PDF can check it against this value.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      );

  Widget _refusalText(BuildContext context) {
    final refusal = _refusal;
    if (refusal == null) return const SizedBox.shrink();
    final error = TextStyle(color: Theme.of(context).colorScheme.error);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        key: const ValueKey('draft-refusal'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(refusal.reason.explanation, style: error),
          for (final issue in refusal.issues)
            Text('• ${describeDraftIssue(issue)}', style: error),
        ],
      ),
    );
  }

  Widget _historyTile(ReportDraft draft) => ListTile(
    key: ValueKey('history-${draft.draftId}'),
    contentPadding: EdgeInsets.zero,
    title: Text(draft.status.label),
    subtitle: Text(
      [
        'Model ${draft.model} · prompt ${draft.promptVersion}',
        if (draft.decisionNote != null) 'Note: ${draft.decisionNote}',
        for (final issue in draft.issues) describeDraftIssue(issue),
      ].join('\n'),
    ),
  );
}

/// Asks why a draft is rejected; pops the trimmed reason, never an empty one.
class _RejectDialog extends StatefulWidget {
  const _RejectDialog();

  @override
  State<_RejectDialog> createState() => _RejectDialogState();
}

class _RejectDialogState extends State<_RejectDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Reject this draft?'),
    content: TextField(
      key: const ValueKey('reject-reason'),
      controller: _reason,
      maxLength: 1000,
      decoration: const InputDecoration(
        labelText: 'Why? (required)',
        helperText: 'You will write the report yourself.',
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const ValueKey('reject-confirm'),
        onPressed: () {
          final text = _reason.text.trim();
          if (text.isNotEmpty) Navigator.of(context).pop(text);
        },
        child: const Text('Reject draft'),
      ),
    ],
  );
}
