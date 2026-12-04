// Runs the shared golden fixtures in `fixtures/scoring-golden/` against the
// Dart preview engine. `functions/test/scoring.golden.test.ts` runs the same
// files against the authoritative TypeScript engine, so a divergence between
// the two fails CI.
import 'dart:convert';
import 'dart:io';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:test/test.dart';

final _root = Directory('../../fixtures/scoring-golden');

Object? _readJson(File file) => jsonDecode(file.readAsStringSync());

List<File> _jsonFiles(String dir) =>
    Directory('${_root.path}/$dir')
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.json'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

String _name(File file) => file.uri.pathSegments.last;

void main() {
  final templates = {
    for (final file in _jsonFiles('templates'))
      _name(file).replaceAll('.json', ''): _readJson(file),
  };

  group('golden templates', () {
    test('fixture set is present', () {
      expect(templates, hasLength(greaterThanOrEqualTo(2)));
    });

    for (final MapEntry(:key, :value) in templates.entries) {
      test('$key is valid and round-trips through toJson', () {
        expect(validateTemplateJson(value), isEmpty);
        final version = TemplateVersion.fromJson(value);
        expect(version.toJson(), value);
        expect(TemplateVersion.fromJson(version.toJson()).toJson(), value);
      });
    }
  });

  group('golden scoring cases', () {
    final files = _jsonFiles('cases');

    test('fixture set is present', () {
      expect(files, hasLength(greaterThanOrEqualTo(20)));
    });

    for (final file in files) {
      final fixture = _readJson(file)! as Map<String, Object?>;
      test('${_name(file)}: ${fixture['description']}', () {
        final template = TemplateVersion.fromJson(
          templates[fixture['template']],
        );
        if (fixture.containsKey('expectedError')) {
          expect(
            () => scoreInspection(
              template,
              ScoringInput.fromJson(fixture['input']),
            ),
            throwsA(
              isA<ScoringInputException>().having(
                (e) => e.code,
                'code',
                fixture['expectedError'],
              ),
            ),
          );
        } else {
          final result = scoreInspection(
            template,
            ScoringInput.fromJson(fixture['input']),
          );
          expect(result.toJson(), fixture['expected']);
        }
      });
    }
  });

  group('golden invalid templates', () {
    final files = _jsonFiles('invalid-templates');

    test('fixture set is present', () {
      expect(files, hasLength(greaterThanOrEqualTo(5)));
    });

    for (final file in files) {
      final fixture = _readJson(file)! as Map<String, Object?>;
      test('${_name(file)}: ${fixture['description']}', () {
        final issues = validateTemplateJson(fixture['template']);
        expect([
          for (final i in issues) {'code': i.code, 'path': i.path},
        ], fixture['expectedIssues']);
        expect(
          () => TemplateVersion.fromJson(fixture['template']),
          throwsA(
            isA<TemplateValidationException>().having(
              (e) => e.issues,
              'issues',
              issues,
            ),
          ),
        );
      });
    }
  });
}
