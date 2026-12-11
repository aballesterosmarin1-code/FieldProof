import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:fieldproof_mobile/inspections/inspection_repository.dart';

/// The golden-fixture extinguisher template (v1).
TemplateVersion extinguisherTemplate() => TemplateVersion.fromJson(
  jsonDecode(
    File(
      '../../fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json',
    ).readAsStringSync(),
  ),
);

const qrToken = 'Hk2mP9qL4wR7tY1cV8bN3xZ6';

const extinguisher = AssetRecord(
  id: 'acme-asset-001',
  siteId: 'acme-harbor-a',
  type: 'fire_extinguisher',
  serial: 'FE-AC10001',
  qrToken: qrToken,
);

Inspection inspection(
  String id, {
  String assetId = 'acme-asset-001',
  DateTime? dueAt,
  String status = 'assigned',
  List<String> assignees = const ['u1'],
  int revision = 0,
}) => Inspection.fromMap(id, {
  'assetId': assetId,
  'siteId': 'acme-harbor-a',
  'templateId': 'extinguisher-quarterly',
  'templateVersion': 1,
  'assignees': assignees,
  'status': status,
  'dueAt': dueAt ?? DateTime.utc(2026, 12, 10, 16),
  'revision': revision,
})!;

/// In-memory repository. Written events are kept pending (no receipt
/// time), as with Firestore's offline cache.
///
/// While [online] is false, writes wait (as Firestore's do) until
/// [goOnline]; [watchConnection] reports the change.
final class FakeInspectionRepository implements InspectionRepository {
  FakeInspectionRepository({
    this.assignments = const [],
    this.assets = const [extinguisher],
    this.refuseWrites = false,
    this.online = true,
  });

  final List<Inspection> assignments;
  final List<AssetRecord> assets;
  bool refuseWrites;

  /// Errors thrown by the next writes (temporary failures), in order.
  final List<Object> failNext = [];

  /// Change with [goOffline] and [goOnline].
  bool online;
  final List<Completer<void>> _waiting = [];
  final _connection = StreamController<bool>.broadcast();

  /// Writes waiting for the connection.
  int get waitingWrites => _waiting.length;

  void goOffline() {
    online = false;
    _connection.add(false);
  }

  void goOnline() {
    online = true;
    _connection.add(true);
    for (final c in _waiting) {
      c.complete();
    }
    _waiting.clear();
  }

  @override
  Stream<bool> watchConnection(String orgId, String uid) async* {
    yield online;
    yield* _connection.stream;
  }

  /// Every event written, with its fields as sent.
  final List<(String inspectionId, InspectionEventDraft draft)> written = [];
  final Map<String, List<StoredEvent>> _events = {};
  final Map<String, StreamController<List<StoredEvent>>> _controllers = {};

  @override
  Stream<List<Inspection>> watchAssignments(String orgId, String uid) =>
      Stream.value([
        for (final i in assignments)
          if (i.isAssignedTo(uid)) i,
      ]);

  @override
  Stream<List<AssetRecord>> watchAssets(String orgId) => Stream.value(assets);

  @override
  Future<TemplateVersion> loadTemplate(
    String orgId,
    String templateId,
    int version,
  ) async => extinguisherTemplate();

  StreamController<List<StoredEvent>> _controller(String inspectionId) =>
      _controllers.putIfAbsent(
        inspectionId,
        () => StreamController<List<StoredEvent>>.broadcast(
          onListen: () => scheduleMicrotask(() => _emit(inspectionId)),
        ),
      );

  void _emit(String inspectionId) =>
      _controller(inspectionId).add(List.of(_events[inspectionId] ?? const []));

  /// Seeds an event already received by the server.
  void addStored(String inspectionId, StoredEvent event) {
    (_events[inspectionId] ??= []).add(event);
  }

  /// Seeds the stored events of [other]'s [inspectionId] into this one.
  void copyEventsFrom(FakeInspectionRepository other, String inspectionId) {
    for (final e in other._events[inspectionId] ?? const <StoredEvent>[]) {
      addStored(inspectionId, e);
    }
  }

  /// Photo records per inspection; change with [setPhotoRecords].
  final Map<String, List<PhotoRecord>> _photos = {};
  final _photoChanges = StreamController<String>.broadcast();

  void setPhotoRecords(String inspectionId, List<PhotoRecord> records) {
    _photos[inspectionId] = records;
    _photoChanges.add(inspectionId);
  }

  @override
  Stream<List<PhotoRecord>> watchPhotoRecords(
    String orgId,
    String inspectionId,
  ) async* {
    yield List.of(_photos[inspectionId] ?? const []);
    await for (final changed in _photoChanges.stream) {
      if (changed == inspectionId) {
        yield List.of(_photos[inspectionId] ?? const []);
      }
    }
  }

  @override
  Stream<List<StoredEvent>> watchEvents(String orgId, String inspectionId) =>
      _controller(inspectionId).stream;

  @override
  Future<EventWriteOutcome> appendEvent(
    String orgId,
    String inspectionId,
    InspectionEventDraft draft,
  ) async {
    if (!online) {
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    }
    if (failNext.isNotEmpty) throw failNext.removeAt(0);
    if (refuseWrites) throw const EventRefusedException('permission-denied');
    written.add((inspectionId, draft));
    final events = _events[inspectionId] ??= [];
    // Same ID again: already stored, as the rules' identical rewrite.
    if (events.any((e) => e.id == draft.id)) {
      return EventWriteOutcome.alreadyStored;
    }
    events.add(draft.toPending());
    _emit(inspectionId);
    return EventWriteOutcome.stored;
  }
}
