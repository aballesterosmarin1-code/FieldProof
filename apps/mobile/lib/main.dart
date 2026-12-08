import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'inspections/firebase_inspection_repository.dart';
import 'inspections/inspection_repository.dart';
import 'sync/sqlite_sync_queue_store.dart';
import 'sync/sync_queue.dart';

/// Firestore emulator port from `firebase.json`.
const _firestoreEmulatorPort = 8080;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final auth = await initFirebaseForEmulators();
  // Offline persistence is on by default on Android and iOS; the cache keeps
  // assignments, assets, templates and pending events across restarts.
  final firestore = FirebaseFirestore.instance
    ..useFirestoreEmulator(emulatorHost, _firestoreEmulatorPort);
  // The app's own queue of event writes and the install ID; kept in the
  // support directory, which is not shown to the user or backed up as
  // documents.
  final support = await getApplicationSupportDirectory();
  final queue = SqliteSyncQueueStore.open('${support.path}/sync_queue.sqlite');
  runApp(
    ProviderScope(
      overrides: [
        authGatewayProvider.overrideWithValue(FirebaseAuthGateway(auth)),
        inspectionRepositoryProvider.overrideWithValue(
          FirebaseInspectionRepository(firestore),
        ),
        syncQueueStoreProvider.overrideWithValue(queue),
      ],
      child: const FieldProofMobileApp(),
    ),
  );
}
