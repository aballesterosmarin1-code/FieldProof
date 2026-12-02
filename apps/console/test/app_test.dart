import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:fieldproof_auth/testing.dart';
import 'package:fieldproof_console/app.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

ActiveSession _session(Role role) => ActiveSession(
  uid: 'u1',
  email: 'priya.supervisor@acme-demo.example',
  membership: OrgMembership(orgId: 'acme', role: role),
);

Future<void> _pumpApp(WidgetTester tester, Session initial) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authGatewayProvider.overrideWithValue(
          FakeAuthGateway(initial: initial),
        ),
      ],
      child: const FieldProofConsoleApp(),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('asks signed-out users to sign in', (tester) async {
    await _pumpApp(tester, const SignedOutSession());

    expect(find.text('FieldProof Console'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
  });

  testWidgets('lists one area per console role and marks the user\'s own', (
    tester,
  ) async {
    await _pumpApp(tester, _session(Role.supervisor));

    expect(find.text('Signed in to acme as Supervisor'), findsOneWidget);
    for (final role in Role.values.where((r) => r.usesConsole)) {
      expect(find.text(role.label), findsOneWidget);
    }
    expect(find.text(Role.technician.label), findsNothing);
    final own = tester.widget<ListTile>(
      find.ancestor(
        of: find.text(Role.supervisor.label),
        matching: find.byType(ListTile),
      ),
    );
    expect(own.selected, isTrue);
    expect(find.text('Your role'), findsOneWidget);
  });

  testWidgets('tells technicians the console has no area for them', (
    tester,
  ) async {
    await _pumpApp(tester, _session(Role.technician));

    expect(find.textContaining('work in the FieldProof mobile app'), findsOne);
    expect(find.text('Your role'), findsNothing);
  });
}
