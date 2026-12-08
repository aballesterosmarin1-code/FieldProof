import '../event_type.dart';
import '../templates/checklist_template.dart';
import '../templates/scoring.dart';
import 'signature.dart';
import 'ulid.dart';

/// Longest technician note, in UTF-16 code units (as in the rules).
const maxNoteLength = 2000;

/// Event types a technician's device writes directly. Photo references come
/// with the photo pipeline and submission goes through `submitInspection`.
const deviceEventTypes = {
  EventType.answer,
  EventType.note,
  EventType.signature,
};

/// Fields a device writes for an event; `receivedAt` is added by the server
/// timestamp on the first write only. See `docs/sync/protocol.md`.
const eventContentFields = {
  'type',
  'questionId',
  'value',
  'authorUid',
  'deviceId',
  'baseRevision',
  'clientCreatedAt',
};

/// How an event write ended.
enum EventWriteOutcome {
  /// This write created the event; the server set its `receivedAt`.
  stored,

  /// The server already had this exact event (an earlier write whose
  /// acknowledgement was lost, or a retry); it was confirmed unchanged.
  alreadyStored,
}

/// Thrown when an event would be refused by the rules or makes no sense for
/// the template, before anything is written.
final class InvalidEventException implements Exception {
  const InvalidEventException(this.message);

  final String message;

  @override
  String toString() => 'InvalidEventException: $message';
}

/// An event the device is about to write to
/// `orgs/{orgId}/inspections/{inspectionId}/events/{id}`.
///
/// The ID is a client ULID, so a retried write targets the same document.
/// `receivedAt` is not part of the draft: the Firestore layer sets it to the
/// server timestamp, which the rules require.
final class InspectionEventDraft {
  const InspectionEventDraft._({
    required this.id,
    required this.type,
    required this.questionId,
    required this.value,
    required this.authorUid,
    required this.deviceId,
    required this.baseRevision,
    required this.clientCreatedAt,
  });

  /// An answer to [question]. Throws [InvalidEventException] if [value] is
  /// not a valid answer (wrong type, unknown option, outside the bounds).
  factory InspectionEventDraft.answer({
    required UlidGenerator ids,
    required Question question,
    required Object value,
    required EventContext context,
  }) {
    if (!isValidAnswer(question, value)) {
      throw InvalidEventException(
        'Not a valid answer to "${question.prompt}".',
      );
    }
    return InspectionEventDraft._fromContext(
      ids,
      context,
      EventType.answer,
      question.id,
      value,
    );
  }

  /// A free-text note, optionally about one question.
  factory InspectionEventDraft.note({
    required UlidGenerator ids,
    required String text,
    String? questionId,
    required EventContext context,
  }) {
    final trimmed = text.trim();
    if (trimmed.isEmpty || trimmed.length > maxNoteLength) {
      throw const InvalidEventException(
        'A note needs 1 to $maxNoteLength characters.',
      );
    }
    return InspectionEventDraft._fromContext(
      ids,
      context,
      EventType.note,
      questionId,
      trimmed,
    );
  }

  /// The technician's sign-off.
  factory InspectionEventDraft.signature({
    required UlidGenerator ids,
    required Signature signature,
    required EventContext context,
  }) {
    if (!signature.isPlausible()) {
      throw const InvalidEventException(
        'Sign with your finger or a stylus; a tap is not a signature.',
      );
    }
    final encoded = signature.compact().encode();
    return InspectionEventDraft._fromContext(
      ids,
      context,
      EventType.signature,
      null,
      encoded,
    );
  }

  factory InspectionEventDraft._fromContext(
    UlidGenerator ids,
    EventContext context,
    EventType type,
    String? questionId,
    Object value,
  ) => InspectionEventDraft._(
    id: ids.next(),
    type: type,
    questionId: questionId,
    value: value,
    authorUid: context.authorUid,
    deviceId: context.deviceId,
    baseRevision: context.baseRevision,
    clientCreatedAt: context.now().toUtc(),
  );

  final String id;
  final EventType type;
  final String? questionId;
  final Object value;
  final String authorUid;
  final String deviceId;
  final int baseRevision;
  final DateTime clientCreatedAt;

  /// Document fields without `receivedAt` (a subset of
  /// [eventContentFields]). `clientCreatedAt` stays a [DateTime] (stored as
  /// a Firestore timestamp); it is informational only.
  ///
  /// Identical for every write of this draft, so a rewrite merged into the
  /// stored event changes nothing, which is what the rules require.
  Map<String, Object?> toFields() => {
    'type': type.wireName,
    if (questionId != null) 'questionId': questionId,
    'value': value,
    'authorUid': authorUid,
    'deviceId': deviceId,
    'baseRevision': baseRevision,
    'clientCreatedAt': clientCreatedAt,
  };

  /// The draft as JSON for the device's local queue, so a write can be sent
  /// again after the app restarts. [fromJson] restores an identical draft
  /// (same ID and [toFields]), which keeps the replay idempotent.
  Map<String, Object?> toJson() => {
    'id': id,
    'type': type.wireName,
    if (questionId != null) 'questionId': questionId,
    'value': value,
    'authorUid': authorUid,
    'deviceId': deviceId,
    'baseRevision': baseRevision,
    'clientCreatedAt': clientCreatedAt.toIso8601String(),
  };

  /// Reads a draft written by [toJson]. Throws [FormatException] for
  /// anything else (another app version's queue, a damaged row).
  factory InspectionEventDraft.fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final type = json['type'];
    final questionId = json['questionId'];
    final value = json['value'];
    final authorUid = json['authorUid'];
    final deviceId = json['deviceId'];
    final baseRevision = json['baseRevision'];
    final created = json['clientCreatedAt'];
    if (id is! String ||
        !ulidPattern.hasMatch(id) ||
        type is! String ||
        (questionId != null && questionId is! String) ||
        value == null ||
        (value is! String && value is! num && value is! bool) ||
        authorUid is! String ||
        authorUid.isEmpty ||
        deviceId is! String ||
        deviceId.isEmpty ||
        baseRevision is! int ||
        baseRevision < 0 ||
        created is! String) {
      throw const FormatException('Not a queued event draft.');
    }
    final parsedType = EventType.fromWire(type);
    if (!deviceEventTypes.contains(parsedType) ||
        (parsedType.requiresQuestion && questionId == null)) {
      throw const FormatException('Not a queued event draft.');
    }
    final createdAt = DateTime.tryParse(created);
    if (createdAt == null || !createdAt.isUtc) {
      throw const FormatException('Not a queued event draft.');
    }
    return InspectionEventDraft._(
      id: id,
      type: parsedType,
      questionId: questionId as String?,
      value: value,
      authorUid: authorUid,
      deviceId: deviceId,
      baseRevision: baseRevision,
      clientCreatedAt: createdAt,
    );
  }

  /// This draft as the runner sees it before the server has received it.
  StoredEvent toPending() => StoredEvent(
    id: id,
    type: type,
    questionId: questionId,
    value: value,
    authorUid: authorUid,
    receivedAt: null,
  );
}

/// Who writes events, from which device, against which server revision.
final class EventContext {
  const EventContext({
    required this.authorUid,
    required this.deviceId,
    required this.baseRevision,
    required this.now,
  });

  final String authorUid;
  final String deviceId;

  /// The inspection revision the device last saw.
  final int baseRevision;
  final DateTime Function() now;
}

/// An event read back from Firestore.
final class StoredEvent {
  const StoredEvent({
    required this.id,
    required this.type,
    required this.questionId,
    required this.value,
    required this.authorUid,
    required this.receivedAt,
  });

  /// Reads a stored event; timestamps must already be [DateTime]s. Returns
  /// null for unknown types or malformed documents.
  static StoredEvent? fromMap(String id, Map<String, Object?> data) {
    final type = data['type'];
    final questionId = data['questionId'];
    final authorUid = data['authorUid'];
    final receivedAt = data['receivedAt'];
    if (type is! String ||
        authorUid is! String ||
        (questionId != null && questionId is! String) ||
        (receivedAt != null && receivedAt is! DateTime) ||
        !data.containsKey('value')) {
      return null;
    }
    final EventType parsed;
    try {
      parsed = EventType.fromWire(type);
    } on FormatException {
      return null;
    }
    return StoredEvent(
      id: id,
      type: parsed,
      questionId: questionId as String?,
      value: data['value'],
      authorUid: authorUid,
      receivedAt: (receivedAt as DateTime?)?.toUtc(),
    );
  }

  final String id;
  final EventType type;
  final String? questionId;
  final Object? value;
  final String authorUid;

  /// Server time of receipt; null while the write is still pending on the
  /// device.
  final DateTime? receivedAt;

  bool get isPending => receivedAt == null;
}

/// What the checklist runner shows, rebuilt from the inspection's events.
///
/// This is the device's view only. Events are applied in server order
/// (`receivedAt`, then ID); events still pending on this device follow in
/// ID order, which is their creation order. The last valid answer to a
/// question wins. The server's fold, with conflict detection, is
/// authoritative.
final class RunnerState {
  RunnerState._({
    required this.answers,
    required this.notes,
    required this.signature,
    required this.pendingCount,
  });

  factory RunnerState.fromEvents(
    TemplateVersion template,
    Iterable<StoredEvent> events,
  ) {
    final ordered = [...events]
      ..sort((a, b) {
        final ar = a.receivedAt;
        final br = b.receivedAt;
        if (ar != null && br != null) {
          final c = ar.compareTo(br);
          if (c != 0) return c;
        } else if (ar != null) {
          return -1;
        } else if (br != null) {
          return 1;
        }
        return a.id.compareTo(b.id);
      });

    final answers = <String, Object>{};
    final notes = <StoredEvent>[];
    Signature? signature;
    for (final event in ordered) {
      switch (event.type) {
        case EventType.answer:
          final question = template.question(event.questionId ?? '');
          final value = event.value;
          if (question != null &&
              value != null &&
              isValidAnswer(question, value)) {
            answers[question.id] = value;
          }
        case EventType.note:
          if (event.value is String) notes.add(event);
        case EventType.signature:
          final value = event.value;
          if (value is String) {
            try {
              signature = Signature.decode(value);
            } on FormatException {
              // A malformed signature is ignored; the latest valid one stays.
            }
          }
        case EventType.photoRef || EventType.submit:
          break;
      }
    }
    return RunnerState._(
      answers: Map.unmodifiable(answers),
      notes: List.unmodifiable(notes),
      signature: signature,
      pendingCount: ordered.where((e) => e.isPending).length,
    );
  }

  /// Latest valid answer per question ID.
  final Map<String, Object> answers;

  /// Notes in order.
  final List<StoredEvent> notes;

  /// Latest signature, if any.
  final Signature? signature;

  /// Events written on this device that the server has not received yet.
  final int pendingCount;

  /// Input for the Dart preview score. Photos arrive with the photo
  /// pipeline, so none count yet.
  ScoringInput scoringInput(LocalDate completedOn) => ScoringInput(
    answers: answers,
    photos: const {},
    completedOn: completedOn,
  );
}
