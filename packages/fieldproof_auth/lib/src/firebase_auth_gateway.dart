import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'auth_gateway.dart';

/// [AuthGateway] backed by Firebase Authentication.
final class FirebaseAuthGateway implements AuthGateway {
  FirebaseAuthGateway(this._auth);

  final FirebaseAuth _auth;

  /// `idTokenChanges` (not `authStateChanges`) so a forced token refresh
  /// after a role change emits a new session.
  @override
  Stream<Session> sessions() => _auth.idTokenChanges().asyncMap(_sessionFor);

  Future<Session> _sessionFor(User? user) async {
    if (user == null) return const SignedOutSession();
    final token = await user.getIdTokenResult();
    return Session.signedIn(
      uid: user.uid,
      email: user.email,
      claims: token.claims ?? const {},
    );
  }

  @override
  Future<void> signIn({required String email, required String password}) async {
    try {
      await _auth.signInWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
    } on FirebaseAuthException catch (error) {
      throw AuthFailure(failureReasonForCode(error.code));
    }
  }

  @override
  Future<void> signOut() => _auth.signOut();

  @override
  Future<void> refreshClaims() async {
    await _auth.currentUser?.getIdToken(true);
  }
}

/// Maps Firebase Auth error codes to the reasons the UI distinguishes.
AuthFailureReason failureReasonForCode(String code) => switch (code) {
  'invalid-credential' ||
  'invalid-email' ||
  'user-not-found' ||
  'wrong-password' ||
  'INVALID_LOGIN_CREDENTIALS' => AuthFailureReason.invalidCredentials,
  'user-disabled' => AuthFailureReason.userDisabled,
  'too-many-requests' => AuthFailureReason.tooManyRequests,
  'network-request-failed' => AuthFailureReason.network,
  _ => AuthFailureReason.unknown,
};
