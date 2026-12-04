import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:test/test.dart';

Map<String, Object?> _template() => {
  'templateId': 'ladder-monthly',
  'version': 3,
  'title': 'Monthly ladder check',
  'assetType': 'ladder',
  'questions': [
    {
      'id': 'feet_ok',
      'type': 'yes_no',
      'prompt': 'Are the anti-slip feet intact?',
      'required': true,
    },
  ],
  'rules': [
    {
      'id': 'feet_worn',
      'when': {'questionId': 'feet_ok', 'operator': 'eq', 'value': false},
      'severity': 'critical',
      'action': 'Remove from use',
    },
  ],
  'requiredPhotos': <String>[],
  'reinspectionDays': {'pass': 30, 'minor': 30, 'major': 7, 'critical': 1},
};

void main() {
  group('wire names', () {
    test('match the TypeScript engine', () {
      expect(QuestionType.values.map((t) => t.wireName), [
        'yes_no',
        'choice',
        'number',
        'text',
      ]);
      expect(RuleOperator.values.map((o) => o.wireName), [
        'eq',
        'neq',
        'lt',
        'lte',
        'gt',
        'gte',
        'in',
        'not_in',
      ]);
      expect(Severity.values.map((s) => s.wireName), [
        'minor',
        'major',
        'critical',
      ]);
      expect(InspectionResult.values.map((r) => r.wireName), [
        'pass',
        'pass_with_findings',
        'fail',
        'incomplete',
      ]);
    });

    test('text questions cannot be scored', () {
      expect(QuestionType.text.operators, isEmpty);
    });
  });

  group('TemplateVersion', () {
    test('accepts whole-number doubles for integer fields', () {
      final json = _template()..['version'] = 3.0;
      expect(TemplateVersion.fromJson(json).version, 3);
    });

    test('published versions cannot be changed through the model', () {
      final version = TemplateVersion.fromJson(_template());
      expect(
        () => version.requiredPhotos.add('feet_ok'),
        throwsUnsupportedError,
      );
    });

    test('equal-day intervals are allowed, longer ones for worse are not', () {
      expect(validateTemplateJson(_template()), isEmpty);
      final json = _template()
        ..['reinspectionDays'] = {
          'pass': 30,
          'minor': 30,
          'major': 31,
          'critical': 1,
        };
      expect(validateTemplateJson(json), [
        const TemplateIssue('days_out_of_order', 'reinspectionDays'),
      ]);
    });

    test('text length is counted in UTF-16 code units', () {
      final json = _template()..['title'] = '🧯' * 60;
      expect(validateTemplateJson(json), isEmpty);
      json['title'] = '${'🧯' * 60}x';
      expect(validateTemplateJson(json), [
        const TemplateIssue('invalid_text', 'title'),
      ]);
    });

    test('lookup by question ID', () {
      final version = TemplateVersion.fromJson(_template());
      expect(version.question('feet_ok')?.type, QuestionType.yesNo);
      expect(version.question('missing'), isNull);
    });
  });

  group('LocalDate', () {
    test('parses only real zero-padded dates', () {
      expect(LocalDate.parse('2028-02-29').toString(), '2028-02-29');
      for (final bad in [
        '2026-02-29',
        '2026-13-01',
        '2026-00-10',
        '2026-1-01',
        '1999-12-31',
        '3000-01-01',
        '2026-12-03T00:00',
        ' 2026-12-03',
      ]) {
        expect(() => LocalDate.parse(bad), throwsFormatException, reason: bad);
      }
    });

    test('adds calendar days across months, leap days and years', () {
      final date = LocalDate.parse('2026-12-03');
      expect(date.plusDays(0), date);
      expect(date.plusDays(29).toString(), '2027-01-01');
      expect(
        LocalDate.parse('2028-02-28').plusDays(1).toString(),
        '2028-02-29',
      );
      expect(
        LocalDate.parse('2026-03-28').plusDays(3650).toString(),
        '2036-03-25',
      );
    });
  });

  test('ScoringInput rejects a null answers map', () {
    expect(
      () => ScoringInput.fromJson({
        'answers': null,
        'photos': <String>[],
        'completedOn': '2026-12-03',
      }),
      throwsA(
        isA<ScoringInputException>().having(
          (e) => e.code,
          'code',
          'invalid_input',
        ),
      ),
    );
  });
}
