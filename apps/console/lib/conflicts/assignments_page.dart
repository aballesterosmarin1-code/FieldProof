import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../photos/photo_gallery_page.dart';
import '../photos/photo_repository.dart';
import '../review/review_queue.dart';

/// Console area "Assignments" (supervisors and admins): the review queue
/// (submitted, conflicts, overdue) and the latest inspections with their
/// photo galleries.
class AssignmentsPage extends ConsumerWidget {
  const AssignmentsPage({super.key, required this.session});

  final ActiveSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final textTheme = Theme.of(context).textTheme;
    final recent = ref.watch(recentInspectionsProvider(session.orgId));

    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Text(ConsoleArea.assignments.label, style: textTheme.headlineSmall),
        const SizedBox(height: 4),
        Text(
          'Signed in to ${session.orgId} as ${session.role.label}',
          style: textTheme.bodySmall,
        ),
        const SizedBox(height: 16),
        Text(ConsoleArea.assignments.description, style: textTheme.bodyLarge),
        const SizedBox(height: 24),
        ReviewQueue(session: session),
        const SizedBox(height: 32),
        Text('Inspections', style: textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(
          'Latest due date first. Open an inspection\'s photos to check '
          'what the technicians uploaded and which uploads were refused.',
          style: textTheme.bodyMedium,
        ),
        const SizedBox(height: 12),
        switch (recent) {
          AsyncData(value: final list) when list.isEmpty => const Text(
            'No inspections yet.',
          ),
          AsyncData(value: final list) => Card(
            child: Column(
              children: [
                for (final inspection in list)
                  ListTile(
                    key: ValueKey('inspection-${inspection.inspectionId}'),
                    leading: const Icon(Icons.assignment_outlined),
                    title: Text('Asset ${inspection.assetId}'),
                    subtitle: Text(
                      '${inspectionStatusLabel(inspection.status)} · due '
                      '${formatUtc(inspection.dueAt)} · '
                      '${inspection.assignees.join(', ')}',
                    ),
                    trailing: OutlinedButton.icon(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => PhotoGalleryPage(
                            orgId: session.orgId,
                            inspection: inspection,
                          ),
                        ),
                      ),
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('Photos'),
                    ),
                  ),
              ],
            ),
          ),
          AsyncError() => const Text(
            'Inspections could not be loaded. Check your connection and '
            'reload the page.',
          ),
          _ => const Center(child: CircularProgressIndicator()),
        },
      ],
    );
  }
}
