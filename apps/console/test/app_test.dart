import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:fieldproof_auth/testing.dart';
import 'package:fieldproof_console/app.dart';
import 'package:fieldproof_console/client/client_report_repository.dart';
import 'package:fieldproof_console/conflicts/conflict_repository.dart';
import 'package:fieldproof_console/photos/photo_repository.dart';
import 'package:fieldproof_console/review/review_repository.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_client_report_repository.dart';
import 'support/fake_conflict_repository.dart';
import 'support/fake_review_repository.dart';
import 'support/fake_photo_repository.dart';

ActiveSession _session(Role role) => ActiveSession(
  uid: 'u1',
  email: 'priya.supervisor@acme-demo.example',
  membership: OrgMembership(orgId: 'acme', role: role),
);

Future<void> _pumpApp(WidgetTester tester, FakeAuthGateway gateway) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authGatewayProvider.overrideWithValue(gateway),
        photoRepositoryProvider.overrideWithValue(FakePhotoRepository()),
        reviewRepositoryProvider.overrideWithValue(FakeReviewRepository()),
        conflictRepositoryProvider.overrideWithValue(FakeConflictRepository()),
        clientReportRepositoryProvider.overrideWithValue(
          FakeClientReportRepository(),
        ),
      ],
      child: const FieldProofConsoleApp(),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpAs(WidgetTester tester, Session initial) =>
    _pumpApp(tester, FakeAuthGateway(initial: initial));

List<String> _railLabels(WidgetTester tester) {
  final rail = find.byType(NavigationRail);
  if (rail.evaluate().isEmpty) return const [];
  return tester
      .widget<NavigationRail>(rail)
      .destinations
      .map((d) => (d.label as Text).data!)
      .toList();
}

void main() {
  testWidgets('asks signed-out users to sign in', (tester) async {
    await _pumpAs(tester, const SignedOutSession());

    expect(find.text('FieldProof Console'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
  });

  testWidgets('admins get every console area', (tester) async {
    await _pumpAs(tester, _session(Role.admin));

    expect(_railLabels(tester), [
      for (final area in ConsoleArea.values) area.label,
    ]);
  });

  testWidgets('supervisors get no template or user management', (tester) async {
    await _pumpAs(tester, _session(Role.supervisor));

    expect(_railLabels(tester), ['Assignments', 'Reports', 'Sites and assets']);
    expect(find.text('Checklist templates'), findsNothing);
    expect(find.text('Users and roles'), findsNothing);
    expect(find.text('Signed in to acme as Supervisor'), findsOneWidget);
  });

  testWidgets('selecting a destination opens that area', (tester) async {
    await _pumpAs(tester, _session(Role.admin));

    expect(find.text(ConsoleArea.assignments.description), findsOneWidget);
    await tester.tap(find.text('Users and roles'));
    await tester.pumpAndSettle();
    expect(find.text(ConsoleArea.users.description), findsOneWidget);
    expect(find.text(ConsoleArea.assignments.description), findsNothing);
  });

  testWidgets('client viewers only see reports, without a rail', (
    tester,
  ) async {
    await _pumpAs(tester, _session(Role.clientViewer));

    expect(find.byType(NavigationRail), findsNothing);
    expect(find.text('Approved reports'), findsOneWidget);
    expect(find.text('Sites and assets'), findsNothing);
    expect(find.text('Assignments'), findsNothing);
  });

  testWidgets('tells technicians the console has no area for them', (
    tester,
  ) async {
    await _pumpAs(tester, _session(Role.technician));

    expect(find.text('No console area for your role'), findsOneWidget);
    expect(find.textContaining('work in the FieldProof mobile app'), findsOne);
    expect(find.byType(NavigationRail), findsNothing);
  });

  testWidgets('a demoted admin loses admin areas after the token refreshes', (
    tester,
  ) async {
    const email = 'ana.admin@acme-demo.example';
    final account = FakeAccount(
      password: 'pw',
      claims: {'org_id': 'acme', 'role': 'admin'},
    );
    final gateway = FakeAuthGateway(accounts: {email: account});
    await _pumpApp(tester, gateway);
    await gateway.signIn(email: email, password: 'pw');
    await tester.pumpAndSettle();

    await tester.tap(find.text('Users and roles'));
    await tester.pumpAndSettle();
    expect(find.text(ConsoleArea.users.description), findsOneWidget);

    account.claims = {'org_id': 'acme', 'role': 'supervisor'};
    await gateway.refreshClaims();
    await tester.pumpAndSettle();

    expect(_railLabels(tester), ['Assignments', 'Reports', 'Sites and assets']);
    expect(find.text(ConsoleArea.users.description), findsNothing);
    expect(find.text(ConsoleArea.assignments.description), findsOneWidget);
  });
}
