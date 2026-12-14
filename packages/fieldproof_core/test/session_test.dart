import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:test/test.dart';

void main() {
  group('OrgMembership.fromClaims', () {
    test('reads org and role claims', () {
      expect(
        OrgMembership.fromClaims({
          'org_id': 'acme',
          'role': 'client_viewer',
          'iat': 1,
        }),
        const OrgMembership(orgId: 'acme', role: Role.clientViewer),
      );
    });

    test('reads a client viewer\'s client and ignores it for other roles', () {
      expect(
        OrgMembership.fromClaims({
          'org_id': 'acme',
          'role': 'client_viewer',
          'client_id': 'harbor-properties',
        })?.clientId,
        'harbor-properties',
      );
      for (final bad in ['', 'Harbor Properties', 'a/b', 7, null]) {
        expect(
          OrgMembership.fromClaims({
            'org_id': 'acme',
            'role': 'client_viewer',
            'client_id': bad,
          }),
          const OrgMembership(orgId: 'acme', role: Role.clientViewer),
          reason: '$bad',
        );
      }
      expect(
        OrgMembership.fromClaims({
          'org_id': 'acme',
          'role': 'supervisor',
          'client_id': 'harbor-properties',
        })?.clientId,
        isNull,
      );
    });

    final invalid = <String, Map<String, Object?>>{
      'no claims': {},
      'role only': {'role': 'admin'},
      'org only': {'org_id': 'acme'},
      'unknown role': {'org_id': 'acme', 'role': 'owner'},
      'role in other case': {'org_id': 'acme', 'role': 'Admin'},
      'Dart name instead of wire name': {
        'org_id': 'acme',
        'role': 'clientViewer',
      },
      'org with a slash': {'org_id': 'acme/x', 'role': 'admin'},
      'upper-case org': {'org_id': 'ACME', 'role': 'admin'},
      'org not a string': {'org_id': 7, 'role': 'admin'},
      'role not a string': {'org_id': 'acme', 'role': true},
    };
    invalid.forEach((name, claims) {
      test('ignores $name', () {
        expect(OrgMembership.fromClaims(claims), isNull);
      });
    });
  });

  group('Session.signedIn', () {
    test('is active with valid claims', () {
      final session = Session.signedIn(
        uid: 'u1',
        email: 'ana.admin@acme-demo.example',
        claims: {'org_id': 'acme', 'role': 'admin'},
      );
      expect(session, isA<ActiveSession>());
      session as ActiveSession;
      expect(session.role, Role.admin);
      expect(session.orgId, 'acme');
    });

    test('waits for a role without valid claims', () {
      expect(
        Session.signedIn(uid: 'u1', email: null, claims: {'role': 'admin'}),
        const PendingRoleSession(uid: 'u1', email: null),
      );
    });
  });

  test('org ID pattern matches the functions pattern boundaries', () {
    expect(orgIdPattern.hasMatch('abc'), isTrue);
    expect(orgIdPattern.hasMatch('ab'), isFalse);
    expect(orgIdPattern.hasMatch('a' * 40), isTrue);
    expect(orgIdPattern.hasMatch('a' * 41), isFalse);
    expect(orgIdPattern.hasMatch('-acme'), isFalse);
    expect(orgIdPattern.hasMatch('acme-'), isFalse);
  });
}
