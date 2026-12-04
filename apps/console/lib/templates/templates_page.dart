import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'template_draft.dart';
import 'template_editor_page.dart';
import 'template_repository.dart';

/// The org's templates, live from Firestore.
final templatesProvider = StreamProvider.autoDispose
    .family<List<TemplateSummary>, String>(
      (ref, orgId) =>
          ref.watch(templateRepositoryProvider).watchTemplates(orgId),
    );

/// Console area "Checklist templates" (admins only): published templates
/// with their latest version, a new-template button and an editor for the
/// next version of each.
class TemplatesPage extends ConsumerWidget {
  const TemplatesPage({super.key, required this.session});

  final ActiveSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final textTheme = Theme.of(context).textTheme;
    final templates = ref.watch(templatesProvider(session.orgId));

    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                ConsoleArea.templates.label,
                style: textTheme.headlineSmall,
              ),
            ),
            FilledButton.icon(
              onPressed: () => _openEditor(context, null),
              icon: const Icon(Icons.add),
              label: const Text('New template'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'A published version never changes. Editing a template publishes '
          'its next version; inspections keep the version they were '
          'assigned with.',
          style: textTheme.bodyMedium,
        ),
        const SizedBox(height: 16),
        switch (templates) {
          AsyncData(value: final list) when list.isEmpty => const Text(
            'No templates yet. Start one with "New template".',
          ),
          AsyncData(value: final list) => Card(
            child: Column(
              children: [
                for (final t in list)
                  ListTile(
                    key: ValueKey('template-${t.templateId}'),
                    title: Text(t.title),
                    subtitle: Text(
                      '${t.templateId} · ${t.assetType} · '
                      'latest v${t.latestVersion}',
                    ),
                    trailing: OutlinedButton(
                      onPressed: () => _openEditor(context, t),
                      child: Text('Edit as v${t.latestVersion + 1}'),
                    ),
                  ),
              ],
            ),
          ),
          AsyncError() => const Text(
            'Templates could not be loaded. Check your connection and '
            'reload the page.',
          ),
          _ => const Center(child: CircularProgressIndicator()),
        },
      ],
    );
  }

  Future<void> _openEditor(BuildContext context, TemplateSummary? template) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TemplateEditorPage(
          orgId: session.orgId,
          templateId: template?.templateId,
          baseVersion: template?.latestVersion ?? 0,
          initialText: template == null ? starterDraftText() : null,
        ),
      ),
    );
  }
}
