import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

import 'report_draft_repository.dart';

/// [ReportDraftRepository] on Cloud Firestore and Cloud Functions.
final class FirebaseReportDraftRepository implements ReportDraftRepository {
  FirebaseReportDraftRepository(this._firestore, this._functions);

  final FirebaseFirestore _firestore;
  final FirebaseFunctions _functions;

  @override
  Stream<List<ReportDraft>> watchDrafts(String orgId, String inspectionId) =>
      _firestore
          .collection('orgs/$orgId/ai_drafts')
          .where('inspectionId', isEqualTo: inspectionId)
          .snapshots()
          .map((snapshot) {
            final list = [
              for (final doc in snapshot.docs)
                reportDraftFrom(doc.id, doc.data()),
            ];
            sortNewestFirst(list);
            return list;
          });

  @override
  Future<DraftRequestResult> requestDraft(String inspectionId) async {
    final data = await _call('requestReportDraft', {
      'inspectionId': inspectionId,
    });
    return (
      draftId: '${data['draftId']}',
      status: ReportDraftStatus.fromWire(data['status']),
      issues: draftIssuesFrom(data['issues']),
      created: data['created'] == true,
    );
  }

  @override
  Future<void> review({
    required String draftId,
    required bool approve,
    ReportDraftContent? content,
    String? note,
  }) => _call('reviewReportDraft', {
    'draftId': draftId,
    'decision': approve ? 'approve' : 'reject',
    if (content != null) 'content': content.toJson(),
    'note': ?note,
  });

  @override
  Future<ApproveReportResult> approveReport(String draftId) async {
    final data = await _call('approveReport', {'draftId': draftId});
    return (
      reportId: '${data['reportId']}',
      sha256: '${data['sha256']}',
      pdfPath: '${data['pdfPath']}',
      created: data['created'] == true,
    );
  }

  Future<Map<String, Object?>> _call(
    String name,
    Map<String, Object?> payload,
  ) async {
    try {
      final result = await _functions
          .httpsCallable(name)
          .call<Map<String, Object?>>(payload);
      return result.data;
    } on FirebaseFunctionsException catch (error) {
      final details = error.details is Map
          ? Map<String, Object?>.from(error.details as Map)
          : const <String, Object?>{};
      throw DraftRefused(
        DraftRefusalReason.fromWire(details['reason']),
        error.message ?? error.code,
        issues: draftIssuesFrom(details['issues']),
      );
    }
  }
}

/// Newest first; drafts without a server time yet (just written) first.
void sortNewestFirst(List<ReportDraft> drafts) => drafts.sort((a, b) {
  final at = a.createdAt, bt = b.createdAt;
  if (at == null || bt == null) {
    if (at != bt) return at == null ? -1 : 1;
  } else if (at != bt) {
    return bt.compareTo(at);
  }
  return a.draftId.compareTo(b.draftId);
});

/// Reads a stored draft; unexpected field types become null or empty.
ReportDraft reportDraftFrom(String id, Map<String, Object?> data) {
  final decision = data['decision'];
  final facts = data['facts'];
  final report = data['report'];
  final created = data['createdAt'];
  return ReportDraft(
    draftId: id,
    inspectionId: data['inspectionId'] as String? ?? '',
    status: ReportDraftStatus.fromWire(data['status']),
    model: data['model'] as String? ?? '',
    promptVersion: data['promptVersion'] as String? ?? '',
    content: draftContentFrom(data['content']),
    issues: draftIssuesFrom(data['issues']),
    createdAt: created is Timestamp ? created.toDate().toUtc() : null,
    approvedContent: draftContentFrom(data['approvedContent']),
    decidedBy: decision is Map ? decision['by'] as String? : null,
    decisionNote: decision is Map ? decision['note'] as String? : null,
    edited: decision is Map && decision['edited'] == true,
    allowedActions: [
      if (facts is Map && facts['allowedActions'] is List)
        for (final a in facts['allowedActions'] as List) '$a',
    ],
    prompts: {
      if (facts is Map && facts['questions'] is List)
        for (final q in facts['questions'] as List)
          if (q is Map) '${q['questionId']}': '${q['prompt']}',
    },
    report:
        report is Map &&
            report['reportId'] is String &&
            report['sha256'] is String
        ? ApprovedReportRef(
            reportId: report['reportId'] as String,
            sha256: report['sha256'] as String,
          )
        : null,
  );
}
