import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final auth = await initFirebaseForEmulators();
  runApp(
    ProviderScope(
      overrides: [
        authGatewayProvider.overrideWithValue(FirebaseAuthGateway(auth)),
      ],
      child: const FieldProofConsoleApp(),
    ),
  );
}
