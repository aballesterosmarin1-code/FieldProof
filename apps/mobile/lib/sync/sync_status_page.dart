import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../inspections/inspection_repository.dart';
import '../photos/photo_queue.dart';
import 'sync_queue.dart';

/// The signed-in technician's sync summary, rebuilt when the queue or the
/// connection changes.
SyncSummary watchSyncSummary(WidgetRef ref, ActiveSession session) {
  final orgId = session.membership.orgId;
  final entries = writesOf(
    ref.watch(syncQueueProvider),
    orgId: orgId,
    uid: session.uid,
  );
  // Until Firestore reports, assume offline: claiming a connection that
  // does not exist would be worse than a brief "offline".
  final online =
      ref.watch(connectionProvider((orgId, session.uid))).value ?? false;
  return SyncSummary.of(
    entries,
    online: online,
    now: ref.watch(clockProvider)(),
    lastConfirmedAt: ref.watch(syncQueueStoreProvider).lastConfirmedAt,
  );
}

/// One line about connection and queue, shown above every mobile screen
/// unless everything is synced and the device is online. Tapping it opens
/// [SyncStatusPage].
class SyncBanner extends ConsumerWidget {
  const SyncBanner({super.key, required this.session});

  final ActiveSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = watchSyncSummary(ref, session);
    final colors = Theme.of(context).colorScheme;
    final (
      String text,
      IconData icon,
      Color background,
      Color foreground,
    ) = switch (summary) {
      SyncSummary(refused: > 0) => (
        '${_changes(summary.refused)} refused by the server. Review.',
        Icons.error_outline,
        colors.errorContainer,
        colors.onErrorContainer,
      ),
      SyncSummary(online: false, waiting: 0) => (
        'Offline. You can keep working; changes are saved on this '
            'device.',
        Icons.cloud_off,
        colors.secondaryContainer,
        colors.onSecondaryContainer,
      ),
      SyncSummary(online: false) => (
        'Offline. ${_changes(summary.waiting)} saved on this device '
            'will sync when you are back online.',
        Icons.cloud_off,
        colors.secondaryContainer,
        colors.onSecondaryContainer,
      ),
      SyncSummary(waiting: > 0) => (
        'Syncing ${_changes(summary.waiting)}…',
        Icons.cloud_upload_outlined,
        colors.surfaceContainerHigh,
        colors.onSurface,
      ),
      _ => ('', Icons.cloud_done, colors.surface, colors.onSurface),
    };
    if (text.isEmpty) return const SizedBox.shrink();
    return Material(
      color: background,
      child: InkWell(
        onTap: () => openSyncStatus(context, session),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Icon(icon, color: foreground),
              const SizedBox(width: 12),
              Expanded(
                child: Text(text, style: TextStyle(color: foreground)),
              ),
              Icon(Icons.chevron_right, color: foreground),
            ],
          ),
        ),
      ),
    );
  }
}

/// App bar button with the sync state as its icon.
class SyncStatusButton extends ConsumerWidget {
  const SyncStatusButton({super.key, required this.session});

  final ActiveSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = watchSyncSummary(ref, session);
    final icon = switch (summary) {
      SyncSummary(refused: > 0) => Icons.sync_problem,
      SyncSummary(online: false) => Icons.cloud_off,
      SyncSummary(waiting: > 0) => Icons.cloud_upload_outlined,
      _ => Icons.cloud_done_outlined,
    };
    final pending = summary.waiting + summary.refused;
    return IconButton(
      tooltip: 'Sync status',
      onPressed: () => openSyncStatus(context, session),
      icon: Badge(
        isLabelVisible: pending > 0,
        label: Text('$pending'),
        child: Icon(icon),
      ),
    );
  }
}

void openSyncStatus(BuildContext context, ActiveSession session) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => SyncStatusPage(session: session)),
    );

/// What this device still has to send, what the server refused, and when
/// it last synced.
class SyncStatusPage extends ConsumerWidget {
  const SyncStatusPage({super.key, required this.session});

  final ActiveSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final orgId = session.membership.orgId;
    final summary = watchSyncSummary(ref, session);
    final queue = ref.watch(syncQueueProvider.notifier);
    final entries = writesOf(
      ref.watch(syncQueueProvider),
      orgId: orgId,
      uid: session.uid,
    );
    final now = ref.watch(clockProvider)();
    final waiting = [
      for (final e in entries)
        if (e.state == PendingState.waiting) e,
    ];
    final refused = [
      for (final e in entries)
        if (e.state == PendingState.refused) e,
    ];
    final textTheme = Theme.of(context).textTheme;
    final last = summary.lastConfirmedAt;

    return Scaffold(
      appBar: AppBar(title: const Text('Sync status')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                summary.online ? Icons.cloud_done : Icons.cloud_off,
              ),
              title: Text(
                summary.online ? 'Connected' : 'Offline',
                style: textTheme.titleMedium,
              ),
              subtitle: Text(
                summary.online
                    ? 'Changes are sent as you make them.'
                    : 'Changes are saved on this device and sent when the '
                          'connection returns, also after a restart.',
              ),
            ),
            Text(
              last == null
                  ? 'Nothing synced from this device yet.'
                  : 'Last change synced ${_ago(now, last)}.',
            ),
            const SizedBox(height: 16),
            Text(
              'Waiting to sync (${waiting.length})',
              style: textTheme.titleLarge,
            ),
            if (waiting.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('Everything from this device is on the server.'),
              ),
            for (final e in waiting)
              ListTile(
                key: ValueKey('waiting-${e.draft.id}'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.schedule),
                title: Text(describeWrite(e)),
                subtitle: Text(
                  [
                    'Inspection ${e.inspectionId}',
                    'saved ${_ago(now, e.queuedAt)}',
                    if (queue.isSending(e)) 'sending',
                    if (e.attempts > 1) '${e.attempts} attempts',
                    if (e.error != null) 'last error: ${e.error}',
                  ].join(' · '),
                ),
              ),
            if (waiting.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: () {
                    queue.resume(orgId: orgId, uid: session.uid);
                    ref
                        .read(photoQueueProvider.notifier)
                        .resume(orgId: orgId, uid: session.uid, force: true);
                  },
                  icon: const Icon(Icons.sync),
                  label: const Text('Retry now'),
                ),
              ),
            if (refused.isNotEmpty) ...[
              const SizedBox(height: 24),
              Text('Refused (${refused.length})', style: textTheme.titleLarge),
              const Text(
                'The server did not accept these changes, usually because '
                'the inspection was submitted or reassigned while this '
                'device was offline. Tell your supervisor if the change '
                'matters.',
              ),
              for (final e in refused)
                ListTile(
                  key: ValueKey('refused-${e.draft.id}'),
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.block,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  title: Text(describeWrite(e)),
                  subtitle: Text(
                    'Inspection ${e.inspectionId} · ${e.error ?? 'refused'}',
                  ),
                  trailing: TextButton(
                    onPressed: () => queue.dismiss(e),
                    child: const Text('Dismiss'),
                  ),
                ),
            ],
            const SizedBox(height: 24),
            Text(
              'Device ID: ${ref.watch(deviceIdProvider)}',
              style: textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

/// A queued write in words, e.g. "Answer to pressure_bar: 12".
String describeWrite(PendingWrite entry) {
  final draft = entry.draft;
  return switch (draft.type) {
    EventType.answer => 'Answer to ${draft.questionId}: ${_short(draft.value)}',
    EventType.note => 'Note: ${_short(draft.value)}',
    EventType.signature => 'Signature',
    EventType.photoRef => 'Photo',
    EventType.submit => 'Submission',
  };
}

String _short(Object value) {
  final text = switch (value) {
    true => 'Yes',
    false => 'No',
    _ => '$value',
  };
  final runes = text.runes;
  return runes.length <= 40 ? text : '${String.fromCharCodes(runes.take(39))}…';
}

String _changes(int n) => n == 1 ? '1 change' : '$n changes';

String _ago(DateTime now, DateTime then) {
  final age = describeAge(now.toUtc().difference(then));
  return age == 'just now' ? age : '$age ago';
}
