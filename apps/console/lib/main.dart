import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'client/client_report_repository.dart';
import 'client/firebase_client_report_repository.dart';
import 'conflicts/conflict_repository.dart';
import 'conflicts/firebase_conflict_repository.dart';
import 'photos/firebase_photo_repository.dart';
import 'photos/photo_repository.dart';
import 'reports/firebase_report_draft_repository.dart';
import 'reports/report_draft_repository.dart';
import 'review/firebase_review_repository.dart';
import 'review/review_repository.dart';
import 'templates/firebase_template_repository.dart';
import 'templates/template_repository.dart';

/// Emulator ports from `firebase.json`.
const _firestoreEmulatorPort = 8080;
const _functionsEmulatorPort = 5001;
const _storageEmulatorPort = 9199;

/// Region of every FieldProof function (`setGlobalOptions` in functions).
const _functionsRegion = 'europe-west1';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Emulators unless the build was given a project (docs/release/publishing.md).
  final target = FirebaseTarget.fromEnvironment();
  final auth = await initFirebase(target);
  final firestore = FirebaseFirestore.instance;
  final functions = FirebaseFunctions.instanceFor(region: _functionsRegion);
  final storage = FirebaseStorage.instance;
  if (target.useEmulators) {
    firestore.useFirestoreEmulator(emulatorHost, _firestoreEmulatorPort);
    functions.useFunctionsEmulator(emulatorHost, _functionsEmulatorPort);
    await storage.useStorageEmulator(emulatorHost, _storageEmulatorPort);
  }
  runApp(
    ProviderScope(
      overrides: [
        authGatewayProvider.overrideWithValue(FirebaseAuthGateway(auth)),
        clientReportRepositoryProvider.overrideWithValue(
          FirebaseClientReportRepository(firestore, storage),
        ),
        conflictRepositoryProvider.overrideWithValue(
          FirebaseConflictRepository(firestore, functions),
        ),
        photoRepositoryProvider.overrideWithValue(
          FirebasePhotoRepository(firestore, storage),
        ),
        reportDraftRepositoryProvider.overrideWithValue(
          FirebaseReportDraftRepository(firestore, functions),
        ),
        reviewRepositoryProvider.overrideWithValue(
          FirebaseReviewRepository(firestore),
        ),
        templateRepositoryProvider.overrideWithValue(
          FirebaseTemplateRepository(firestore, functions),
        ),
      ],
      child: const FieldProofConsoleApp(),
    ),
  );
}
