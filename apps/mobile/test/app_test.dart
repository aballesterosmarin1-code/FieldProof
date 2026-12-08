import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:fieldproof_auth/testing.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:fieldproof_mobile/app.dart';
import 'package:fieldproof_mobile/inspections/inspection_repository.dart';
import 'package:fieldproof_mobile/sync/sync_queue.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_inspection_repository.dart';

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
        inspectionRepositoryProvider.overrideWithValue(
          FakeInspectionRepository(),
        ),
        syncQueueStoreProvider.overrideWithValue(MemorySyncQueueStore()),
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
    expect(find.textContaining('No inspections are assigned'), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
  });

  testWidgets('technicians switch to scanning from the navigation bar', (
    tester,
  ) async {
    await _pumpApp(tester, _session(Role.technician));

    await tester.tap(find.text('Scan asset'));
    await tester.pumpAndSettle();
    expect(find.text('Find asset'), findsOneWidget);
    expect(find.textContaining('No inspections are assigned'), findsNothing);
  });

  for (final role in Role.values.where((r) => r.usesConsole)) {
    testWidgets('points ${role.label} to the console, with no navigation', (
      tester,
    ) async {
      await _pumpApp(tester, _session(role));

      expect(find.textContaining('use the FieldProof console'), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.text('Scan asset'), findsNothing);
    });
  }

  testWidgets('uses padded tap targets for gloved use', (tester) async {
    await _pumpApp(tester, const SignedOutSession());

    final context = tester.element(find.byType(Scaffold));
    expect(
      Theme.of(context).materialTapTargetSize,
      MaterialTapTargetSize.padded,
    );
  });
}
