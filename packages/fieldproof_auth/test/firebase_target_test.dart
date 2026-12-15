import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:flutter_test/flutter_test.dart';

const _staging = {
  'FIELDPROOF_FIREBASE': 'project',
  'FIREBASE_API_KEY': 'AIzaSyExampleExampleExampleExample0000',
  'FIREBASE_APP_ID': '1:123456789012:web:0123456789abcdef',
  'FIREBASE_MESSAGING_SENDER_ID': '123456789012',
  'FIREBASE_PROJECT_ID': 'fieldproof-staging',
  'FIREBASE_STORAGE_BUCKET': 'fieldproof-staging-photos',
  'FIREBASE_AUTH_DOMAIN': 'fieldproof-staging.firebaseapp.com',
};

Map<String, String> _with(String name, String value) =>
    {..._staging}..[name] = value;

void main() {
  test('no defines → emulators with the demo project', () {
    for (final defines in [
      <String, String>{},
      {'FIELDPROOF_FIREBASE': ''},
      {'FIELDPROOF_FIREBASE': 'emulators'},
    ]) {
      final target = FirebaseTarget.fromDefines(defines);
      expect(target.useEmulators, isTrue);
      expect(target.options.projectId, demoProjectId);
    }
  });

  test('a compiled build without defines targets the emulators', () {
    expect(FirebaseTarget.fromEnvironment().useEmulators, isTrue);
  });

  test('project → real options, no emulators', () {
    final target = FirebaseTarget.fromDefines(_staging);
    expect(target.useEmulators, isFalse);
    expect(target.options.projectId, 'fieldproof-staging');
    expect(target.options.appId, '1:123456789012:web:0123456789abcdef');
    expect(target.options.storageBucket, 'fieldproof-staging-photos');
    expect(target.options.authDomain, 'fieldproof-staging.firebaseapp.com');
  });

  test('the auth domain is optional (Android)', () {
    final target = FirebaseTarget.fromDefines(
      _with('FIREBASE_AUTH_DOMAIN', '')
        ..['FIREBASE_APP_ID'] = '1:123456789012:android:0123456789abcdef',
    );
    expect(target.options.authDomain, isNull);
  });

  test('values are trimmed', () {
    final target = FirebaseTarget.fromDefines(
      _with('FIREBASE_PROJECT_ID', ' fieldproof-staging\n'),
    );
    expect(target.options.projectId, 'fieldproof-staging');
  });

  final refused = <String, Map<String, String>>{
    'unknown target': _with('FIELDPROOF_FIREBASE', 'staging'),
    'upper-case target': _with('FIELDPROOF_FIREBASE', 'PROJECT'),
    'missing api key': _with('FIREBASE_API_KEY', ''),
    'missing app id': _with('FIREBASE_APP_ID', ' '),
    'missing sender': _with('FIREBASE_MESSAGING_SENDER_ID', ''),
    'missing project': _with('FIREBASE_PROJECT_ID', ''),
    'missing bucket': _with('FIREBASE_STORAGE_BUCKET', ''),
    'demo project': _with('FIREBASE_PROJECT_ID', 'demo-fieldproof'),
    'invalid project id': _with('FIREBASE_PROJECT_ID', 'Fieldproof_Staging'),
    'malformed app id': _with('FIREBASE_APP_ID', 'fieldproof-console'),
    'app id of another project': _with(
      'FIREBASE_APP_ID',
      '1:999999999999:web:0123456789abcdef',
    ),
    'project values in an emulator build': {
      'FIREBASE_PROJECT_ID': 'fieldproof-staging',
    },
    'project values with target emulators': {
      'FIELDPROOF_FIREBASE': 'emulators',
      'FIREBASE_API_KEY': 'AIza',
    },
  };
  for (final entry in refused.entries) {
    test('refuses ${entry.key}', () {
      expect(
        () => FirebaseTarget.fromDefines(entry.value),
        throwsA(isA<FirebaseConfigError>()),
      );
    });
  }
}
