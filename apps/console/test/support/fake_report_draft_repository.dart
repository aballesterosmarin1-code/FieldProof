import 'dart:async';

import 'package:fieldproof_console/reports/report_draft_repository.dart';

/// In-memory [ReportDraftRepository]. [requestDraft] stores [nextDraft]
/// (or throws [nextRefusal]); [review] applies the callable's once-only
/// rule and, when set, refuses edits with [editRefusal].
final class FakeReportDraftRepository implements ReportDraftRepository {
  final List<ReportDraft> drafts = [];
  final List<
    ({String draftId, bool approve, ReportDraftContent? content, String? note})
  >
  reviews = [];
  int requests = 0;
  final List<String> approvals = [];

  /// Thrown by the next [approveReport], when set.
  DraftRefused? approveRefusal;

  ReportDraft? nextDraft;
  DraftRefused? nextRefusal;
  DraftRefused? editRefusal;

  final _changes = StreamController<void>.broadcast();

  void add(ReportDraft draft) {
    drafts.insert(0, draft);
    _changes.add(null);
  }

  List<ReportDraft> _of(String inspectionId) => [
    for (final d in drafts)
      if (d.inspectionId == inspectionId) d,
  ];

  @override
  Stream<List<ReportDraft>> watchDrafts(
    String orgId,
    String inspectionId,
  ) async* {
    yield _of(inspectionId);
    await for (final _ in _changes.stream) {
      yield _of(inspectionId);
    }
  }

  @override
  Future<DraftRequestResult> requestDraft(String inspectionId) async {
    requests++;
    final refusal = nextRefusal;
    if (refusal != null) {
      nextRefusal = null;
      throw refusal;
    }
    final draft = nextDraft!;
    nextDraft = null;
    add(draft);
    return (
      draftId: draft.draftId,
      status: draft.status,
      issues: draft.issues,
      created: true,
    );
  }

  @override
  Future<void> review({
    required String draftId,
    required bool approve,
    ReportDraftContent? content,
    String? note,
  }) async {
    reviews.add((
      draftId: draftId,
      approve: approve,
      content: content,
      note: note,
    ));
    final i = drafts.indexWhere((d) => d.draftId == draftId);
    final draft = drafts[i];
    if (draft.status != ReportDraftStatus.draft) {
      throw const DraftRefused(
        DraftRefusalReason.draftNotPending,
        'already decided',
      );
    }
    if (content != null && editRefusal != null) throw editRefusal!;
    drafts[i] = ReportDraft(
      draftId: draft.draftId,
      inspectionId: draft.inspectionId,
      status: approve ? ReportDraftStatus.approved : ReportDraftStatus.rejected,
      model: draft.model,
      promptVersion: draft.promptVersion,
      content: draft.content,
      approvedContent: approve ? (content ?? draft.content) : null,
      decidedBy: 'u-priya',
      decisionNote: note,
      edited: content != null,
      allowedActions: draft.allowedActions,
      prompts: draft.prompts,
    );
    _changes.add(null);
  }

  @override
  Future<ApproveReportResult> approveReport(String draftId) async {
    approvals.add(draftId);
    final refusal = approveRefusal;
    if (refusal != null) {
      approveRefusal = null;
      throw refusal;
    }
    final i = drafts.indexWhere((d) => d.draftId == draftId);
    final existing = drafts[i].report;
    if (existing != null) {
      return (
        reportId: existing.reportId,
        sha256: existing.sha256,
        pdfPath:
            'orgs/acme/inspections/insp_1/reports/${existing.reportId}.pdf',
        created: false,
      );
    }
    final sha = 'ab12' * 16;
    final report = ApprovedReportRef(
      reportId: 'rep_${sha.substring(0, 40)}',
      sha256: sha,
    );
    drafts[i] = drafts[i].withReport(report);
    _changes.add(null);
    return (
      reportId: report.reportId,
      sha256: sha,
      pdfPath: 'orgs/acme/inspections/insp_1/reports/${report.reportId}.pdf',
      created: true,
    );
  }
}
