import 'dart:convert';
import 'dart:io';

import 'package:fieldproof_console/templates/template_draft.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _fixture() => jsonDecode(
  File('../../fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json')
      .readAsStringSync(),
) as Map<String, Object?>;

void main() {
  group('checkDraft', () {
    test('the starter draft is a publishable version 1', () {
      final check = checkDraft(starterDraftText(), baseVersion: 0);
      expect(check.problems, isEmpty);
      expect(check.canPublish, isTrue);
      expect(check.version!.version, 1);
    });

    test('reports malformed JSON with its position', () {
      final check = checkDraft('{\n  "title": }', baseVersion: 0);
      expect(check.canPublish, isFalse);
      expect(check.problems.single, startsWith('Not valid JSON:'));
      expect(check.problems.single, contains('line 2'));
    });

    test('refuses JSON that is not an object', () {
      expect(
        checkDraft('[1, 2]', baseVersion: 0).problems.single,
        'The template must be one JSON object ({ … }).',
      );
    });

    test('lists every validator issue in words', () {
      final json = _fixture()
        ..['rules'] = [
          {
            'id': 'x',
            'when': {'questionId': 'nope', 'operator': 'eq', 'value': true},
            'severity': 'fatal',
            'action': 'Fix it',
          },
        ];
      final check = checkDraft(jsonEncode(json), baseVersion: 0);
      expect(check.problems, [
        'Rule 1, severity: must be minor, major or critical',
        'Rule 1, condition, question: refers to a question that does not '
            'exist',
      ]);
    });

    test('the next version must follow the base version', () {
      final json = _fixture()..['version'] = 3;
      expect(checkDraft(jsonEncode(json), baseVersion: 1).problems, [
        'Version: must be 2 (the next after v1)',
      ]);
      expect(checkDraft(jsonEncode(json), baseVersion: 0).problems, [
        'Version: a new template starts at 1',
      ]);
      json['version'] = 2.0;
      expect(checkDraft(jsonEncode(json), baseVersion: 1).canPublish, isTrue);
    });

    test('an existing template keeps its ID', () {
      final json = _fixture()
        ..['version'] = 2
        ..['templateId'] = 'extinguisher-monthly';
      expect(
        checkDraft(
          jsonEncode(json),
          baseVersion: 1,
          templateId: 'extinguisher-quarterly',
        ).problems.single,
        startsWith('Template ID: must stay "extinguisher-quarterly"'),
      );
    });
  });

  test('draftTextFrom renumbers a published version', () {
    final v1 = TemplateVersion.fromJson(_fixture());
    final text = draftTextFrom(v1, nextVersion: 2);
    final check = checkDraft(
      text,
      baseVersion: 1,
      templateId: 'extinguisher-quarterly',
    );
    expect(check.canPublish, isTrue);
    expect(check.version!.toJson(), {...v1.toJson(), 'version': 2});
  });

  test('describeVersion summarizes questions, rules, photos and days', () {
    final v1 = TemplateVersion.fromJson(_fixture());
    expect(describeVersion(v1), [
      '6 questions (4 required)',
      '6 rules: 2 critical, 3 major, 1 minor',
      'Photos required for: seal_condition',
      'Re-inspect after 90 days if passed; after a failure: minor 60, '
          'major 30, critical 7',
    ]);
  });
}
