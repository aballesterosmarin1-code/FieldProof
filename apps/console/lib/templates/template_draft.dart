import 'dart:convert';

import 'package:fieldproof_core/fieldproof_core.dart';

/// The result of checking the editor text before publishing.
final class DraftCheck {
  const DraftCheck._({required this.problems, this.json, this.version});

  /// Everything that blocks publishing, in words; empty when publishable.
  final List<String> problems;

  /// The decoded JSON, when the text is a JSON object.
  final Map<String, Object?>? json;

  /// The parsed version, when [problems] is empty.
  final TemplateVersion? version;

  bool get canPublish => problems.isEmpty && version != null;
}

/// Checks [text] as the next version of a template.
///
/// [baseVersion] is the latest published version the edit started from (0
/// for a new template); the draft must be numbered `baseVersion + 1`. When
/// editing an existing template, [templateId] is fixed. The validator is
/// the same one the server runs, so a draft that passes here is refused by
/// the server only if someone else published meanwhile or nothing changed.
DraftCheck checkDraft(
  String text, {
  required int baseVersion,
  String? templateId,
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException catch (error) {
    return DraftCheck._(problems: ['Not valid JSON: ${_formatError(error)}']);
  }
  if (decoded is! Map<String, Object?>) {
    return const DraftCheck._(
      problems: ['The template must be one JSON object ({ … }).'],
    );
  }

  final problems = [
    for (final issue in validateTemplateJson(decoded))
      describeTemplateIssue(issue),
  ];
  final expected = baseVersion + 1;
  // A version that is not a whole number is already reported above.
  final number = decoded['version'];
  if (isJsonInteger(number) && (number! as num).toInt() != expected) {
    problems.add(
      baseVersion == 0
          ? 'Version: a new template starts at 1'
          : 'Version: must be $expected (the next after v$baseVersion)',
    );
  }
  if (templateId != null && decoded['templateId'] != templateId) {
    problems.add(
      'Template ID: must stay "$templateId"; start a new template to use '
      'another ID',
    );
  }
  if (problems.isNotEmpty) {
    return DraftCheck._(problems: problems, json: decoded);
  }
  return DraftCheck._(
    problems: const [],
    json: decoded,
    version: TemplateVersion.fromJson(decoded),
  );
}

/// [version] as indented JSON in the shared field order, renumbered to
/// [nextVersion] for editing.
String draftTextFrom(TemplateVersion version, {required int nextVersion}) {
  final json = version.toJson()..['version'] = nextVersion;
  return const JsonEncoder.withIndent('  ').convert(json);
}

/// A small valid template to start from.
String starterDraftText() => const JsonEncoder.withIndent('  ').convert({
  'templateId': 'new-checklist',
  'version': 1,
  'title': 'New checklist',
  'assetType': 'fire_door',
  'questions': [
    {
      'id': 'closes_fully',
      'type': 'yes_no',
      'prompt': 'Does the door close fully on its own?',
      'required': true,
    },
    {'id': 'remarks', 'type': 'text', 'prompt': 'Remarks', 'required': false},
  ],
  'rules': [
    {
      'id': 'door_does_not_close',
      'when': {'questionId': 'closes_fully', 'operator': 'eq', 'value': false},
      'severity': 'critical',
      'action': 'Adjust or replace the door closer',
    },
  ],
  'requiredPhotos': ['closes_fully'],
  'reinspectionDays': {'pass': 180, 'minor': 90, 'major': 30, 'critical': 7},
});

/// One-line summary of a valid version for the editor.
List<String> describeVersion(TemplateVersion version) {
  final bySeverity = <Severity, int>{};
  for (final rule in version.rules) {
    bySeverity[rule.severity] = (bySeverity[rule.severity] ?? 0) + 1;
  }
  final required = version.questions.where((q) => q.required).length;
  final days = version.reinspectionDays;
  return [
    '${version.questions.length} questions ($required required)',
    version.rules.isEmpty
        ? 'No scoring rules: every complete inspection passes'
        : '${version.rules.length} rules: '
              '${[for (final s in Severity.values.reversed)
                if (bySeverity[s] != null) '${bySeverity[s]} ${s.wireName}'].join(', ')}',
    version.requiredPhotos.isEmpty
        ? 'No required photos'
        : 'Photos required for: ${version.requiredPhotos.join(', ')}',
    'Re-inspect after ${days.pass} days if passed; after a failure: '
        'minor ${days.minor}, major ${days.major}, critical ${days.critical}',
  ];
}

String _formatError(FormatException error) {
  final offset = error.offset;
  final source = error.source;
  if (offset == null || source is! String) return error.message;
  final before = source.substring(0, offset.clamp(0, source.length));
  final line = '\n'.allMatches(before).length + 1;
  final column = offset - (before.lastIndexOf('\n') + 1) + 1;
  return '${error.message} (line $line, column $column)';
}
