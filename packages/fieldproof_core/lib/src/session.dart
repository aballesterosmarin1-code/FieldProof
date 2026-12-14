import 'role.dart';

/// Pattern for org IDs: lowercase Firestore document IDs of 3–40 characters.
/// Kept identical to `ORG_ID_PATTERN` in `functions/src/claims/roles.ts`.
final RegExp orgIdPattern = RegExp(r'^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$');

/// Pattern for client IDs (a site's `clientId`, a client viewer's
/// `client_id` claim): lowercase slugs of 3–64 characters. Kept identical to
/// `CLIENT_ID_PATTERN` in `functions/src/claims/roles.ts`.
final RegExp clientIdPattern = RegExp(r'^[a-z0-9][a-z0-9-]{1,62}[a-z0-9]$');

/// A user's place in one organization, read from the `org_id` and `role`
/// custom claims of their ID token.
///
/// Claims are issued by the `setUserRole` Cloud Function. Apps only use them
/// to decide what to show; security rules enforce access on the server.
final class OrgMembership {
  const OrgMembership({required this.orgId, required this.role, this.clientId});

  final String orgId;
  final Role role;

  /// The client whose approved reports a client viewer reads (`client_id`
  /// claim). Always null for other roles, and for a client viewer whose
  /// claim is missing or malformed, who then sees no report.
  final String? clientId;

  /// Reads the membership from decoded token claims.
  ///
  /// Returns `null` unless both claims are present and valid, so a partial,
  /// malformed or unknown claim set never shows anything role-specific.
  static OrgMembership? fromClaims(Map<String, Object?> claims) {
    final orgId = claims['org_id'];
    final role = claims['role'];
    if (orgId is! String || !orgIdPattern.hasMatch(orgId) || role is! String) {
      return null;
    }
    try {
      final parsed = Role.fromWire(role);
      final clientId = claims['client_id'];
      return OrgMembership(
        orgId: orgId,
        role: parsed,
        clientId:
            parsed == Role.clientViewer &&
                clientId is String &&
                clientIdPattern.hasMatch(clientId)
            ? clientId
            : null,
      );
    } on FormatException {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is OrgMembership &&
      other.orgId == orgId &&
      other.role == role &&
      other.clientId == clientId;

  @override
  int get hashCode => Object.hash(orgId, role, clientId);

  @override
  String toString() =>
      'OrgMembership($orgId, ${role.wireName}'
      '${clientId == null ? '' : ', $clientId'})';
}

/// Who is using the app right now, as far as the client knows.
sealed class Session {
  const Session();

  /// Builds the session for a signed-in user from their ID token claims.
  factory Session.signedIn({
    required String uid,
    required String? email,
    required Map<String, Object?> claims,
  }) {
    final membership = OrgMembership.fromClaims(claims);
    return membership == null
        ? PendingRoleSession(uid: uid, email: email)
        : ActiveSession(uid: uid, email: email, membership: membership);
  }
}

/// Nobody is signed in.
final class SignedOutSession extends Session {
  const SignedOutSession();

  @override
  bool operator ==(Object other) => other is SignedOutSession;

  @override
  int get hashCode => (SignedOutSession).hashCode;
}

/// Signed in, but without a valid org and role yet: an admin still has to
/// assign one, or the token predates the assignment and must be refreshed.
final class PendingRoleSession extends Session {
  const PendingRoleSession({required this.uid, required this.email});

  final String uid;
  final String? email;

  @override
  bool operator ==(Object other) =>
      other is PendingRoleSession && other.uid == uid && other.email == email;

  @override
  int get hashCode => Object.hash(uid, email);
}

/// Signed in with an org and a role.
final class ActiveSession extends Session {
  const ActiveSession({
    required this.uid,
    required this.email,
    required this.membership,
  });

  final String uid;
  final String? email;
  final OrgMembership membership;

  Role get role => membership.role;
  String get orgId => membership.orgId;

  /// The client viewer's client, null for every other role.
  String? get clientId => membership.clientId;

  @override
  bool operator ==(Object other) =>
      other is ActiveSession &&
      other.uid == uid &&
      other.email == email &&
      other.membership == membership;

  @override
  int get hashCode => Object.hash(uid, email, membership);
}
