import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'template_draft.dart';
import 'template_repository.dart';

/// Edits the next version of a template as JSON, checks it with the shared
/// validator on every change and publishes it through the callable.
///
/// [templateId] is null for a new template; then [initialText] is the
/// starting draft. For an existing template the editor loads version
/// [baseVersion] and renumbers it to the next version.
class TemplateEditorPage extends ConsumerStatefulWidget {
  const TemplateEditorPage({
    super.key,
    required this.orgId,
    required this.templateId,
    required this.baseVersion,
    this.initialText,
  });

  final String orgId;
  final String? templateId;
  final int baseVersion;
  final String? initialText;

  @override
  ConsumerState<TemplateEditorPage> createState() => _TemplateEditorPageState();
}

class _TemplateEditorPageState extends ConsumerState<TemplateEditorPage> {
  final _text = TextEditingController();
  late int _baseVersion = widget.baseVersion;
  DraftCheck? _check;
  bool _loading = false;
  String? _loadError;
  bool _publishing = false;
  PublishRefused? _refusal;

  @override
  void initState() {
    super.initState();
    if (widget.initialText != null) {
      _setText(widget.initialText!);
    } else {
      _load(widget.baseVersion);
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _load(int version) async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final json = await ref
          .read(templateRepositoryProvider)
          .loadVersion(widget.orgId, widget.templateId!, version);
      if (!mounted) return;
      if (json == null) {
        setState(() => _loadError = 'Version $version was not found.');
        return;
      }
      _baseVersion = version;
      _refusal = null;
      _setText(
        draftTextFrom(TemplateVersion.fromJson(json), nextVersion: version + 1),
      );
    } on Exception {
      if (mounted) {
        setState(
          () => _loadError =
              'Version $version could not be loaded. Check your connection '
              'and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _setText(String text) {
    _text.text = text;
    _recheck();
  }

  void _recheck() {
    setState(() {
      _check = checkDraft(
        _text.text,
        baseVersion: _baseVersion,
        templateId: widget.templateId,
      );
    });
  }

  Future<void> _publish() async {
    final check = _check;
    if (check == null || !check.canPublish) return;
    final version = check.version!;
    setState(() {
      _publishing = true;
      _refusal = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      final published = await ref
          .read(templateRepositoryProvider)
          .publish(
            templateId: version.templateId,
            baseVersion: _baseVersion,
            template: check.json!,
          );
      messenger.showSnackBar(
        SnackBar(content: Text('Published ${version.title} v$published.')),
      );
      navigator.pop();
    } on PublishRefused catch (refusal) {
      if (mounted) setState(() => _refusal = refusal);
    } finally {
      if (mounted) setState(() => _publishing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final isNew = widget.templateId == null;
    final title = isNew
        ? 'New template'
        : 'Edit ${widget.templateId} as v${_baseVersion + 1}';
    final check = _check;

    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null
          ? Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_loadError!, style: textTheme.bodyLarge),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    onPressed: () => _load(_baseVersion),
                    child: const Text('Try again'),
                  ),
                ],
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(24),
              children: [
                Text(
                  isNew
                      ? 'Write version 1. The rule language and the '
                            're-inspection date policy are described in '
                            'docs/templates/rule-language.md.'
                      : 'Started from v$_baseVersion. Publishing stores a new '
                            'version; v$_baseVersion stays as it is.',
                  style: textTheme.bodyMedium,
                ),
                const SizedBox(height: 16),
                if (_refusal != null) ...[
                  _RefusalBanner(
                    refusal: _refusal!,
                    onReload: isNew || _refusal!.latestVersion == null
                        ? null
                        : () => _load(_refusal!.latestVersion!),
                  ),
                  const SizedBox(height: 16),
                ],
                TextField(
                  key: const ValueKey('template-json'),
                  controller: _text,
                  onChanged: (_) => _recheck(),
                  minLines: 16,
                  maxLines: 32,
                  style: const TextStyle(fontFamily: 'monospace'),
                  decoration: const InputDecoration(
                    labelText: 'Template version (JSON)',
                    border: OutlineInputBorder(),
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 16),
                if (check != null) _CheckPanel(check: check),
                const SizedBox(height: 16),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    onPressed: check != null && check.canPublish && !_publishing
                        ? _publish
                        : null,
                    icon: const Icon(Icons.publish),
                    label: Text(
                      _publishing
                          ? 'Publishing…'
                          : 'Publish v${_baseVersion + 1}',
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class _CheckPanel extends StatelessWidget {
  const _CheckPanel({required this.check});

  final DraftCheck check;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    if (!check.canPublish) {
      final count = check.problems.length;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            count == 1 ? '1 problem to fix' : '$count problems to fix',
            style: textTheme.titleMedium?.copyWith(color: colors.error),
          ),
          for (final problem in check.problems)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('• $problem'),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Ready to publish', style: textTheme.titleMedium),
        for (final line in describeVersion(check.version!))
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('• $line'),
          ),
      ],
    );
  }
}

class _RefusalBanner extends StatelessWidget {
  const _RefusalBanner({required this.refusal, required this.onReload});

  final PublishRefused refusal;
  final VoidCallback? onReload;

  @override
  Widget build(BuildContext context) {
    final latest = refusal.latestVersion;
    final text = switch (refusal.reason) {
      PublishRefusalReason.staleVersion =>
        'Not published: v$latest was published while you were editing. '
            'Load it to continue from there (your edits here are replaced, '
            'so copy anything you want to keep first).',
      PublishRefusalReason.unchanged =>
        'Not published: this is identical to v$latest. Change something '
            'first.',
      PublishRefusalReason.invalidTemplate =>
        'Not published: the server found problems:\n'
            '${refusal.issues.map((i) => '• ${describeTemplateIssue(i)}').join('\n')}',
      PublishRefusalReason.wrongVersion =>
        'Not published: the version number does not follow the latest '
            'version.',
      PublishRefusalReason.other => 'Not published: ${refusal.message}',
    };
    return MaterialBanner(
      content: Text(text),
      leading: const Icon(Icons.error_outline),
      actions: [
        if (onReload != null && latest != null)
          TextButton(onPressed: onReload, child: Text('Load v$latest'))
        else
          const SizedBox.shrink(),
      ],
    );
  }
}
