import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'templates/firebase_template_repository.dart';
import 'templates/template_repository.dart';

/// Emulator ports from `firebase.json`.
const _firestoreEmulatorPort = 8080;
const _functionsEmulatorPort = 5001;

/// Region of every FieldProof function (`setGlobalOptions` in functions).
const _functionsRegion = 'europe-west1';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final auth = await initFirebaseForEmulators();
  final firestore = FirebaseFirestore.instance
    ..useFirestoreEmulator(emulatorHost, _firestoreEmulatorPort);
  final functions = FirebaseFunctions.instanceFor(region: _functionsRegion)
    ..useFunctionsEmulator(emulatorHost, _functionsEmulatorPort);
  runApp(
    ProviderScope(
      overrides: [
        authGatewayProvider.overrideWithValue(FirebaseAuthGateway(auth)),
        templateRepositoryProvider.overrideWithValue(
          FirebaseTemplateRepository(firestore, functions),
        ),
      ],
      child: const FieldProofConsoleApp(),
    ),
  );
}
