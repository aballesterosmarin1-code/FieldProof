import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'assignments_page.dart';
import 'inspection_repository.dart';

/// Finds an asset by the code on its QR label and lists the technician's
/// open inspections of it.
///
/// The lookup runs against the org's assets in the offline cache, so it
/// works without a connection. A camera scanner hands its text to
/// [ScanPageState.lookUp]; until then the code printed under the label is
/// typed or pasted.
class ScanPage extends ConsumerStatefulWidget {
  const ScanPage({super.key, required this.session});

  final ActiveSession session;

  @override
  ConsumerState<ScanPage> createState() => ScanPageState();
}

class ScanPageState extends ConsumerState<ScanPage> {
  final _code = TextEditingController();
  QrLookupResult? _result;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  /// Looks up [raw] (a scan result or typed code).
  void lookUp(String raw) {
    final index = ref
        .read(assetIndexProvider(widget.session.membership.orgId))
        .value;
    if (index == null) return;
    setState(() => _result = index.lookup(raw));
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final orgId = session.membership.orgId;
    final index = ref.watch(assetIndexProvider(orgId));
    final textTheme = Theme.of(context).textTheme;

    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Text(
          'Enter the code printed under the asset\'s QR label.',
          style: textTheme.bodyLarge,
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _code,
          decoration: const InputDecoration(
            labelText: 'Label code',
            border: OutlineInputBorder(),
          ),
          autocorrect: false,
          textInputAction: TextInputAction.search,
          onSubmitted: lookUp,
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: index.hasValue ? () => lookUp(_code.text) : null,
          icon: const Icon(Icons.search),
          label: const Text('Find asset'),
        ),
        if (index.hasValue)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '${index.value!.length} assets available offline.',
              style: textTheme.bodySmall,
            ),
          )
        else if (index.hasError)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Assets could not be loaded.'),
          ),
        const SizedBox(height: 24),
        ...switch (_result) {
          null => const <Widget>[],
          QrNotALabel() => [
            const _Message(
              'This is not a FieldProof label code. Serial numbers do not '
              'work; use the code under the QR label.',
            ),
          ],
          QrUnknownAsset() => [
            const _Message(
              'No asset of your organization has this label. If it was '
              'added recently, connect to the internet once so the asset '
              'list can update.',
            ),
          ],
          QrFound(:final asset) => [
            _FoundAsset(session: session, asset: asset),
          ],
        },
      ],
    );
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Text(text, style: Theme.of(context).textTheme.bodyLarge),
    ),
  );
}

/// The asset found and the caller's open inspections of it.
class _FoundAsset extends ConsumerWidget {
  const _FoundAsset({required this.session, required this.asset});

  final ActiveSession session;
  final AssetRecord asset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final assignments =
        ref
            .watch(assignmentsProvider((session.membership.orgId, session.uid)))
            .value ??
        const <Inspection>[];
    final open = [
      for (final i in assignments)
        if (i.assetId == asset.id && i.status.acceptsAnswers) i,
    ];
    final now = ref.watch(clockProvider)();
    final textTheme = Theme.of(context).textTheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              title: Text(asset.typeLabel, style: textTheme.titleLarge),
              subtitle: Text('Serial ${asset.serial} · Site ${asset.siteId}'),
            ),
            if (open.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  'No open inspection of this asset is assigned to you.',
                ),
              )
            else
              for (final inspection in open)
                AssignmentTile(
                  inspection: inspection,
                  asset: asset,
                  overdue: inspection.isOverdue(now),
                  onTap: () => openRunner(context, session, inspection, asset),
                ),
          ],
        ),
      ),
    );
  }
}
