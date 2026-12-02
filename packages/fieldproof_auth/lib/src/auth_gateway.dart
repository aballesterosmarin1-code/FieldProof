import 'package:fieldproof_core/fieldproof_core.dart';

/// Why a sign-in attempt failed, in terms the UI can explain.
enum AuthFailureReason {
  /// Wrong email or password. Deliberately not split into "unknown email" and
  /// "wrong password", so the form never reveals which accounts exist.
  invalidCredentials,

  /// The account was disabled by an administrator.
  userDisabled,

  /// Too many attempts; Firebase Auth throttles the account or device.
  tooManyRequests,

  /// No connection to Firebase Auth (or the emulator is not running).
  network,

  /// Anything else; details go to the debug log, not the screen.
  unknown,
}

/// A sign-in or session error the UI can show.
final class AuthFailure implements Exception {
  const AuthFailure(this.reason);

  final AuthFailureReason reason;

  /// Message for the sign-in form.
  String get message => switch (reason) {
    AuthFailureReason.invalidCredentials => 'Email or password is incorrect.',
    AuthFailureReason.userDisabled =>
      'This account is disabled. Contact your admin.',
    AuthFailureReason.tooManyRequests =>
      'Too many attempts. Wait a moment and try again.',
    AuthFailureReason.network =>
      'Cannot reach the sign-in service. Check your connection.',
    AuthFailureReason.unknown => 'Sign-in failed. Try again.',
  };

  @override
  String toString() => 'AuthFailure(${reason.name})';
}

/// Authentication as the apps need it. Firebase Auth implements it in the
/// apps; widget tests use a fake.
abstract interface class AuthGateway {
  /// The current session, emitted again whenever the user or the claims in
  /// their ID token change.
  Stream<Session> sessions();

  /// Signs in with email and password. Throws [AuthFailure].
  Future<void> signIn({required String email, required String password});

  /// Signs out on this device.
  Future<void> signOut();

  /// Forces a new ID token so role changes made by an admin apply now
  /// instead of at the next hourly token refresh.
  Future<void> refreshClaims();
}
