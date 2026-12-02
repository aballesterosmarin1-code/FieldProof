import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth_gateway.dart';

/// The app's [AuthGateway]. Each app overrides it in its `ProviderScope`
/// (Firebase in `main`, a fake in tests).
final authGatewayProvider = Provider<AuthGateway>(
  (ref) => throw UnimplementedError('Override authGatewayProvider.'),
  name: 'authGatewayProvider',
);

/// The current session; loading until Firebase Auth reports the first state.
final sessionProvider = StreamProvider<Session>(
  (ref) => ref.watch(authGatewayProvider).sessions(),
  name: 'sessionProvider',
);

/// State of the sign-in form's submit action.
final signInControllerProvider =
    AsyncNotifierProvider.autoDispose<SignInController, void>(
      SignInController.new,
      name: 'signInControllerProvider',
    );

class SignInController extends AsyncNotifier<void> {
  @override
  void build() {}

  /// Signs in; on failure the state holds the [AuthFailure].
  Future<void> signIn({required String email, required String password}) async {
    state = const AsyncLoading();
    final gateway = ref.read(authGatewayProvider);
    final result = await AsyncValue.guard(
      () => gateway.signIn(email: email, password: password),
    );
    if (ref.mounted) state = result;
  }
}
