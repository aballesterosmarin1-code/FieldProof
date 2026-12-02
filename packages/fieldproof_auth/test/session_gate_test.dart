import 'dart:async';

import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:fieldproof_auth/testing.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _admin = 'ana.admin@acme-demo.example';
const _newcomer = 'new.hire@acme-demo.example';

FakeAuthGateway _gateway() => FakeAuthGateway(
  accounts: {
    _admin: FakeAccount(
      password: 'fieldproof-demo',
      claims: {'org_id': 'acme', 'role': 'admin'},
    ),
    _newcomer: FakeAccount(password: 'fieldproof-demo'),
  },
);

Future<void> _pumpGate(WidgetTester tester, FakeAuthGateway gateway) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [authGatewayProvider.overrideWithValue(gateway)],
      child: MaterialApp(
        home: SessionGate(
          title: 'FieldProof',
          builder: (context, session) => Scaffold(
            appBar: AppBar(
              title: const Text('Home'),
              actions: [SessionMenuButton(session: session)],
            ),
            body: Text('${session.role.label} in ${session.orgId}'),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _signIn(WidgetTester tester, String email, String password) async {
  await tester.enterText(find.widgetWithText(TextFormField, 'Email'), email);
  await tester.enterText(
    find.widgetWithText(TextFormField, 'Password'),
    password,
  );
  await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('signed-out users see the sign-in form', (tester) async {
    await _pumpGate(tester, _gateway());

    expect(find.text('Sign in'), findsWidgets);
    expect(find.text('Home'), findsNothing);
  });

  testWidgets('signing in with role claims opens the app', (tester) async {
    await _pumpGate(tester, _gateway());
    await _signIn(tester, _admin, 'fieldproof-demo');

    expect(find.text('Admin in acme'), findsOneWidget);
  });

  testWidgets('a wrong password shows one generic message', (tester) async {
    final gateway = _gateway();
    await _pumpGate(tester, gateway);

    await _signIn(tester, _admin, 'nope');
    expect(find.text('Email or password is incorrect.'), findsOneWidget);

    await _signIn(tester, 'nobody@acme-demo.example', 'nope');
    expect(find.text('Email or password is incorrect.'), findsOneWidget);
    expect(gateway.session, isA<SignedOutSession>());
  });

  testWidgets('the form validates before calling the gateway', (tester) async {
    final gateway = _gateway()
      ..nextFailure = const AuthFailure(AuthFailureReason.unknown);
    await _pumpGate(tester, gateway);

    await _signIn(tester, 'not-an-email', '');

    expect(find.text('Enter your email address.'), findsOneWidget);
    expect(find.text('Enter your password.'), findsOneWidget);
    expect(gateway.nextFailure, isNotNull, reason: 'gateway not called');
  });

  testWidgets('the button is disabled while signing in', (tester) async {
    final gateway = _gateway()..signInGate = Completer<void>();
    await _pumpGate(tester, gateway);

    await tester.enterText(find.widgetWithText(TextFormField, 'Email'), _admin);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Password'),
      'fieldproof-demo',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pump();

    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Signing in…'),
    );
    expect(button.onPressed, isNull);

    gateway.signInGate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Admin in acme'), findsOneWidget);
  });

  testWidgets('throttling and network errors get their own messages', (
    tester,
  ) async {
    final gateway = _gateway();
    await _pumpGate(tester, gateway);

    gateway.nextFailure = const AuthFailure(AuthFailureReason.tooManyRequests);
    await _signIn(tester, _admin, 'fieldproof-demo');
    expect(
      find.text('Too many attempts. Wait a moment and try again.'),
      findsOneWidget,
    );

    gateway.nextFailure = const AuthFailure(AuthFailureReason.network);
    await _signIn(tester, _admin, 'fieldproof-demo');
    expect(
      find.text('Cannot reach the sign-in service. Check your connection.'),
      findsOneWidget,
    );
  });

  testWidgets('a user without claims waits until a role is assigned', (
    tester,
  ) async {
    final gateway = _gateway();
    await _pumpGate(tester, gateway);
    await _signIn(tester, _newcomer, 'fieldproof-demo');

    expect(find.text('Waiting for access'), findsOneWidget);
    expect(find.text('Home'), findsNothing);

    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    expect(find.text('Still no role assigned.'), findsOneWidget);

    // An admin assigns a role; the next token refresh picks it up.
    gateway.accounts[_newcomer]!.claims = {
      'org_id': 'acme',
      'role': 'technician',
    };
    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    expect(find.text('Technician in acme'), findsOneWidget);
  });

  testWidgets('an unknown role claim is treated as no role', (tester) async {
    final gateway = _gateway();
    gateway.accounts[_newcomer]!.claims = {'org_id': 'acme', 'role': 'owner'};
    await _pumpGate(tester, gateway);
    await _signIn(tester, _newcomer, 'fieldproof-demo');

    expect(find.text('Waiting for access'), findsOneWidget);
  });

  testWidgets('signing out returns to the sign-in form', (tester) async {
    await _pumpGate(tester, _gateway());
    await _signIn(tester, _admin, 'fieldproof-demo');

    await tester.tap(find.byTooltip('Account'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Admin · acme'), findsOneWidget);
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    expect(find.text('Home'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
  });

  testWidgets('a session error falls back to sign-in with a notice', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authGatewayProvider.overrideWithValue(_gateway()),
          sessionProvider.overrideWithValue(
            AsyncValue<Session>.error(StateError('boom'), StackTrace.empty),
          ),
        ],
        child: MaterialApp(
          home: SessionGate(
            title: 'FieldProof',
            builder: (context, session) => const Text('Home'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Your session could not be checked. Sign in again.'),
      findsOneWidget,
    );
  });

  test('Firebase error codes map to UI reasons', () {
    expect(
      failureReasonForCode('invalid-credential'),
      AuthFailureReason.invalidCredentials,
    );
    expect(
      failureReasonForCode('user-not-found'),
      AuthFailureReason.invalidCredentials,
    );
    expect(
      failureReasonForCode('wrong-password'),
      AuthFailureReason.invalidCredentials,
    );
    expect(
      failureReasonForCode('user-disabled'),
      AuthFailureReason.userDisabled,
    );
    expect(
      failureReasonForCode('too-many-requests'),
      AuthFailureReason.tooManyRequests,
    );
    expect(
      failureReasonForCode('network-request-failed'),
      AuthFailureReason.network,
    );
    expect(failureReasonForCode('internal-error'), AuthFailureReason.unknown);
  });
}
