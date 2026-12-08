import 'dart:math';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What the technician app reads and writes. The Firebase implementation
/// relies on Firestore's offline cache, so everything here keeps working
/// without a connection once it has been loaded.
abstract interface class InspectionRepository {
  /// Inspections assigned to [uid], updated live (unsorted).
  Stream<List<Inspection>> watchAssignments(String orgId, String uid);

  /// Every asset of the org; kept in the offline cache for QR lookups.
  Stream<List<AssetRecord>> watchAssets(String orgId);

  /// A published template version (immutable, so cached copies stay valid).
  Future<TemplateVersion> loadTemplate(
    String orgId,
    String templateId,
    int version,
  );

  /// The inspection's events, including this device's pending writes
  /// (`receivedAt` null until the server has them).
  Stream<List<StoredEvent>> watchEvents(String orgId, String inspectionId);

  /// Writes [draft] with `receivedAt` = server time. Completes when the
  /// server acknowledged it; offline that waits until the device is back
  /// online, so callers must not block the UI on it.
  ///
  /// Idempotent (`docs/sync/protocol.md`): writing the same draft again, or
  /// a replay after a lost acknowledgement, ends in
  /// [EventWriteOutcome.alreadyStored] with the first receipt time kept.
  /// Throws if the server refused the event.
  Future<EventWriteOutcome> appendEvent(
    String orgId,
    String inspectionId,
    InspectionEventDraft draft,
  );
}

/// Overridden in `main.dart` with the Firebase implementation and in tests
/// with a fake.
final inspectionRepositoryProvider = Provider<InspectionRepository>(
  (ref) => throw UnimplementedError('inspectionRepositoryProvider not set'),
  name: 'inspectionRepositoryProvider',
);

/// Identifies this app install in events. Random per app start for now; it
/// becomes a stored install ID with the local sync queue.
final deviceIdProvider = Provider<String>((ref) {
  const alphabet = '0123456789abcdefghjkmnpqrstvwxyz';
  final random = Random.secure();
  return 'dev-${List.generate(16, (_) => alphabet[random.nextInt(32)]).join()}';
}, name: 'deviceIdProvider');

/// The clock for deadlines, event times and the preview's completion date.
final clockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
  name: 'clockProvider',
);

/// Generator of event IDs, shared by every runner so IDs stay ordered.
final ulidGeneratorProvider = Provider<UlidGenerator>(
  (ref) => UlidGenerator(clock: ref.watch(clockProvider)),
  name: 'ulidGeneratorProvider',
);

final assignmentsProvider = StreamProvider.autoDispose
    .family<List<Inspection>, (String, String)>(
      (ref, key) => ref
          .watch(inspectionRepositoryProvider)
          .watchAssignments(key.$1, key.$2)
          .map(sortAssignments),
      name: 'assignmentsProvider',
    );

final assetIndexProvider = StreamProvider.autoDispose
    .family<AssetIndex, String>(
      (ref, orgId) => ref
          .watch(inspectionRepositoryProvider)
          .watchAssets(orgId)
          .map(AssetIndex.new),
      name: 'assetIndexProvider',
    );

final templateProvider = FutureProvider.autoDispose
    .family<TemplateVersion, (String, String, int)>(
      (ref, key) => ref
          .watch(inspectionRepositoryProvider)
          .loadTemplate(key.$1, key.$2, key.$3),
      name: 'templateProvider',
    );

final eventsProvider = StreamProvider.autoDispose
    .family<List<StoredEvent>, (String, String)>(
      (ref, key) =>
          ref.watch(inspectionRepositoryProvider).watchEvents(key.$1, key.$2),
      name: 'eventsProvider',
    );
