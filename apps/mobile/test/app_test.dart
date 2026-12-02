import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:fieldproof_auth/testing.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:fieldproof_mobile/app.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

ActiveSession _session(Role role) => ActiveSession(
  uid: 'u1',
  email: 'luis.technician@acme-demo.example',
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
      child: const FieldProofMobileApp(),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('asks signed-out users to sign in', (tester) async {
    await _pumpApp(tester, const SignedOutSession());

    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
    expect(find.text('My assignments'), findsNothing);
  });

  testWidgets('shows the assignments screen to technicians', (tester) async {
    await _pumpApp(tester, _session(Role.technician));

    expect(find.text('FieldProof'), findsOneWidget);
    expect(find.text('My assignments'), findsOneWidget);
    expect(find.textContaining('assigned to you as a technician'), findsOne);
  });

  testWidgets('points console roles to the console', (tester) async {
    await _pumpApp(tester, _session(Role.supervisor));

    expect(find.textContaining('use the FieldProof console'), findsOneWidget);
  });

  testWidgets('uses padded tap targets for gloved use', (tester) async {
    await _pumpApp(tester, const SignedOutSession());

    final context = tester.element(find.byType(Scaffold));
    expect(
      Theme.of(context).materialTapTargetSize,
      MaterialTapTargetSize.padded,
    );
  });
}
