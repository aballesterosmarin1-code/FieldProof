import 'dart:convert';
import 'dart:io';

import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:fieldproof_auth/testing.dart';
import 'package:fieldproof_console/app.dart';
import 'package:fieldproof_console/templates/template_repository.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_template_repository.dart';

const _admin = ActiveSession(
  uid: 'u-admin',
  email: 'ana.admin@acme-demo.example',
  membership: OrgMembership(orgId: 'acme', role: Role.admin),
);

Map<String, Object?> _extinguisher() => jsonDecode(
  File('../../fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json')
      .readAsStringSync(),
) as Map<String, Object?>;

Future<FakeTemplateRepository> _openTemplates(
  WidgetTester tester, {
  void Function(FakeTemplateRepository repo)? setUp,
}) async {
  final repo = FakeTemplateRepository();
  setUp?.call(repo);
  tester.view.physicalSize = const Size(1280, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authGatewayProvider.overrideWithValue(FakeAuthGateway(initial: _admin)),
        templateRepositoryProvider.overrideWithValue(repo),
      ],
      child: const FieldProofConsoleApp(),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Checklist templates'));
  await tester.pumpAndSettle();
  return repo;
}

ButtonStyleButton _publish(WidgetTester tester) =>
    tester.widget<ButtonStyleButton>(
      find.ancestor(
        of: find.textContaining(RegExp(r'^Publish')),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    );

Future<void> _editJson(
  WidgetTester tester,
  Map<String, Object?> Function(Map<String, Object?>) change,
) async {
  final field = find.byKey(const ValueKey('template-json'));
  final text = tester.widget<TextField>(field).controller!.text;
  final json = change(jsonDecode(text) as Map<String, Object?>);
  await tester.enterText(field, jsonEncode(json));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows an empty list with a way to start', (tester) async {
    await _openTemplates(tester);
    expect(find.textContaining('No templates yet'), findsOneWidget);
    expect(find.text('New template'), findsOneWidget);
  });

  testWidgets('lists published templates with their latest version', (
    tester,
  ) async {
    await _openTemplates(
      tester,
      setUp: (repo) {
        repo.seed('acme', _extinguisher());
        repo.seed('acme', {..._extinguisher(), 'version': 2});
        repo.seed('globex', _extinguisher());
      },
    );
    expect(find.text('Quarterly fire extinguisher check'), findsOneWidget);
    expect(
      find.text('extinguisher-quarterly · fire_extinguisher · latest v2'),
      findsOneWidget,
    );
    expect(find.text('Edit as v3'), findsOneWidget);
  });

  testWidgets('publishes a new template from the starter draft', (
    tester,
  ) async {
    final repo = await _openTemplates(tester);
    await tester.tap(find.text('New template'));
    await tester.pumpAndSettle();

    expect(find.text('Ready to publish'), findsOneWidget);
    expect(find.text('• 2 questions (1 required)'), findsOneWidget);
    await _editJson(tester, (json) => json..['title'] = 'Fire door check');
    await tester.tap(find.text('Publish v1'));
    await tester.pumpAndSettle();

    expect(repo.publishCalls, [(templateId: 'new-checklist', baseVersion: 0)]);
    expect(find.text('Published Fire door check v1.'), findsOneWidget);
    expect(find.text('new-checklist · fire_door · latest v1'), findsOneWidget);
  });

  testWidgets('blocks publishing while the draft has problems', (tester) async {
    final repo = await _openTemplates(tester);
    await tester.tap(find.text('New template'));
    await tester.pumpAndSettle();

    await _editJson(
      tester,
      (json) => json
        ..['reinspectionDays'] = {
          'pass': 7,
          'minor': 30,
          'major': 30,
          'critical': 7,
        }
        ..['requiredPhotos'] = ['nope'],
    );
    expect(find.text('2 problems to fix'), findsOneWidget);
    expect(
      find.text(
        '• Re-inspection days: must not grow with severity '
        '(pass ≥ minor ≥ major ≥ critical)',
      ),
      findsOneWidget,
    );
    expect(
      find.text('• Required photo 1: refers to a question that does not exist'),
      findsOneWidget,
    );
    expect(_publish(tester).onPressed, isNull);

    await tester.enterText(find.byKey(const ValueKey('template-json')), '{');
    await tester.pumpAndSettle();
    expect(find.textContaining('Not valid JSON'), findsOneWidget);
    expect(_publish(tester).onPressed, isNull);
    expect(repo.publishCalls, isEmpty);
  });

  testWidgets('edits an existing template as its next version', (tester) async {
    final repo = await _openTemplates(
      tester,
      setUp: (repo) => repo.seed('acme', _extinguisher()),
    );
    await tester.tap(find.text('Edit as v2'));
    await tester.pumpAndSettle();
    expect(find.text('Edit extinguisher-quarterly as v2'), findsOneWidget);

    // Unchanged content is refused by the server and nothing is stored.
    await tester.tap(find.text('Publish v2'));
    await tester.pumpAndSettle();
    expect(find.textContaining('this is identical to v1'), findsOneWidget);
    expect(repo.orgs['acme']!['extinguisher-quarterly'], hasLength(1));

    await _editJson(
      tester,
      (json) => json
        ..['reinspectionDays'] = {
          'pass': 120,
          'minor': 60,
          'major': 30,
          'critical': 7,
        },
    );
    await tester.tap(find.text('Publish v2'));
    await tester.pumpAndSettle();

    final versions = repo.orgs['acme']!['extinguisher-quarterly']!;
    expect(versions, hasLength(2));
    expect(versions.first, _extinguisher(), reason: 'v1 is never changed');
    expect((versions.last['reinspectionDays']! as Map)['pass'], 120);
    expect(find.text('Edit as v3'), findsOneWidget);
  });

  testWidgets('a version published meanwhile is offered for reload', (
    tester,
  ) async {
    final repo = await _openTemplates(
      tester,
      setUp: (repo) => repo.seed('acme', _extinguisher()),
    );
    await tester.tap(find.text('Edit as v2'));
    await tester.pumpAndSettle();
    await _editJson(tester, (json) => json..['title'] = 'Mine');

    // Another admin publishes v2 first.
    repo.seed('acme', {..._extinguisher(), 'version': 2, 'title': 'Theirs'});
    await tester.tap(find.text('Publish v2'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('v2 was published while you were editing'),
      findsOneWidget,
    );

    await tester.tap(find.text('Load v2'));
    await tester.pumpAndSettle();
    expect(find.text('Edit extinguisher-quarterly as v3'), findsOneWidget);
    final text = tester
        .widget<TextField>(find.byKey(const ValueKey('template-json')))
        .controller!
        .text;
    expect(jsonDecode(text), containsPair('title', 'Theirs'));
    expect(jsonDecode(text), containsPair('version', 3));
    expect(find.text('Publish v3'), findsOneWidget);
  });

  testWidgets('shows server-side template problems in words', (tester) async {
    final repo = await _openTemplates(tester);
    await tester.tap(find.text('New template'));
    await tester.pumpAndSettle();
    repo.nextRefusal = const PublishRefused(
      PublishRefusalReason.invalidTemplate,
      'The template has problems.',
      issues: [TemplateIssue('unknown_option', 'rules[0].when.value')],
    );
    await tester.tap(find.text('Publish v1'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining(
        "• Rule 1, condition, value: is not one of the question's options",
      ),
      findsOneWidget,
    );
  });
}
