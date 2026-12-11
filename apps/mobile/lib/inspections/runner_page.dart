import 'dart:async';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../photos/photo_queue.dart';
import '../sync/sync_queue.dart';
import '../sync/sync_status_page.dart';
import 'inspection_repository.dart';
import 'labels.dart';
import 'signature_pad.dart';
import 'submission.dart';

/// Runs one inspection's checklist.
///
/// Every answer, note and signature is saved at once as a new event (there
/// is no save button for the whole form), so nothing is lost if the app is
/// closed. Writes go to Firestore's local cache first and sync when the
/// device is online. The score shown is the Dart preview (counting photos
/// the server accepted); the server's result is final. Submitting needs a
/// connection: the `submitInspection` callable checks everything again.
class RunnerPage extends ConsumerStatefulWidget {
  const RunnerPage({
    super.key,
    required this.session,
    required this.inspection,
    required this.asset,
  });

  final ActiveSession session;
  final Inspection inspection;
  final AssetRecord? asset;

  @override
  ConsumerState<RunnerPage> createState() => _RunnerPageState();
}

class _RunnerPageState extends ConsumerState<RunnerPage> {
  /// Events written from this screen that the event stream has not shown
  /// yet, so answers appear at once even before the cache reports them.
  final Map<String, StoredEvent> _local = {};

  /// Newest photo ID per question seen in the device queue from this
  /// screen. Uploaded photos leave the queue, so this is what ties the
  /// server's record to the photo just taken.
  final Map<String, String> _lastQueued = {};

  String get _orgId => widget.session.membership.orgId;

  bool _submitting = false;
  SubmitRefused? _refusal;
  SubmitResult? _submitted;

  Future<void> _submit(Inspection inspection) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Submit this inspection?'),
        content: const Text(
          'After submitting, nobody can change the answers, notes, photos '
          'or signature. A supervisor reviews the result.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Submit'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _submitting = true;
      _refusal = null;
    });
    try {
      final result = await ref
          .read(submissionServiceProvider)
          .submit(inspectionId: inspection.id, revision: inspection.revision);
      if (mounted) setState(() => _submitted = result);
    } on SubmitRefused catch (refusal) {
      if (mounted) setState(() => _refusal = refusal);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _takePhoto(String questionId, {required bool retake}) async {
    final result = await ref
        .read(photoQueueProvider.notifier)
        .take(
          orgId: _orgId,
          inspectionId: widget.inspection.id,
          questionId: questionId,
          uid: widget.session.uid,
          retake: retake,
        );
    if (!mounted) return;
    final message = switch (result) {
      PhotoTakeResult.queued => null,
      PhotoTakeResult.cancelled => null,
      PhotoTakeResult.unavailable => 'No camera is available on this device.',
      PhotoTakeResult.empty => 'The camera returned an empty photo. Try again.',
      PhotoTakeResult.tooLarge =>
        'The photo is larger than 8 MB. Take it again.',
      PhotoTakeResult.notJpeg =>
        'The camera returned a format other than JPEG. Take it again.',
    };
    if (message != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  /// The photo button of [questionId] with the state of its newest photo:
  /// still on the device, uploaded and being checked, or the server's
  /// decision.
  PhotoControl _photoControl(
    String questionId, {
    required List<PendingPhoto> queued,
    required PhotoRecord? latest,
    required Map<String, PhotoRecord> recordsById,
  }) {
    if (queued.isNotEmpty) {
      _lastQueued[questionId] = queued
          .map((p) => p.photoId)
          .reduce((a, b) => a.compareTo(b) >= 0 ? a : b);
    }
    final last = _lastQueued[questionId];
    final record = last == null ? latest : recordsById[last];
    return PhotoControl(
      key: ValueKey('photo-$questionId'),
      queued: queued,
      record: record,
      checking: last != null && queued.isEmpty && record == null,
      onTake: (retake) => unawaited(_takePhoto(questionId, retake: retake)),
    );
  }

  /// The live inspection (status and revision change on the server).
  Inspection _current() {
    final list = ref
        .watch(assignmentsProvider((_orgId, widget.session.uid)))
        .value;
    if (list != null) {
      for (final i in list) {
        if (i.id == widget.inspection.id) return i;
      }
    }
    return widget.inspection;
  }

  EventContext _context(Inspection inspection) => EventContext(
    authorUid: widget.session.uid,
    deviceId: ref.read(deviceIdProvider),
    baseRevision: inspection.revision,
    now: ref.read(clockProvider),
  );

  void _write(InspectionEventDraft draft) {
    setState(() => _local[draft.id] = draft.toPending());
    unawaited(_append(draft));
  }

  /// Queues the event on the device and sends it. Only a refusal changes
  /// what the runner shows; a write that waits for the connection stays in
  /// the queue (and survives a restart) until the server has it.
  Future<void> _append(InspectionEventDraft draft) async {
    final result = await ref
        .read(syncQueueProvider.notifier)
        .submit(_orgId, widget.inspection.id, draft);
    if (result != QueuedWriteResult.refused || !mounted) return;
    setState(() => _local.remove(draft.id));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'The server refused this change. The inspection may have '
          'been submitted or reassigned. See Sync status for details.',
        ),
      ),
    );
  }

  /// Builds an event and writes it; shows why if it is not valid.
  bool _tryWrite(InspectionEventDraft Function() build) {
    try {
      _write(build());
      return true;
    } on InvalidEventException catch (e) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final inspection = _current();
    final template = ref.watch(
      templateProvider((
        _orgId,
        inspection.templateId,
        inspection.templateVersion,
      )),
    );
    final events = ref.watch(eventsProvider((_orgId, inspection.id)));
    final asset = widget.asset;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          asset == null ? 'Inspection' : '${asset.typeLabel} ${asset.serial}',
        ),
        actions: [SyncStatusButton(session: widget.session)],
      ),
      body: SafeArea(
        child: Column(
          children: [
            // The runner is pushed above the shell, so it shows the
            // connection and queue itself: a technician who loses the
            // network mid-checklist sees it here.
            SyncBanner(session: widget.session),
            Expanded(child: _body(context, inspection, template, events)),
          ],
        ),
      ),
    );
  }

  Widget _body(
    BuildContext context,
    Inspection inspection,
    AsyncValue<TemplateVersion> template,
    AsyncValue<List<StoredEvent>> events,
  ) => switch ((template, events)) {
    (AsyncError(), _) => const _Centered(
      'This checklist is not available offline yet. Open it once '
      'while connected.',
    ),
    (_, AsyncError()) => const _Centered('The answers could not be loaded.'),
    (AsyncData(value: final t), AsyncData(value: final stored)) => _buildRunner(
      context,
      inspection,
      t,
      stored,
    ),
    _ => const Center(child: CircularProgressIndicator()),
  };

  Widget _buildRunner(
    BuildContext context,
    Inspection inspection,
    TemplateVersion template,
    List<StoredEvent> stored,
  ) {
    final storedIds = {for (final e in stored) e.id};
    _local.removeWhere((id, _) => storedIds.contains(id));
    final state = RunnerState.fromEvents(template, [
      ...stored,
      ..._local.values,
    ]);
    final editable =
        inspection.status.acceptsAnswers &&
        inspection.isAssignedTo(widget.session.uid);
    final ids = ref.read(ulidGeneratorProvider);
    final photos = photosOf(
      ref.watch(photoQueueProvider),
      orgId: _orgId,
      uid: widget.session.uid,
    );
    final records =
        ref.watch(photoRecordsProvider((_orgId, inspection.id))).value ??
        const <PhotoRecord>[];
    final latestRecords = latestPhotoPerQuestion(records);
    final recordsById = {for (final r in records) r.photoId: r};
    final now = ref.watch(clockProvider);
    final input = state.scoringInput(localDate(now()));
    final preview = scoreInspection(
      template,
      ScoringInput(
        answers: input.answers,
        photos: {
          for (final r in records)
            if (r.isAccepted) ?r.questionId,
        },
        completedOn: input.completedOn,
      ),
    );
    final queuedHere = photos.where((p) => p.inspectionId == inspection.id);
    final textTheme = Theme.of(context).textTheme;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Text(template.title, style: textTheme.headlineSmall),
        const SizedBox(height: 4),
        Text(
          'Due ${formatDue(inspection.dueAt)} · '
          '${statusLabel(inspection.status)} · v${template.version}',
        ),
        if (_submitted case final submitted?)
          _Banner(
            'Submitted. Server result: ${serverResultLabel(submitted.result)}'
            '${submitted.reinspectionDue == null ? '' : ' · next inspection ${submitted.reinspectionDue}'}.',
            icon: Icons.task_alt,
          )
        else if (!editable)
          const _Banner(
            'This inspection can no longer be changed.',
            icon: Icons.lock_outline,
          ),
        if (state.pendingCount > 0)
          _Banner(
            '${state.pendingCount} '
            '${state.pendingCount == 1 ? 'change is' : 'changes are'} saved '
            'on this device and will sync when you are online.',
            icon: Icons.cloud_upload_outlined,
          ),
        const SizedBox(height: 8),
        PreviewCard(result: preview),
        const SizedBox(height: 16),
        for (final (i, question) in template.questions.indexed)
          QuestionCard(
            number: i + 1,
            question: question,
            answer: state.answers[question.id],
            needsPhoto: template.requiredPhotos.contains(question.id),
            enabled: editable,
            photoControl:
                editable && template.requiredPhotos.contains(question.id)
                ? _photoControl(
                    question.id,
                    queued: [
                      for (final p in photos)
                        if (p.inspectionId == inspection.id &&
                            p.questionId == question.id)
                          p,
                    ],
                    latest: latestRecords[question.id],
                    recordsById: recordsById,
                  )
                : null,
            onAnswer: (value) {
              if (state.answers[question.id] == value) return true;
              return _tryWrite(
                () => InspectionEventDraft.answer(
                  ids: ids,
                  question: question,
                  value: value,
                  context: _context(inspection),
                ),
              );
            },
          ),
        const SizedBox(height: 16),
        Text('Notes', style: textTheme.titleLarge),
        for (final note in state.notes)
          ListTile(
            leading: const Icon(Icons.notes),
            title: Text(note.value! as String),
            subtitle: note.questionId == null
                ? null
                : Text(
                    template.question(note.questionId!)?.prompt ??
                        note.questionId!,
                  ),
          ),
        if (editable)
          NoteComposer(
            onAdd: (text) => _tryWrite(
              () => InspectionEventDraft.note(
                ids: ids,
                text: text,
                context: _context(inspection),
              ),
            ),
          ),
        const SizedBox(height: 24),
        Text('Sign-off', style: textTheme.titleLarge),
        const SizedBox(height: 8),
        if (state.signature != null) ...[
          Semantics(
            label: 'Saved signature',
            child: SizedBox(
              height: 90,
              child: CustomPaint(
                painter: StrokePainter.signature(
                  state.signature!,
                  Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
          ),
          const Text('Signed. Sign again below to replace it.'),
          const SizedBox(height: 8),
        ],
        if (editable)
          SignaturePad(
            onSave: (signature) => _tryWrite(
              () => InspectionEventDraft.signature(
                ids: ids,
                signature: signature,
                context: _context(inspection),
              ),
            ),
          ),
        if (editable && _submitted == null) ...[
          const SizedBox(height: 24),
          SubmitCard(
            waitingFor: switch (()) {
              _ when state.pendingCount > 0 =>
                'Waiting until every change has reached the server.',
              _ when queuedHere.isNotEmpty =>
                'Waiting until every photo has uploaded.',
              _ when stored.length != inspection.revision =>
                'The server is still checking the latest answers.',
              _ => null,
            },
            busy: _submitting,
            refusal: _refusal,
            questionPrompt: (id) => template.question(id)?.prompt ?? id,
            onSubmit: () => unawaited(_submit(inspection)),
          ),
        ],
      ],
    );
  }
}

/// Submission: enabled once everything has synced; explains a refusal.
class SubmitCard extends StatelessWidget {
  const SubmitCard({
    super.key,
    required this.waitingFor,
    required this.busy,
    required this.refusal,
    required this.questionPrompt,
    required this.onSubmit,
  });

  /// Why submitting must wait, or null when it may be tried.
  final String? waitingFor;
  final bool busy;
  final SubmitRefused? refusal;
  final String Function(String questionId) questionPrompt;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final refusal = this.refusal;
    return Card(
      key: const ValueKey('submit-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Submit', style: textTheme.titleLarge),
            const SizedBox(height: 4),
            const Text(
              'The server checks every required answer and photo and '
              'calculates the final result. Submitting needs a connection.',
            ),
            if (waitingFor != null) ...[
              const SizedBox(height: 8),
              Text(waitingFor!),
            ],
            if (refusal != null) ...[
              const SizedBox(height: 8),
              Text(
                refusal.reason.explanation,
                key: const ValueKey('submit-refusal'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              for (final id in refusal.missingRequired)
                Text('• Answer missing: ${questionPrompt(id)}'),
              for (final id in refusal.missingPhotos)
                Text('• Photo missing: ${questionPrompt(id)}'),
            ],
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: waitingFor == null && !busy ? onSubmit : null,
              icon: busy
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.send),
              label: const Text('Submit inspection'),
            ),
          ],
        ),
      ),
    );
  }
}

class _Centered extends StatelessWidget {
  const _Centered(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodyLarge,
        textAlign: TextAlign.center,
      ),
    ),
  );
}

class _Banner extends StatelessWidget {
  const _Banner(this.text, {required this.icon});

  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Row(
      children: [
        Icon(icon),
        const SizedBox(width: 8),
        Expanded(child: Text(text)),
      ],
    ),
  );
}

/// The local score, clearly labelled as a preview.
class PreviewCard extends StatelessWidget {
  const PreviewCard({super.key, required this.result});

  final ScoreResult result;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final missing = result.missingRequired.length;
    final photos = result.missingPhotos.length;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Preview: ${resultLabel(result.result)}',
              style: textTheme.titleMedium,
            ),
            const Text(
              'Calculated on this device; the server result is final.',
            ),
            if (missing > 0)
              Text(
                '$missing required ${missing == 1 ? 'answer' : 'answers'} '
                'missing.',
              ),
            if (photos > 0)
              Text(
                '$photos required ${photos == 1 ? 'photo' : 'photos'} '
                'missing.',
              ),
            for (final failure in result.failedRules)
              Text(
                '${failure.rule.severity.wireName.toUpperCase()}: '
                '${failure.rule.action}',
              ),
          ],
        ),
      ),
    );
  }
}

/// One question with the input for its type.
class QuestionCard extends StatelessWidget {
  const QuestionCard({
    super.key,
    required this.number,
    required this.question,
    required this.answer,
    required this.needsPhoto,
    required this.enabled,
    required this.onAnswer,
    this.photoControl,
  });

  final int number;
  final Question question;
  final Object? answer;
  final bool needsPhoto;
  final bool enabled;

  /// Camera button and queue state for questions that need a photo.
  final Widget? photoControl;

  /// Saves an answer; returns false if it was refused.
  final bool Function(Object value) onAnswer;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$number. ${question.prompt}${question.required ? ' *' : ''}',
              style: textTheme.titleMedium,
            ),
            if (needsPhoto) Text('Needs a photo.', style: textTheme.bodySmall),
            const SizedBox(height: 12),
            switch (question.type) {
              QuestionType.yesNo => SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: true, label: Text('Yes')),
                  ButtonSegment(value: false, label: Text('No')),
                ],
                selected: {if (answer is bool) answer! as bool},
                emptySelectionAllowed: true,
                onSelectionChanged: enabled
                    ? (s) {
                        if (s.isNotEmpty) onAnswer(s.first);
                      }
                    : null,
              ),
              QuestionType.choice => Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final option in question.options)
                    ChoiceChip(
                      label: Text(option.label),
                      selected: answer == option.id,
                      onSelected: enabled ? (_) => onAnswer(option.id) : null,
                    ),
                ],
              ),
              QuestionType.number || QuestionType.text => _TypedAnswer(
                key: ValueKey('answer-${question.id}'),
                question: question,
                answer: answer,
                enabled: enabled,
                onAnswer: onAnswer,
              ),
            },
            if (photoControl case final control?) ...[
              const SizedBox(height: 12),
              control,
            ],
          ],
        ),
      ),
    );
  }
}

/// Take or retake the photo of a question, with the state of its newest
/// photo: waiting on the device, uploaded and being checked, or accepted
/// or refused by the server's photo check.
class PhotoControl extends StatelessWidget {
  const PhotoControl({
    super.key,
    required this.queued,
    required this.onTake,
    this.record,
    this.checking = false,
  });

  /// This question's photos still on the device.
  final List<PendingPhoto> queued;

  /// The server's record of the newest uploaded photo, if any.
  final PhotoRecord? record;

  /// The newest photo left the device but has no record yet.
  final bool checking;

  /// Opens the camera; `true` replaces photos not uploaded yet.
  final void Function(bool retake) onTake;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final waiting = queued
        .where((p) => p.state == PendingPhotoState.waiting)
        .length;
    final refused = queued.length - waiting;
    final record = queued.isEmpty && !checking ? this.record : null;
    final retake = queued.isNotEmpty || checking || this.record != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: () => onTake(retake),
              icon: const Icon(Icons.photo_camera_outlined),
              label: Text(retake ? 'Retake photo' : 'Take photo'),
            ),
            if (waiting > 0)
              Text(
                waiting == 1
                    ? 'Photo waiting to upload'
                    : '$waiting photos waiting to upload',
              ),
            if (refused > 0)
              Text(
                'Upload refused. Retake the photo.',
                style: TextStyle(color: colors.error),
              ),
            if (checking) const Text('Photo uploaded, being checked'),
            if (record != null && record.isAccepted)
              const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.check_circle_outline, size: 18),
                  SizedBox(width: 4),
                  Text('Photo accepted'),
                ],
              ),
          ],
        ),
        if (record?.reason case final reason?)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Photo refused: ${reason.message}'
              '${reason.retakeHelps ? ' Retake the photo.' : ''}',
              style: TextStyle(color: colors.error),
            ),
          ),
        const SizedBox(height: 4),
        Text(
          'Photograph the equipment only: no people, faces, vehicle plates '
          'or documents with personal details.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

/// A number or text answer, saved when submitted or with the save button.
class _TypedAnswer extends StatefulWidget {
  const _TypedAnswer({
    super.key,
    required this.question,
    required this.answer,
    required this.enabled,
    required this.onAnswer,
  });

  final Question question;
  final Object? answer;
  final bool enabled;
  final bool Function(Object value) onAnswer;

  @override
  State<_TypedAnswer> createState() => _TypedAnswerState();
}

class _TypedAnswerState extends State<_TypedAnswer> {
  late final _controller = TextEditingController(text: _text(widget.answer));
  String? _error;

  static String _text(Object? answer) => answer == null ? '' : '$answer';

  bool get _isNumber => widget.question.type == QuestionType.number;

  @override
  void didUpdateWidget(_TypedAnswer oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Show an answer that arrived from the server, unless the field is
    // being edited.
    if (oldWidget.answer != widget.answer &&
        _controller.text == _text(oldWidget.answer)) {
      _controller.text = _text(widget.answer);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final text = _controller.text.trim();
    final q = widget.question;
    if (text.isEmpty) {
      setState(() => _error = 'Enter an answer first.');
      return;
    }
    Object value = text;
    if (_isNumber) {
      final parsed = num.tryParse(text.replaceAll(',', '.'));
      if (parsed == null || !isValidAnswer(q, parsed)) {
        final range = [
          if (q.min != null) 'from ${q.min}',
          if (q.max != null) 'to ${q.max}',
        ].join(' ');
        setState(
          () => _error = 'Enter a number${range.isEmpty ? '' : ' $range'}.',
        );
        return;
      }
      value = parsed;
    }
    setState(() => _error = null);
    widget.onAnswer(value);
  }

  @override
  Widget build(BuildContext context) {
    final q = widget.question;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: TextField(
            controller: _controller,
            enabled: widget.enabled,
            keyboardType: _isNumber
                ? const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  )
                : TextInputType.multiline,
            maxLines: _isNumber ? 1 : null,
            maxLength: _isNumber ? null : maxTextAnswer,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              suffixText: q.unit,
              errorText: _error,
              labelText: _isNumber ? 'Value' : 'Answer',
            ),
            onSubmitted: (_) => _save(),
          ),
        ),
        const SizedBox(width: 8),
        IconButton.filledTonal(
          tooltip: 'Save answer',
          onPressed: widget.enabled ? _save : null,
          icon: const Icon(Icons.check),
        ),
      ],
    );
  }
}

/// Adds a free-text note to the inspection.
class NoteComposer extends StatefulWidget {
  const NoteComposer({super.key, required this.onAdd});

  /// Returns false if the note was refused.
  final bool Function(String text) onAdd;

  @override
  State<NoteComposer> createState() => _NoteComposerState();
}

class _NoteComposerState extends State<NoteComposer> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(
        child: TextField(
          controller: _controller,
          maxLength: maxNoteLength,
          maxLines: null,
          decoration: const InputDecoration(
            labelText: 'Add a note',
            border: OutlineInputBorder(),
          ),
        ),
      ),
      const SizedBox(width: 8),
      IconButton.filledTonal(
        tooltip: 'Add note',
        onPressed: () {
          if (widget.onAdd(_controller.text)) _controller.clear();
        },
        icon: const Icon(Icons.add),
      ),
    ],
  );
}
