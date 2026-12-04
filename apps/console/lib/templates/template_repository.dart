import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One row of the template list: the head document
/// `orgs/{orgId}/templates/{templateId}`, written by `publishTemplateVersion`.
final class TemplateSummary {
  const TemplateSummary({
    required this.templateId,
    required this.title,
    required this.assetType,
    required this.latestVersion,
  });

  final String templateId;
  final String title;
  final String assetType;
  final int latestVersion;
}

/// Why the server refused a publish (`details.reason` of the callable).
enum PublishRefusalReason {
  /// The template failed the authoritative validator; see [PublishRefused.issues].
  invalidTemplate('invalid_template'),

  /// The version number does not follow the version the edit started from.
  wrongVersion('wrong_version'),

  /// Someone published a newer version while this edit was open.
  staleVersion('stale_version'),

  /// The content equals the latest published version.
  unchanged('unchanged'),

  /// Any other refusal (permissions, network, server error).
  other('other');

  const PublishRefusalReason(this.wireName);

  final String wireName;

  static PublishRefusalReason fromWire(Object? wireName) => values.firstWhere(
    (r) => r.wireName == wireName,
    orElse: () => PublishRefusalReason.other,
  );
}

/// A refused publish. Nothing was stored.
final class PublishRefused implements Exception {
  const PublishRefused(
    this.reason,
    this.message, {
    this.issues = const [],
    this.latestVersion,
  });

  final PublishRefusalReason reason;
  final String message;

  /// Problems found by the server validator, for [PublishRefusalReason.invalidTemplate].
  final List<TemplateIssue> issues;

  /// The latest published version, when the server reported it.
  final int? latestVersion;

  @override
  String toString() => 'PublishRefused(${reason.wireName}): $message';
}

/// Checklist templates of one org. Reads come from Firestore (staff can read
/// them under the security rules); publishing goes through the admin-only
/// `publishTemplateVersion` callable, the only writer of templates.
abstract interface class TemplateRepository {
  /// The org's templates, ordered by title, updated as versions are published.
  Stream<List<TemplateSummary>> watchTemplates(String orgId);

  /// The stored JSON of one published version, without server fields, or
  /// null if it does not exist.
  Future<Map<String, Object?>?> loadVersion(
    String orgId,
    String templateId,
    int version,
  );

  /// Publishes [template] as version `baseVersion + 1` and returns the new
  /// version number. Throws [PublishRefused].
  Future<int> publish({
    required String templateId,
    required int baseVersion,
    required Map<String, Object?> template,
  });
}

/// Overridden in `main.dart` with the Firebase implementation and in tests
/// with a fake.
final templateRepositoryProvider = Provider<TemplateRepository>(
  (ref) => throw UnimplementedError('templateRepositoryProvider not set'),
);
