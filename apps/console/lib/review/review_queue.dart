import 'dart:async';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../conflicts/conflict_repository.dart';
import '../conflicts/conflict_resolver_page.dart';
import '../photos/photo_gallery_page.dart';
import '../photos/photo_repository.dart';
import '../reports/report_draft_page.dart';
import 'firebase_review_repository.dart' show reviewQueueLimit;
import 'review_repository.dart';

/// The org's inspections with open conflicts, live from Firestore.
final inspectionsWithConflictsProvider = StreamProvider.autoDispose
    .family<List<InspectionWithConflicts>, String>(
      (ref, orgId) => ref
          .watch(conflictRepositoryProvider)
          .watchInspectionsWithConflicts(orgId),
    );

/// The three queues a supervisor works through.
enum ReviewQueueKind {
  submitted('Submitted'),
  conflicts('Conflicts'),
  overdue('Overdue');

  const ReviewQueueKind(this.label);

  final String label;
}

/// Supervisor review queue: inspections submitted for review, inspections
/// blocked by sync conflicts, and open inspections past their due time.
/// Every list is live from Firestore; nothing here changes an inspection
/// except the conflict resolver it opens.
class ReviewQueue extends ConsumerStatefulWidget {
  const ReviewQueue({super.key, required this.session});

  final ActiveSession session;

  @override
  ConsumerState<ReviewQueue> createState() => _ReviewQueueState();
}

class _ReviewQueueState extends ConsumerState<ReviewQueue> {
  ReviewQueueKind _selected = ReviewQueueKind.submitted;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // Inspections become overdue while the page is open.
    _tick = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final orgId = widget.session.orgId;
    final now = ref.watch(reviewClockProvider)();
    final submitted = ref.watch(submittedInspectionsProvider(orgId));
    final conflicts = ref.watch(inspectionsWithConflictsProvider(orgId));
    final overdue = ref
        .watch(openInspectionsProvider(orgId))
        .whenData((open) => overdueItems(open, now));
    final textTheme = Theme.of(context).textTheme;

    String label(ReviewQueueKind kind, AsyncValue<List<Object>> list) =>
        switch (list) {
          AsyncData(value: final l) => '${kind.label} (${l.length})',
          _ => kind.label,
        };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Review queue', style: textTheme.titleLarge),
        const SizedBox(height: 12),
        SegmentedButton<ReviewQueueKind>(
          key: const ValueKey('review-queue-tabs'),
          segments: [
            ButtonSegment(
              value: ReviewQueueKind.submitted,
              icon: const Icon(Icons.inbox_outlined),
              label: Text(label(ReviewQueueKind.submitted, submitted)),
            ),
            ButtonSegment(
              value: ReviewQueueKind.conflicts,
              icon: const Icon(Icons.call_split),
              label: Text(label(ReviewQueueKind.conflicts, conflicts)),
            ),
            ButtonSegment(
              value: ReviewQueueKind.overdue,
              icon: const Icon(Icons.schedule),
              label: Text(label(ReviewQueueKind.overdue, overdue)),
            ),
          ],
          selected: {_selected},
          onSelectionChanged: (s) => setState(() => _selected = s.single),
        ),
        const SizedBox(height: 12),
        switch (_selected) {
          ReviewQueueKind.submitted => _queue(
            submitted,
            intro:
                'Submitted by a technician after the server checked every '
                'required answer and photo. The result shown is the server\'s '
                'score. Oldest first.',
            empty: 'Nothing waiting for review.',
            error: 'Submitted inspections could not be loaded.',
            tile: (item) => _submittedTile(context, item),
          ),
          ReviewQueueKind.conflicts => _queue(
            conflicts,
            intro:
                'Two technicians answered the same question differently '
                'without seeing each other\'s answer. These answers are not '
                'scored and the inspection cannot be submitted until you '
                'choose one.',
            empty: 'No open conflicts.',
            error: 'Conflicts could not be loaded.',
            tile: (item) => _conflictTile(context, item),
          ),
          ReviewQueueKind.overdue => _queue(
            overdue,
            intro:
                'Not submitted and past the due time. Most overdue first; '
                'follow up with the assigned technicians.',
            empty: 'No overdue inspections.',
            error: 'Overdue inspections could not be loaded.',
            tile: (item) => _overdueTile(context, item, now),
          ),
        },
      ],
    );
  }

  Widget _queue<T>(
    AsyncValue<List<T>> list, {
    required String intro,
    required String empty,
    required String error,
    required Widget Function(T) tile,
  }) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(intro, style: textTheme.bodyMedium),
        const SizedBox(height: 12),
        switch (list) {
          AsyncData(value: final l) when l.isEmpty => Text(empty),
          AsyncData(value: final l) => Card(
            child: Column(children: [for (final item in l) tile(item)]),
          ),
          AsyncError() => Text(
            '$error Check your connection and reload the page.',
          ),
          _ => const Center(child: CircularProgressIndicator()),
        },
        if (list case AsyncData(value: final l)
            when l.length >= reviewQueueLimit)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Showing the first $reviewQueueLimit; more may be waiting.',
              style: textTheme.bodySmall,
            ),
          ),
      ],
    );
  }

  Widget _photosButton(BuildContext context, ReviewItem item) =>
      OutlinedButton.icon(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => PhotoGalleryPage(
              orgId: widget.session.orgId,
              inspection: InspectionSummary(
                inspectionId: item.inspectionId,
                assetId: item.assetId,
                templateId: item.templateId,
                templateVersion: item.templateVersion,
                status: item.status,
                assignees: item.assignees,
                dueAt: item.dueAt,
              ),
            ),
          ),
        ),
        icon: const Icon(Icons.photo_library_outlined),
        label: const Text('Photos'),
      );

  Widget _submittedTile(BuildContext context, ReviewItem item) => ListTile(
    key: ValueKey('submitted-${item.inspectionId}'),
    leading: Icon(switch (item.result) {
      'fail' => Icons.error_outline,
      'pass_with_findings' => Icons.report_outlined,
      _ => Icons.check_circle_outline,
    }),
    title: Text('Asset ${item.assetId} · ${resultLabel(item.result)}'),
    subtitle: Text(
      [
        'Submitted ${formatUtc(item.submittedAt)}'
            '${item.submittedBy == null ? '' : ' by ${item.submittedBy}'}',
        if (item.reinspectionDue != null)
          'next inspection ${item.reinspectionDue}',
        '${item.templateId} v${item.templateVersion}',
      ].join(' · '),
    ),
    trailing: Wrap(
      spacing: 8,
      children: [
        _photosButton(context, item),
        FilledButton.tonalIcon(
          key: ValueKey('report-${item.inspectionId}'),
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  ReportDraftPage(orgId: widget.session.orgId, item: item),
            ),
          ),
          icon: const Icon(Icons.description_outlined),
          label: const Text('Report'),
        ),
      ],
    ),
  );

  Widget _conflictTile(
    BuildContext context,
    InspectionWithConflicts item,
  ) => ListTile(
    key: ValueKey('conflicts-${item.inspectionId}'),
    leading: const Icon(Icons.call_split),
    title: Text('Asset ${item.assetId}'),
    subtitle: Text(
      '${item.openConflicts == 1 ? '1 open conflict' : '${item.openConflicts} open conflicts'}'
      ' · ${item.templateId} v${item.templateVersion}'
      ' · ${item.assignees.join(', ')}',
    ),
    trailing: FilledButton.tonal(
      onPressed: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ConflictResolverPage(
            orgId: widget.session.orgId,
            inspection: item,
          ),
        ),
      ),
      child: const Text('Resolve'),
    ),
  );

  Widget _overdueTile(BuildContext context, ReviewItem item, DateTime now) =>
      ListTile(
        key: ValueKey('overdue-${item.inspectionId}'),
        leading: const Icon(Icons.schedule),
        title: Text('Asset ${item.assetId}'),
        subtitle: Text(
          [
            inspectionStatusLabel(item.status),
            '${overdueBy(item.dueAt!, now)} (due ${formatUtc(item.dueAt)})',
            if (item.openConflicts > 0) 'blocked by conflicts',
            item.assignees.join(', '),
          ].join(' · '),
        ),
        trailing: _photosButton(context, item),
      );
}
