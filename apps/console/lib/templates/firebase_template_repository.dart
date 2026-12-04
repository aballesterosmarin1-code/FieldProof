import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:fieldproof_core/fieldproof_core.dart';

import 'template_repository.dart';

/// Fields the server adds to a stored version; not part of the template.
const _serverFields = {'publishedAt', 'publishedBy'};

/// [TemplateRepository] on Cloud Firestore and Cloud Functions.
final class FirebaseTemplateRepository implements TemplateRepository {
  FirebaseTemplateRepository(this._firestore, this._functions);

  final FirebaseFirestore _firestore;
  final FirebaseFunctions _functions;

  @override
  Stream<List<TemplateSummary>> watchTemplates(String orgId) => _firestore
      .collection('orgs/$orgId/templates')
      .snapshots()
      .map((snapshot) {
        final summaries = [
          for (final doc in snapshot.docs)
            TemplateSummary(
              templateId: doc.id,
              title: doc.data()['title'] as String? ?? doc.id,
              assetType: doc.data()['assetType'] as String? ?? '',
              latestVersion:
                  (doc.data()['latestVersion'] as num?)?.toInt() ?? 0,
            ),
        ];
        summaries.sort((a, b) => a.title.compareTo(b.title));
        return summaries;
      });

  @override
  Future<Map<String, Object?>?> loadVersion(
    String orgId,
    String templateId,
    int version,
  ) async {
    final snapshot = await _firestore
        .doc('orgs/$orgId/templates/$templateId/versions/$version')
        .get();
    final data = snapshot.data();
    if (data == null) return null;
    return {
      for (final entry in data.entries)
        if (!_serverFields.contains(entry.key)) entry.key: entry.value,
    };
  }

  @override
  Future<int> publish({
    required String templateId,
    required int baseVersion,
    required Map<String, Object?> template,
  }) async {
    try {
      final result = await _functions
          .httpsCallable('publishTemplateVersion')
          .call<Map<String, Object?>>({
            'templateId': templateId,
            'baseVersion': baseVersion,
            'template': template,
          });
      return (result.data['version']! as num).toInt();
    } on FirebaseFunctionsException catch (error) {
      final details = error.details is Map
          ? Map<String, Object?>.from(error.details as Map)
          : const <String, Object?>{};
      throw PublishRefused(
        PublishRefusalReason.fromWire(details['reason']),
        error.message ?? error.code,
        issues: [
          for (final issue in (details['issues'] as List? ?? const []))
            if (issue is Map)
              TemplateIssue('${issue['code']}', '${issue['path']}'),
        ],
        latestVersion: (details['latestVersion'] as num?)?.toInt(),
      );
    }
  }
}
