import 'dart:async';
import 'dart:typed_data';

import 'package:fieldproof_console/client/client_report_repository.dart';

/// In-memory [ClientReportRepository]: reports per client, PDFs by path.
final class FakeClientReportRepository implements ClientReportRepository {
  final Map<String, List<ClientReport>> reports = {};
  final Map<String, Uint8List> pdfs = {};
  final List<String> queriedClients = [];
  final List<String> loaded = [];

  @override
  Stream<List<ClientReport>> watchClientReports(String orgId, String clientId) {
    queriedClients.add(clientId);
    final list = List.of(reports[clientId] ?? const <ClientReport>[]);
    sortClientReports(list);
    return Stream.value(list);
  }

  @override
  Future<Uint8List?> loadPdf(String path) async {
    loaded.add(path);
    return pdfs[path];
  }
}
