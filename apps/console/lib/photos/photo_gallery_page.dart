import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../conflicts/conflict_resolver_page.dart' show conflictTemplateProvider;
import 'photo_repository.dart';

/// Plain-language inspection status for the console.
String inspectionStatusLabel(String wireName) => switch (wireName) {
  'assigned' => 'Not started',
  'in_progress' => 'In progress',
  'submitted' => 'Submitted',
  'approved' => 'Approved',
  _ => wireName,
};

/// `2026-12-11 09:04 UTC`; the console shows server times in UTC.
String formatUtc(DateTime? time) {
  if (time == null) return 'unknown time';
  final t = time.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} '
      '${two(t.hour)}:${two(t.minute)} UTC';
}

/// Photos of one inspection, grouped by question in template order.
///
/// Accepted photos show as thumbnails of the cleaned copy (no EXIF or GPS
/// data); a tap opens the full photo. Refused uploads are listed with the
/// reason so a supervisor can tell a technician what to retake. Nothing
/// here changes the inspection.
class PhotoGalleryPage extends ConsumerWidget {
  const PhotoGalleryPage({
    super.key,
    required this.orgId,
    required this.inspection,
  });

  final String orgId;
  final InspectionSummary inspection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final textTheme = Theme.of(context).textTheme;
    final photos = ref.watch(
      inspectionPhotosProvider((orgId, inspection.inspectionId)),
    );
    final template = ref
        .watch(
          conflictTemplateProvider((
            orgId,
            inspection.templateId,
            inspection.templateVersion,
          )),
        )
        .value;

    return Scaffold(
      appBar: AppBar(title: Text('Photos · Asset ${inspection.assetId}')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            '${inspection.templateId} v${inspection.templateVersion} · '
            '${inspectionStatusLabel(inspection.status)} · '
            '${inspection.assignees.join(', ')}',
            style: textTheme.bodyMedium,
          ),
          const SizedBox(height: 4),
          Text(
            'Stored photos are re-encoded copies without location or camera '
            'data. Photos must not show people (docs/photos/policy.md).',
            style: textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          switch (photos) {
            AsyncData(value: final list) when list.isEmpty => const Text(
              'No photos have been uploaded for this inspection yet.',
            ),
            AsyncData(value: final list) => _Groups(
              records: list,
              template: template,
            ),
            AsyncError() => const Text(
              'Photos could not be loaded. Check your connection and reload '
              'the page.',
            ),
            _ => const Center(child: CircularProgressIndicator()),
          },
        ],
      ),
    );
  }
}

class _Groups extends StatelessWidget {
  const _Groups({required this.records, required this.template});

  final List<PhotoRecord> records;
  final TemplateVersion? template;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final order = [for (final q in template?.questions ?? <Question>[]) q.id];
    final accepted = records.where((r) => r.isAccepted).length;
    final refused = records.length - accepted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$accepted accepted · $refused refused',
          key: const ValueKey('photo-counts'),
        ),
        for (final (questionId, list) in groupPhotosByQuestion(
          records,
          order,
        )) ...[
          const SizedBox(height: 24),
          Text(
            questionId == null
                ? 'Other uploads'
                : template?.question(questionId)?.prompt ?? questionId,
            style: textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final r in list)
                r.isAccepted ? _Thumbnail(record: r) : _Refused(record: r),
            ],
          ),
        ],
      ],
    );
  }
}

class _Thumbnail extends ConsumerWidget {
  const _Thumbnail({required this.record});

  final PhotoRecord record;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final image = ref.watch(photoImageProvider(record.thumbPath!));
    return SizedBox(
      key: ValueKey('photo-${record.photoId}'),
      width: 180,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => showDialog<void>(
              context: context,
              builder: (_) => _FullPhoto(record: record),
            ),
            child: SizedBox(
              width: 180,
              height: 135,
              child: switch (image) {
                AsyncData(value: final bytes?) => Image.memory(
                  bytes,
                  fit: BoxFit.cover,
                  semanticLabel: 'Photo by ${record.uploadedBy}',
                ),
                AsyncData() || AsyncError() => const Center(
                  child: Text('Thumbnail unavailable'),
                ),
                _ => const Center(child: CircularProgressIndicator()),
              },
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${record.uploadedBy} · ${formatUtc(record.uploadedAt)}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _FullPhoto extends ConsumerWidget {
  const _FullPhoto({required this.record});

  final PhotoRecord record;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final image = ref.watch(photoImageProvider(record.photoPath!));
    return AlertDialog(
      title: Text('${record.width} × ${record.height} px'),
      content: SizedBox(
        width: 800,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Flexible(
              child: switch (image) {
                AsyncData(value: final bytes?) => Image.memory(
                  bytes,
                  fit: BoxFit.contain,
                ),
                AsyncData() ||
                AsyncError() => const Text('The photo could not be loaded.'),
                _ => const Center(child: CircularProgressIndicator()),
              },
            ),
            const SizedBox(height: 8),
            SelectableText(
              'Uploaded by ${record.uploadedBy} at '
              '${formatUtc(record.uploadedAt)}\n'
              'SHA-256 ${record.sha256 ?? 'unknown'}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

class _Refused extends StatelessWidget {
  const _Refused({required this.record});

  final PhotoRecord record;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      key: ValueKey('photo-${record.photoId}'),
      width: 180,
      height: 160,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: colors.error),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Refused', style: TextStyle(color: colors.error)),
              const SizedBox(height: 4),
              Expanded(
                child: Text(
                  (record.reason ?? PhotoRejectionReason.other).message,
                  overflow: TextOverflow.fade,
                ),
              ),
              Text(
                '${record.uploadedBy ?? 'unknown uploader'} · '
                '${formatUtc(record.uploadedAt ?? record.processedAt)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
