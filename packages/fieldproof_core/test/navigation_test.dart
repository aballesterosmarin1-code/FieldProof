import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:test/test.dart';

void main() {
  group('ConsoleArea.visibleTo', () {
    test('admins see every area', () {
      expect(ConsoleArea.visibleTo(Role.admin), ConsoleArea.values);
    });

    test('supervisors see assignments, reports and sites, not admin areas', () {
      expect(ConsoleArea.visibleTo(Role.supervisor), [
        ConsoleArea.assignments,
        ConsoleArea.reports,
        ConsoleArea.sites,
      ]);
    });

    test('client viewers only see reports', () {
      expect(ConsoleArea.visibleTo(Role.clientViewer), [ConsoleArea.reports]);
    });

    test('technicians have no console area', () {
      expect(ConsoleArea.visibleTo(Role.technician), isEmpty);
    });

    test('every console role has at least one area', () {
      for (final role in Role.values.where((r) => r.usesConsole)) {
        expect(ConsoleArea.visibleTo(role), isNotEmpty, reason: role.name);
      }
    });

    test('paths are unique URL segments', () {
      final paths = ConsoleArea.values.map((a) => a.path).toList();
      expect(paths.toSet(), hasLength(paths.length));
      for (final path in paths) {
        expect(path, matches(RegExp(r'^[a-z][a-z-]*$')));
      }
    });

    test('client viewers never see site and asset data, as in the rules', () {
      expect(ConsoleArea.sites.allows(Role.clientViewer), isFalse);
    });
  });

  group('MobileArea.visibleTo', () {
    test('technicians get assignments and scanning', () {
      expect(MobileArea.visibleTo(Role.technician), [
        MobileArea.assignments,
        MobileArea.scan,
      ]);
    });

    test('console roles get nothing in the mobile app', () {
      for (final role in Role.values.where((r) => r.usesConsole)) {
        expect(MobileArea.visibleTo(role), isEmpty, reason: role.name);
      }
    });
  });
}
