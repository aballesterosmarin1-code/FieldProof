import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'inspection_repository.dart';
import 'labels.dart';
import 'runner_page.dart';

/// The technician's assignments: open ones by deadline (overdue first), then
/// submitted and approved ones. Served from the offline cache when there is
/// no connection.
class AssignmentsPage extends ConsumerWidget {
  const AssignmentsPage({super.key, required this.session});

  final ActiveSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final orgId = session.membership.orgId;
    final assignments = ref.watch(assignmentsProvider((orgId, session.uid)));
    final assets = ref.watch(assetIndexProvider(orgId)).value;
    final now = ref.watch(clockProvider)();
    final textTheme = Theme.of(context).textTheme;

    return assignments.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, _) => Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'Your assignments could not be loaded. Check your connection and '
          'try again.',
          style: textTheme.bodyLarge,
        ),
      ),
      data: (list) {
        if (list.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'No inspections are assigned to you. New assignments appear '
              'here as soon as a supervisor creates them.',
              style: textTheme.bodyLarge,
            ),
          );
        }
        return ListView.separated(
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: list.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (context, i) {
            final inspection = list[i];
            final asset = assets?.byId(inspection.assetId);
            return AssignmentTile(
              inspection: inspection,
              asset: asset,
              overdue: inspection.isOverdue(now),
              onTap: () => openRunner(context, session, inspection, asset),
            );
          },
        );
      },
    );
  }
}

/// One assignment: asset, deadline and status.
class AssignmentTile extends StatelessWidget {
  const AssignmentTile({
    super.key,
    required this.inspection,
    required this.asset,
    required this.overdue,
    required this.onTap,
  });

  final Inspection inspection;
  final AssetRecord? asset;
  final bool overdue;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final title = asset == null
        ? 'Asset ${inspection.assetId}'
        : '${asset!.typeLabel} · ${asset!.serial}';
    return ListTile(
      minTileHeight: 72,
      title: Text(title),
      subtitle: Text(
        'Due ${formatDue(inspection.dueAt)} · '
        '${statusLabel(inspection.status)}',
      ),
      trailing: overdue
          ? Chip(
              label: const Text('Overdue'),
              backgroundColor: scheme.errorContainer,
              labelStyle: TextStyle(color: scheme.onErrorContainer),
            )
          : const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}

/// Opens the checklist runner for [inspection].
void openRunner(
  BuildContext context,
  ActiveSession session,
  Inspection inspection,
  AssetRecord? asset,
) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          RunnerPage(session: session, inspection: inspection, asset: asset),
    ),
  );
}
