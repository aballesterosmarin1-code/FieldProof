import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

/// Project ID of the Local Emulator Suite. `demo-` projects never reach real
/// Firebase resources, so the placeholder keys below are safe to ship.
const demoProjectId = 'demo-fieldproof';

/// Host of the Emulator Suite, set with
/// `--dart-define=FIREBASE_EMULATOR_HOST=10.0.2.2` on an Android emulator.
const emulatorHost = String.fromEnvironment(
  'FIREBASE_EMULATOR_HOST',
  defaultValue: '127.0.0.1',
);

/// Port of the Auth emulator (see `firebase.json`).
const authEmulatorPort = 9099;

/// Options for the demo project used with the emulators.
const demoFirebaseOptions = FirebaseOptions(
  apiKey: 'demo-api-key',
  appId: '1:000000000000:web:0000000000000000000000',
  messagingSenderId: '000000000000',
  projectId: demoProjectId,
);

/// Names of the compile-time settings a build reads (`--dart-define` or
/// `--dart-define-from-file`, see docs/release/publishing.md).
abstract final class FirebaseDefines {
  /// `emulators` (default) or `project`.
  static const target = 'FIELDPROOF_FIREBASE';
  static const apiKey = 'FIREBASE_API_KEY';
  static const appId = 'FIREBASE_APP_ID';
  static const messagingSenderId = 'FIREBASE_MESSAGING_SENDER_ID';
  static const projectId = 'FIREBASE_PROJECT_ID';
  static const storageBucket = 'FIREBASE_STORAGE_BUCKET';
  static const authDomain = 'FIREBASE_AUTH_DOMAIN';

  static const all = [
    target,
    apiKey,
    appId,
    messagingSenderId,
    projectId,
    storageBucket,
    authDomain,
  ];
}

/// Thrown when a build's Firebase settings are missing or inconsistent. The
/// app refuses to start rather than talk to the wrong backend.
final class FirebaseConfigError implements Exception {
  FirebaseConfigError(this.message);

  final String message;

  @override
  String toString() => 'FirebaseConfigError: $message';
}

/// Where a build sends its requests: the local Emulator Suite or a real
/// Firebase project (staging).
final class FirebaseTarget {
  const FirebaseTarget._(this.options, {required this.useEmulators});

  /// The Emulator Suite with the `demo-fieldproof` project.
  static const emulators = FirebaseTarget._(
    demoFirebaseOptions,
    useEmulators: true,
  );

  final FirebaseOptions options;
  final bool useEmulators;

  /// Reads the target from the build's defines. Unknown target names, a
  /// missing value, a `demo-` project for a real target or real-project
  /// values in an emulator build are refused.
  static FirebaseTarget fromDefines(Map<String, String> defines) {
    String value(String name) => (defines[name] ?? '').trim();

    final target = value(FirebaseDefines.target);
    if (target.isEmpty || target == 'emulators') {
      final stray = FirebaseDefines.all
          .where((n) => n != FirebaseDefines.target && value(n).isNotEmpty)
          .toList();
      if (stray.isNotEmpty) {
        throw FirebaseConfigError(
          'Project settings ${stray.join(', ')} given for an emulator build; '
          'set ${FirebaseDefines.target}=project to use them.',
        );
      }
      return emulators;
    }
    if (target != 'project') {
      throw FirebaseConfigError(
        '${FirebaseDefines.target} must be "emulators" or "project", '
        'not "$target".',
      );
    }

    final missing = [
      FirebaseDefines.apiKey,
      FirebaseDefines.appId,
      FirebaseDefines.messagingSenderId,
      FirebaseDefines.projectId,
      FirebaseDefines.storageBucket,
    ].where((n) => value(n).isEmpty).toList();
    if (missing.isNotEmpty) {
      throw FirebaseConfigError('Missing ${missing.join(', ')}.');
    }

    final projectId = value(FirebaseDefines.projectId);
    if (!RegExp(r'^[a-z][a-z0-9-]{4,28}[a-z0-9]$').hasMatch(projectId)) {
      throw FirebaseConfigError('"$projectId" is not a project ID.');
    }
    if (projectId.startsWith('demo-')) {
      throw FirebaseConfigError(
        'demo- projects only exist in the emulators; build without '
        '${FirebaseDefines.target}=project.',
      );
    }
    final appId = value(FirebaseDefines.appId);
    if (!RegExp(r'^1:\d+:(web|android|ios):[0-9a-f]+$').hasMatch(appId)) {
      throw FirebaseConfigError('"$appId" is not a Firebase app ID.');
    }
    final sender = value(FirebaseDefines.messagingSenderId);
    if (!appId.startsWith('1:$sender:')) {
      throw FirebaseConfigError(
        'The app ID belongs to project number '
        '${appId.split(':')[1]}, not $sender.',
      );
    }
    final authDomain = value(FirebaseDefines.authDomain);
    return FirebaseTarget._(
      FirebaseOptions(
        apiKey: value(FirebaseDefines.apiKey),
        appId: appId,
        messagingSenderId: sender,
        projectId: projectId,
        storageBucket: value(FirebaseDefines.storageBucket),
        authDomain: authDomain.isEmpty ? null : authDomain,
      ),
      useEmulators: false,
    );
  }

  /// The target this build was compiled for.
  static FirebaseTarget fromEnvironment() => fromDefines(const {
    FirebaseDefines.target: String.fromEnvironment(FirebaseDefines.target),
    FirebaseDefines.apiKey: String.fromEnvironment(FirebaseDefines.apiKey),
    FirebaseDefines.appId: String.fromEnvironment(FirebaseDefines.appId),
    FirebaseDefines.messagingSenderId: String.fromEnvironment(
      FirebaseDefines.messagingSenderId,
    ),
    FirebaseDefines.projectId: String.fromEnvironment(
      FirebaseDefines.projectId,
    ),
    FirebaseDefines.storageBucket: String.fromEnvironment(
      FirebaseDefines.storageBucket,
    ),
    FirebaseDefines.authDomain: String.fromEnvironment(
      FirebaseDefines.authDomain,
    ),
  });
}

/// Initializes Firebase for [target] and, for emulator builds, points Auth at
/// the Auth emulator. Callers connect Firestore, Functions and Storage to
/// their emulators when `target.useEmulators` is true.
Future<FirebaseAuth> initFirebase(FirebaseTarget target) async {
  await Firebase.initializeApp(options: target.options);
  final auth = FirebaseAuth.instance;
  if (target.useEmulators) {
    await auth.useAuthEmulator(emulatorHost, authEmulatorPort);
  }
  return auth;
}

/// Initializes Firebase and points Auth at the emulator.
Future<FirebaseAuth> initFirebaseForEmulators() =>
    initFirebase(FirebaseTarget.emulators);
