/// In-memory [AuthGateway] for widget tests of the FieldProof apps.
library;

import 'dart:async';

import 'package:fieldproof_core/fieldproof_core.dart';

import 'src/auth_gateway.dart';

/// A fake account: password and custom claims.
final class FakeAccount {
  FakeAccount({required this.password, Map<String, Object?>? claims})
    : claims = claims ?? {};

  final String password;

  /// Claims as an admin would set them; apply with [FakeAuthGateway.refreshClaims].
  Map<String, Object?> claims;
}

/// Behaves like Firebase Auth for the parts the apps use: claims are copied
/// into the "token" at sign-in and only change after [refreshClaims].
final class FakeAuthGateway implements AuthGateway {
  FakeAuthGateway({Map<String, FakeAccount>? accounts, Session? initial})
    : accounts = accounts ?? {},
      _session = initial ?? const SignedOutSession();

  /// Accounts by email.
  final Map<String, FakeAccount> accounts;

  /// When set, the next [signIn] throws it.
  AuthFailure? nextFailure;

  /// Completes sign-in; leave null to finish immediately.
  Completer<void>? signInGate;

  final _controller = StreamController<Session>.broadcast();
  Session _session;
  String? _email;

  Session get session => _session;

  void _emit(Session session) {
    _session = session;
    _controller.add(session);
  }

  @override
  Stream<Session> sessions() async* {
    yield _session;
    yield* _controller.stream;
  }

  @override
  Future<void> signIn({required String email, required String password}) async {
    await signInGate?.future;
    final failure = nextFailure;
    if (failure != null) {
      nextFailure = null;
      throw failure;
    }
    final account = accounts[email.trim()];
    if (account == null || account.password != password) {
      throw const AuthFailure(AuthFailureReason.invalidCredentials);
    }
    _email = email.trim();
    _emit(_sessionFor(_email!, account));
  }

  @override
  Future<void> signOut() async {
    _email = null;
    _emit(const SignedOutSession());
  }

  @override
  Future<void> refreshClaims() async {
    final email = _email;
    if (email == null) return;
    _emit(_sessionFor(email, accounts[email]!));
  }

  Session _sessionFor(String email, FakeAccount account) => Session.signedIn(
    uid: 'uid-$email',
    email: email,
    claims: Map.of(account.claims),
  );
}
