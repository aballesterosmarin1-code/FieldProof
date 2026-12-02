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

/// Options for the demo project. Real project options are added with the
/// staging milestone; until then every build talks to the emulators.
const demoFirebaseOptions = FirebaseOptions(
  apiKey: 'demo-api-key',
  appId: '1:000000000000:web:0000000000000000000000',
  messagingSenderId: '000000000000',
  projectId: demoProjectId,
);

/// Initializes Firebase and points Auth at the emulator.
Future<FirebaseAuth> initFirebaseForEmulators() async {
  await Firebase.initializeApp(options: demoFirebaseOptions);
  final auth = FirebaseAuth.instance;
  await auth.useAuthEmulator(emulatorHost, authEmulatorPort);
  return auth;
}
