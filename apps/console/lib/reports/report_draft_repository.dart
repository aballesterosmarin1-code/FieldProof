import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Shown above every AI draft; the same text the server stores.
const draftLabel = 'AI draft - supervisor approval required';

final class ReportFinding {
  const ReportFinding({required this.questionId, required this.text});

  final String questionId;
  final String text;

  Map<String, Object?> toJson() => {'questionId': questionId, 'text': text};

  @override
  bool operator ==(Object other) =>
      other is ReportFinding &&
      other.questionId == questionId &&
      other.text == text;

  @override
  int get hashCode => Object.hash(questionId, text);
}

bool _sameList<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// A report's content, as `functions/src/reports/draft.ts` defines it.
final class ReportDraftContent {
  const ReportDraftContent({
    required this.summary,
    required this.findings,
    required this.nextSteps,
    required this.limitations,
    required this.reinspectionDue,
  });

  final String summary;
  final List<ReportFinding> findings;
  final List<String> nextSteps;
  final List<String> limitations;
  final String reinspectionDue;

  Map<String, Object?> toJson() => {
    'summary': summary,
    'findings': [for (final f in findings) f.toJson()],
    'nextSteps': nextSteps,
    'limitations': limitations,
    'reinspectionDue': reinspectionDue,
  };

  @override
  bool operator ==(Object other) =>
      other is ReportDraftContent &&
      other.summary == summary &&
      _sameList(other.findings, findings) &&
      _sameList(other.nextSteps, nextSteps) &&
      _sameList(other.limitations, limitations) &&
      other.reinspectionDue == reinspectionDue;

  @override
  int get hashCode => Object.hash(
    summary,
    Object.hashAll(findings),
    Object.hashAll(nextSteps),
    Object.hashAll(limitations),
    reinspectionDue,
  );
}

/// One validator issue: a stable code and where it was found.
final class DraftIssue {
  const DraftIssue({required this.code, required this.path, this.ref});

  final String code;
  final String path;
  final String? ref;
}

/// What a supervisor should know about an issue, in plain words.
String describeDraftIssue(DraftIssue issue) {
  final ref = issue.ref;
  final where = issue.path == r'$' ? 'the draft' : issue.path;
  return switch (issue.code) {
    'missing_finding' => 'No finding for failed question ${ref ?? ''}.',
    'unknown_question' => '$where names a question that does not exist.',
    'question_not_failed' =>
      '$where describes question ${ref ?? ''}, which did not fail.',
    'duplicate_question' => '$where repeats question ${ref ?? ''}.',
    'action_not_allowed' =>
      '$where is not one of the actions of the failed rules.',
    'duplicate_action' => '$where repeats an action.',
    'reinspection_mismatch' =>
      'The re-inspection date differs from the computed date.',
    'date_not_in_facts' =>
      '$where mentions the date ${ref ?? ''}, which is not in the inspection.',
    'severity_not_in_results' =>
      '$where calls something ${ref ?? ''}, but no failed rule has that '
          'severity.',
    'contradicts_result' => '$where contradicts the inspection result.',
    'too_long' => '$where is too long.',
    'too_many' => '$where has too many items.',
    'unsafe_text' => '$where contains a link, markup or hidden characters.',
    'unexpected_field' => '$where is not part of a report.',
    _ => '$where is not valid (${issue.code}).',
  };
}

enum ReportDraftStatus {
  draft('draft', 'Waiting for your review'),
  invalid('invalid', 'Refused by the checks'),
  approved('approved', 'Approved'),
  rejected('rejected', 'Rejected'),
  unknown('', 'Unknown');

  const ReportDraftStatus(this.wireName, this.label);

  final String wireName;
  final String label;

  static ReportDraftStatus fromWire(Object? value) => values.firstWhere(
    (s) => s.wireName == value && s != unknown,
    orElse: () => unknown,
  );
}

/// A stored draft (`orgs/{org}/ai_drafts/{draftId}`).
final class ReportDraft {
  const ReportDraft({
    required this.draftId,
    required this.inspectionId,
    required this.status,
    required this.model,
    required this.promptVersion,
    this.content,
    this.issues = const [],
    this.createdAt,
    this.approvedContent,
    this.decidedBy,
    this.decisionNote,
    this.edited = false,
    this.allowedActions = const [],
    this.prompts = const {},
    this.report,
  });

  final String draftId;
  final String inspectionId;
  final ReportDraftStatus status;
  final String model;
  final String promptVersion;

  /// The model's content; null for an invalid draft.
  final ReportDraftContent? content;
  final List<DraftIssue> issues;
  final DateTime? createdAt;
  final ReportDraftContent? approvedContent;
  final String? decidedBy;
  final String? decisionNote;
  final bool edited;

  /// The failed rules' actions: the only next steps a report may list.
  final List<String> allowedActions;

  /// Question prompts by ID, from the facts the draft was made from.
  final Map<String, String> prompts;

  /// Set once `approveReport` turned this draft into the inspection's
  /// locked report.
  final ApprovedReportRef? report;

  /// A copy with [report] set, as the server records it on the draft.
  ReportDraft withReport(ApprovedReportRef report) => ReportDraft(
    draftId: draftId,
    inspectionId: inspectionId,
    status: status,
    model: model,
    promptVersion: promptVersion,
    content: content,
    issues: issues,
    createdAt: createdAt,
    approvedContent: approvedContent,
    decidedBy: decidedBy,
    decisionNote: decisionNote,
    edited: edited,
    allowedActions: allowedActions,
    prompts: prompts,
    report: report,
  );
}

/// The approved report a draft became: its ID and the PDF's SHA-256.
final class ApprovedReportRef {
  const ApprovedReportRef({required this.reportId, required this.sha256});

  final String reportId;
  final String sha256;
}

/// Outcome of `approveReport`.
typedef ApproveReportResult = ({
  String reportId,
  String sha256,
  String pdfPath,
  bool created,
});

enum DraftRefusalReason {
  inspectionNotFound('inspection_not_found'),
  inspectionNotSubmitted('inspection_not_submitted'),
  factsUnavailable('facts_unavailable'),
  aiDisabled('ai_disabled'),
  modelUnavailable('model_unavailable'),
  aiBudgetExhausted('ai_budget_exhausted'),
  draftNotFound('draft_not_found'),
  draftNotPending('draft_not_pending'),
  draftOutdated('draft_outdated'),
  invalidEdit('invalid_edit'),
  draftNotApproved('draft_not_approved'),
  alreadyApproved('already_approved'),
  other('');

  const DraftRefusalReason(this.wireName);

  final String wireName;

  static DraftRefusalReason fromWire(Object? value) => values.firstWhere(
    (r) => r.wireName == value && r != other,
    orElse: () => other,
  );

  /// What the supervisor should know, in plain words.
  String get explanation => switch (this) {
    aiDisabled =>
      'AI drafting is turned off for this project. Write the report '
          'yourself.',
    modelUnavailable =>
      'The drafting model did not answer. Try again later or write the '
          'report yourself.',
    aiBudgetExhausted =>
      'Your organization has used today\'s AI drafting budget. Write the '
          'report yourself or request a draft tomorrow.',
    inspectionNotSubmitted ||
    inspectionNotFound => 'Only submitted inspections get a report.',
    factsUnavailable =>
      'The inspection\'s stored result cannot be read, so no draft can be '
          'made. Write the report yourself.',
    draftNotFound ||
    draftNotPending => 'This draft was already decided; nothing was changed.',
    draftOutdated =>
      'The inspection changed since this draft was made. Request a new '
          'draft.',
    invalidEdit =>
      'Your edits do not agree with the inspection. Fix the points below.',
    draftNotApproved => 'Approve the draft before approving the report.',
    alreadyApproved =>
      'This inspection already has an approved report; it cannot be '
          'replaced.',
    other => 'The request failed. Check your connection and try again.',
  };
}

/// A refused request or decision. Nothing was stored.
final class DraftRefused implements Exception {
  const DraftRefused(this.reason, this.message, {this.issues = const []});

  final DraftRefusalReason reason;
  final String message;
  final List<DraftIssue> issues;

  @override
  String toString() => 'DraftRefused(${reason.wireName}): $message';
}

/// Outcome of `requestReportDraft`.
typedef DraftRequestResult = ({
  String draftId,
  ReportDraftStatus status,
  List<DraftIssue> issues,
  bool created,
});

/// Report drafts of one org. Reads come from Firestore (supervisors and
/// admins only, under the security rules); requests and decisions go
/// through the `requestReportDraft` and `reviewReportDraft` callables.
abstract interface class ReportDraftRepository {
  /// The inspection's drafts, newest first.
  Stream<List<ReportDraft>> watchDrafts(String orgId, String inspectionId);

  /// Throws [DraftRefused].
  Future<DraftRequestResult> requestDraft(String inspectionId);

  /// Approves (with [content] when edited) or rejects with [note]. Throws
  /// [DraftRefused].
  Future<void> review({
    required String draftId,
    required bool approve,
    ReportDraftContent? content,
    String? note,
  });

  /// Renders the approved draft as the inspection's PDF report, records its
  /// SHA-256 and locks the inspection. Throws [DraftRefused].
  Future<ApproveReportResult> approveReport(String draftId);
}

/// Overridden in `main.dart` with the Firebase implementation and in tests
/// with a fake.
final reportDraftRepositoryProvider = Provider<ReportDraftRepository>(
  (ref) => throw UnimplementedError('reportDraftRepositoryProvider not set'),
);

final reportDraftsProvider = StreamProvider.autoDispose
    .family<List<ReportDraft>, (String, String)>(
      (ref, key) =>
          ref.watch(reportDraftRepositoryProvider).watchDrafts(key.$1, key.$2),
    );

List<DraftIssue> draftIssuesFrom(Object? value) => [
  for (final item in value is List ? value : const [])
    if (item is Map)
      DraftIssue(
        code: '${item['code']}',
        path: '${item['path']}',
        ref: item['ref'] is String ? item['ref'] as String : null,
      ),
];

/// Reads stored content; null when it is missing or malformed.
ReportDraftContent? draftContentFrom(Object? value) {
  if (value is! Map) return null;
  final summary = value['summary'];
  final due = value['reinspectionDue'];
  if (summary is! String || due is! String) return null;
  List<String> strings(Object? list) => [
    for (final s in list is List ? list : const []) '$s',
  ];
  return ReportDraftContent(
    summary: summary,
    findings: [
      for (final f
          in value['findings'] is List ? value['findings'] as List : const [])
        if (f is Map)
          ReportFinding(questionId: '${f['questionId']}', text: '${f['text']}'),
    ],
    nextSteps: strings(value['nextSteps']),
    limitations: strings(value['limitations']),
    reinspectionDue: due,
  );
}
