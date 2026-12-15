import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'inspections/firebase_inspection_repository.dart';
import 'inspections/firebase_submission_service.dart';
import 'inspections/inspection_repository.dart';
import 'inspections/submission.dart';
import 'photos/firebase_photo_uploader.dart';
import 'photos/image_picker_capture.dart';
import 'photos/photo_queue.dart';
import 'photos/sqlite_photo_queue_store.dart';
import 'sync/sqlite_sync_queue_store.dart';
import 'sync/sync_queue.dart';

/// Firestore emulator port from `firebase.json`.
const _firestoreEmulatorPort = 8080;

/// Storage emulator port from `firebase.json`.
const _storageEmulatorPort = 9199;

/// Functions emulator port from `firebase.json`.
const _functionsEmulatorPort = 5001;

/// Region of every FieldProof function (`setGlobalOptions` in functions).
const _functionsRegion = 'europe-west1';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Emulators unless the build was given a project (docs/release/publishing.md).
  final target = FirebaseTarget.fromEnvironment();
  final auth = await initFirebase(target);
  // Offline persistence is on by default on Android and iOS; the cache keeps
  // assignments, assets, templates and pending events across restarts.
  final firestore = FirebaseFirestore.instance;
  if (target.useEmulators) {
    firestore.useFirestoreEmulator(emulatorHost, _firestoreEmulatorPort);
  }
  // The app's own queue of event writes and the install ID; kept in the
  // support directory, which is not shown to the user or backed up as
  // documents.
  final support = await getApplicationSupportDirectory();
  final queue = SqliteSyncQueueStore.open('${support.path}/sync_queue.sqlite');
  // Photos wait for upload in the same private directory.
  final photoQueue = SqlitePhotoQueueStore.open(
    '${support.path}/photo_queue.sqlite',
  );
  final storage = FirebaseStorage.instance;
  final functions = FirebaseFunctions.instanceFor(region: _functionsRegion);
  if (target.useEmulators) {
    await storage.useStorageEmulator(emulatorHost, _storageEmulatorPort);
    functions.useFunctionsEmulator(emulatorHost, _functionsEmulatorPort);
  }
  runApp(
    ProviderScope(
      overrides: [
        authGatewayProvider.overrideWithValue(FirebaseAuthGateway(auth)),
        inspectionRepositoryProvider.overrideWithValue(
          FirebaseInspectionRepository(firestore),
        ),
        submissionServiceProvider.overrideWithValue(
          FirebaseSubmissionService(functions),
        ),
        syncQueueStoreProvider.overrideWithValue(queue),
        photoQueueStoreProvider.overrideWithValue(photoQueue),
        photoDirectoryProvider.overrideWithValue(
          Directory('${support.path}/photos'),
        ),
        photoCaptureProvider.overrideWithValue(ImagePickerCapture()),
        photoUploaderProvider.overrideWithValue(
          FirebasePhotoUploader(storage, firestore),
        ),
      ],
      child: const FieldProofMobileApp(),
    ),
  );
}
