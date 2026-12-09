import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../templates/template_repository.dart';
import 'answer_text.dart';
import 'conflict_repository.dart';

/// Open conflicts of one inspection, live from Firestore.
final openConflictsProvider = StreamProvider.autoDispose
    .family<List<OpenConflict>, (String, String)>(
      (ref, key) => ref
          .watch(conflictRepositoryProvider)
          .watchOpenConflicts(key.$1, key.$2),
    );

/// The inspection's template version, for question prompts and option
/// labels. Null when it cannot be loaded; the resolver then shows IDs.
final conflictTemplateProvider = FutureProvider.autoDispose
    .family<TemplateVersion?, (String, String, int)>((ref, key) async {
      try {
        final json = await ref
            .watch(templateRepositoryProvider)
            .loadVersion(key.$1, key.$2, key.$3);
        return json == null ? null : TemplateVersion.fromJson(json);
      } on Object {
        return null;
      }
    });

/// Shows each open conflict of an inspection with every technician's answer,
/// who gave it, from which device and when, and lets a supervisor choose
/// one. The decision is a resolution event; the conflict leaves this list
/// once the server has folded it.
class ConflictResolverPage extends ConsumerStatefulWidget {
  const ConflictResolverPage({
    super.key,
    required this.orgId,
    required this.inspection,
  });

  final String orgId;
  final InspectionWithConflicts inspection;

  @override
  ConsumerState<ConflictResolverPage> createState() =>
      _ConflictResolverPageState();
}

class _ConflictResolverPageState extends ConsumerState<ConflictResolverPage> {
  /// Conflicts with a decision in flight.
  final _busy = <String>{};

  /// Conflicts whose decision was accepted, until the fold removes them.
  final _sent = <String>{};

  /// The last refusal per conflict.
  final _refusals = <String, ResolveRefusalReason>{};

  @override
  Widget build(BuildContext context) {
    final inspection = widget.inspection;
    final conflicts = ref.watch(
      openConflictsProvider((widget.orgId, inspection.inspectionId)),
    );
    final template = ref
        .watch(
          conflictTemplateProvider((
            widget.orgId,
            inspection.templateId,
            inspection.templateVersion,
          )),
        )
        .value;

    return Scaffold(
      appBar: AppBar(title: Text('Resolve conflicts · ${inspection.assetId}')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            'Choose the answer that is correct. The other answers stay in the '
            'inspection\'s history; your choice is recorded with your name.',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),
          switch (conflicts) {
            AsyncData(value: final list) when list.isEmpty => const Text(
              'No open conflicts left on this inspection.',
            ),
            AsyncData(value: final list) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final conflict in list) _card(context, conflict, template),
              ],
            ),
            AsyncError() => const Text(
              'Conflicts could not be loaded. Check your connection and '
              'reload the page.',
            ),
            _ => const Center(child: CircularProgressIndicator()),
          },
        ],
      ),
    );
  }

  Widget _card(
    BuildContext context,
    OpenConflict conflict,
    TemplateVersion? template,
  ) {
    final textTheme = Theme.of(context).textTheme;
    final question = template?.questions
        .where((q) => q.id == conflict.questionId)
        .firstOrNull;
    final refusal = _refusals[conflict.conflictId];
    final busy = _busy.contains(conflict.conflictId);
    final sent = _sent.contains(conflict.conflictId);

    return Card(
      key: ValueKey('conflict-${conflict.conflictId}'),
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              question?.prompt ?? conflict.questionId,
              style: textTheme.titleMedium,
            ),
            Text(
              '${conflict.questionId} · ${conflict.candidates.length} '
              'different answers',
              style: textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            for (final candidate in conflict.candidates)
              ListTile(
                key: ValueKey('candidate-${candidate.eventId}'),
                contentPadding: EdgeInsets.zero,
                title: Text(describeAnswer(question, candidate.value)),
                subtitle: Text(
                  'by ${candidate.authorUid}'
                  '${candidate.deviceId == null ? '' : ' on ${candidate.deviceId}'}'
                  ' · received ${describeReceivedAt(candidate.receivedAt)}'
                  ' · had seen revision ${candidate.baseRevision}',
                ),
                trailing: OutlinedButton(
                  onPressed: busy || sent
                      ? null
                      : () => _choose(context, conflict, candidate, question),
                  child: const Text('Choose'),
                ),
              ),
            if (sent)
              const Text(
                'Decision saved. It disappears from this list once the server '
                'has applied it.',
              ),
            if (refusal != null)
              Text(
                refusal.explanation,
                key: ValueKey('refusal-${conflict.conflictId}'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _choose(
    BuildContext context,
    OpenConflict conflict,
    ConflictCandidate candidate,
    Question? question,
  ) async {
    final answer = describeAnswer(question, candidate.value);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Use this answer?'),
        content: Text(
          '“$answer” by ${candidate.authorUid} becomes the answer to '
          '"${question?.prompt ?? conflict.questionId}".',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Use this answer'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _busy.add(conflict.conflictId);
      _refusals.remove(conflict.conflictId);
    });
    try {
      await ref
          .read(conflictRepositoryProvider)
          .resolve(
            inspectionId: widget.inspection.inspectionId,
            conflict: conflict,
            candidate: candidate,
          );
      if (mounted) setState(() => _sent.add(conflict.conflictId));
    } on ResolveRefused catch (refusal) {
      if (mounted) {
        setState(() => _refusals[conflict.conflictId] = refusal.reason);
      }
    } on Object {
      if (mounted) {
        setState(
          () => _refusals[conflict.conflictId] = ResolveRefusalReason.other,
        );
      }
    } finally {
      if (mounted) setState(() => _busy.remove(conflict.conflictId));
    }
  }
}
