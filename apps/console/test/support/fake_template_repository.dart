import 'dart:async';
import 'dart:convert';

import 'package:fieldproof_console/templates/template_repository.dart';
import 'package:fieldproof_core/fieldproof_core.dart';

/// In-memory [TemplateRepository] with the server's publish rules: the next
/// number only, never overwrite, refuse stale and unchanged versions.
final class FakeTemplateRepository implements TemplateRepository {
  /// `templateId` → versions in order (index 0 = v1), per org.
  final Map<String, Map<String, List<Map<String, Object?>>>> orgs = {};
  final List<({String templateId, int baseVersion})> publishCalls = [];
  final _changes = StreamController<void>.broadcast();

  /// When set, the next [publish] throws it instead.
  PublishRefused? nextRefusal;

  /// Stores [json] as the next version directly, as another admin would.
  void seed(String orgId, Map<String, Object?> json) {
    final templates = orgs.putIfAbsent(orgId, () => {});
    templates.putIfAbsent(json['templateId']! as String, () => []).add(json);
    _changes.add(null);
  }

  List<TemplateSummary> _summaries(String orgId) {
    final list = [
      for (final MapEntry(key: id, value: versions)
          in (orgs[orgId] ?? const {}).entries)
        TemplateSummary(
          templateId: id,
          title: versions.last['title']! as String,
          assetType: versions.last['assetType']! as String,
          latestVersion: versions.length,
        ),
    ];
    return list..sort((a, b) => a.title.compareTo(b.title));
  }

  @override
  Stream<List<TemplateSummary>> watchTemplates(String orgId) async* {
    yield _summaries(orgId);
    await for (final _ in _changes.stream) {
      yield _summaries(orgId);
    }
  }

  @override
  Future<Map<String, Object?>?> loadVersion(
    String orgId,
    String templateId,
    int version,
  ) async {
    final versions = orgs[orgId]?[templateId];
    if (versions == null || version < 1 || version > versions.length) {
      return null;
    }
    return jsonDecode(jsonEncode(versions[version - 1]))
        as Map<String, Object?>;
  }

  @override
  Future<int> publish({
    required String templateId,
    required int baseVersion,
    required Map<String, Object?> template,
  }) async {
    publishCalls.add((templateId: templateId, baseVersion: baseVersion));
    final refusal = nextRefusal;
    if (refusal != null) {
      nextRefusal = null;
      throw refusal;
    }
    final issues = validateTemplateJson(template);
    if (issues.isNotEmpty) {
      throw PublishRefused(
        PublishRefusalReason.invalidTemplate,
        'The template has problems.',
        issues: issues,
      );
    }
    final versions = orgs.putIfAbsent('acme', () => {})[templateId] ?? [];
    if (versions.length != baseVersion) {
      throw PublishRefused(
        PublishRefusalReason.staleVersion,
        'stale',
        latestVersion: versions.length,
      );
    }
    if (versions.isNotEmpty && _content(versions.last) == _content(template)) {
      throw PublishRefused(
        PublishRefusalReason.unchanged,
        'unchanged',
        latestVersion: versions.length,
      );
    }
    seed('acme', template);
    return baseVersion + 1;
  }

  static String _content(Map<String, Object?> json) =>
      jsonEncode(TemplateVersion.fromJson({...json, 'version': 1}).toJson());
}
