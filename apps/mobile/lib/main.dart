import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'inspections/firebase_inspection_repository.dart';
import 'inspections/inspection_repository.dart';

/// Firestore emulator port from `firebase.json`.
const _firestoreEmulatorPort = 8080;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final auth = await initFirebaseForEmulators();
  // Offline persistence is on by default on Android and iOS; the cache keeps
  // assignments, assets, templates and pending events across restarts.
  final firestore = FirebaseFirestore.instance
    ..useFirestoreEmulator(emulatorHost, _firestoreEmulatorPort);
  runApp(
    ProviderScope(
      overrides: [
        authGatewayProvider.overrideWithValue(FirebaseAuthGateway(auth)),
        inspectionRepositoryProvider.overrideWithValue(
          FirebaseInspectionRepository(firestore),
        ),
      ],
      child: const FieldProofMobileApp(),
    ),
  );
}
