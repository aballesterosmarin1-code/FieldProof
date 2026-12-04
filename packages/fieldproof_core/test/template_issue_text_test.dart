import 'dart:convert';
import 'dart:io';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:test/test.dart';

void main() {
  group('describeTemplatePath', () {
    test('names nested items by position, counting from 1', () {
      expect(describeTemplatePath(r'$'), 'Template');
      expect(describeTemplatePath('title'), 'Title');
      expect(
        describeTemplatePath('questions[2].options[0].id'),
        'Question 3, option 1, ID',
      );
      expect(
        describeTemplatePath('rules[11].when.questionId'),
        'Rule 12, condition, question',
      );
      expect(describeTemplatePath('requiredPhotos[0]'), 'Required photo 1');
      expect(
        describeTemplatePath('reinspectionDays.minor'),
        'Re-inspection days, minor',
      );
    });

    test('keeps unknown field names as they are', () {
      expect(describeTemplatePath('colour'), 'Colour');
      expect(describeTemplatePath('questions[0].hint'), 'Question 1, hint');
    });
  });

  test('describes an issue as location and problem', () {
    expect(
      describeTemplateIssue(
        const TemplateIssue('operator_not_allowed', 'rules[0].when.operator'),
      ),
      'Rule 1, condition, operator: cannot be used with this type of '
      'question',
    );
  });

  test('every issue code the validator emits has words', () {
    // The validator's codes, read from its source so a new code without a
    // message fails here.
    final source = File('lib/src/templates/template_validation.dart')
        .readAsStringSync();
    final codes = {
      for (final m in RegExp(
        r"'((?:invalid|missing|unknown|too|duplicate|operator|days)_[a-z_]+)'",
      ).allMatches(source))
        m.group(1)!,
    };
    expect(codes, isNotEmpty);
    expect(templateIssueMessages.keys.toSet(), containsAll(codes));
    expect(codes, containsAll(templateIssueMessages.keys));
  });

  test('the shared invalid fixtures read without raw codes', () {
    final dir = Directory('../../fixtures/scoring-golden/invalid-templates');
    for (final file in dir.listSync().whereType<File>()) {
      final fixture =
          jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      for (final issue in validateTemplateJson(fixture['template'])) {
        expect(
          describeTemplateIssue(issue),
          isNot(endsWith(': ${issue.code}')),
          reason: '${file.path}: $issue',
        );
      }
    }
  });
}
