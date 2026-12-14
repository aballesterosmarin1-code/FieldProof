import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../reports/report_draft_repository.dart';

final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');
final RegExp _reportIdPattern = RegExp(r'^rep_[0-9a-f]{40}$');

/// An approved report as a client viewer reads it: the stored
/// `orgs/{org}/reports/{reportId}` document written by `approveReport`.
final class ClientReport {
  const ClientReport({
    required this.reportId,
    required this.inspectionId,
    required this.assetId,
    required this.templateId,
    required this.templateVersion,
    required this.result,
    required this.completedOn,
    required this.reinspectionDue,
    required this.approvedOn,
    required this.approverName,
    required this.content,
    required this.pdfPath,
    required this.sha256,
    required this.bytes,
  });

  final String reportId;
  final String inspectionId;
  final String? assetId;
  final String templateId;
  final int templateVersion;
  final String result;
  final String completedOn;
  final String reinspectionDue;
  final String approvedOn;
  final String approverName;
  final ReportDraftContent content;
  final String pdfPath;
  final String sha256;
  final int bytes;
}

/// Reads a stored report; null when it is malformed, so a broken document
/// is left out instead of shown half-empty. The report ID must be the hash
/// prefix and the PDF path must end in that ID, as `approveReport` writes
/// them.
ClientReport? clientReportFrom(String id, Map<String, Object?> data) {
  final content = draftContentFrom(data['content']);
  final sha = data['sha256'];
  final pdfPath = data['pdfPath'];
  String? text(String key) => data[key] is String ? data[key] as String : null;
  final inspectionId = text('inspectionId');
  final templateId = text('templateId');
  final result = text('result');
  final completedOn = text('completedOn');
  final due = text('reinspectionDue');
  final approvedOn = text('approvedOn');
  if (content == null ||
      sha is! String ||
      !_sha256Pattern.hasMatch(sha) ||
      !_reportIdPattern.hasMatch(id) ||
      id != 'rep_${sha.substring(0, 40)}' ||
      pdfPath is! String ||
      !pdfPath.endsWith('/reports/$id.pdf') ||
      inspectionId == null ||
      templateId == null ||
      result == null ||
      completedOn == null ||
      due == null ||
      approvedOn == null) {
    return null;
  }
  return ClientReport(
    reportId: id,
    inspectionId: inspectionId,
    assetId: text('assetId'),
    templateId: templateId,
    templateVersion: switch (data['templateVersion']) {
      final num v => v.toInt(),
      _ => 0,
    },
    result: result,
    completedOn: completedOn,
    reinspectionDue: due,
    approvedOn: approvedOn,
    approverName: text('approverName') ?? 'a supervisor',
    content: content,
    pdfPath: pdfPath,
    sha256: sha,
    bytes: switch (data['bytes']) {
      final num v => v.toInt(),
      _ => 0,
    },
  );
}

/// Newest approval first; ties by report ID so the order is stable.
void sortClientReports(List<ClientReport> reports) => reports.sort((a, b) {
  final byDate = b.approvedOn.compareTo(a.approvedOn);
  return byDate != 0 ? byDate : a.reportId.compareTo(b.reportId);
});

/// Outcome of checking a downloaded PDF against its report.
enum PdfCheck {
  /// The PDF's SHA-256 is the one stored on the report.
  matches,

  /// The PDF differs from the one that was approved.
  mismatch,

  /// The PDF could not be downloaded.
  unavailable,
}

/// Compares [pdf] with the SHA-256 recorded when [report] was approved.
PdfCheck checkReportPdf(ClientReport report, Uint8List? pdf) {
  if (pdf == null) return PdfCheck.unavailable;
  final digest = sha256.convert(pdf).toString();
  return digest == report.sha256 &&
          report.reportId == 'rep_${digest.substring(0, 40)}'
      ? PdfCheck.matches
      : PdfCheck.mismatch;
}

/// Approved reports of one client, and their PDFs.
abstract interface class ClientReportRepository {
  /// The org's approved reports whose `clientId` is [clientId]. The rules
  /// refuse a list without this filter.
  Stream<List<ClientReport>> watchClientReports(String orgId, String clientId);

  /// The PDF at [path], or null when it cannot be downloaded.
  Future<Uint8List?> loadPdf(String path);
}

final clientReportRepositoryProvider = Provider<ClientReportRepository>(
  (ref) => throw UnimplementedError('clientReportRepositoryProvider not set'),
);

final clientReportsProvider = StreamProvider.autoDispose
    .family<List<ClientReport>, (String, String)>(
      (ref, key) => ref
          .watch(clientReportRepositoryProvider)
          .watchClientReports(key.$1, key.$2),
    );
