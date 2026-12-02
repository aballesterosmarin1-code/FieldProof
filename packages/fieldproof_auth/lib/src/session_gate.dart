import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'auth_gateway.dart';
import 'providers.dart';
import 'sign_in_screen.dart';

/// Shows sign-in, the "waiting for a role" screen or the app, depending on
/// the session.
///
/// This decides what the user sees, not what they may access: security rules
/// and callables check the same claims on the server.
class SessionGate extends ConsumerWidget {
  const SessionGate({super.key, required this.title, required this.builder});

  /// App name shown on the sign-in screen.
  final String title;

  /// Builds the app for a user with an org and a role.
  final Widget Function(BuildContext context, ActiveSession session) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    return switch (session) {
      AsyncData(value: final ActiveSession active) => builder(context, active),
      AsyncData(value: final PendingRoleSession pending) => PendingRoleScreen(
        session: pending,
      ),
      AsyncData(value: SignedOutSession()) => SignInScreen(title: title),
      AsyncError() => SignInScreen(
        title: title,
        notice: 'Your session could not be checked. Sign in again.',
      ),
      _ => const Scaffold(
        body: Center(
          child: CircularProgressIndicator(semanticsLabel: 'Checking sign-in'),
        ),
      ),
    };
  }
}

/// Signed in, but no admin has given this account a role yet.
class PendingRoleScreen extends ConsumerStatefulWidget {
  const PendingRoleScreen({super.key, required this.session});

  final PendingRoleSession session;

  @override
  ConsumerState<PendingRoleScreen> createState() => _PendingRoleScreenState();
}

class _PendingRoleScreenState extends ConsumerState<PendingRoleScreen> {
  bool _checking = false;
  String? _message;

  Future<void> _checkAgain() async {
    setState(() {
      _checking = true;
      _message = null;
    });
    try {
      await ref.read(authGatewayProvider).refreshClaims();
      if (mounted) setState(() => _message = 'Still no role assigned.');
    } on Object {
      if (mounted) {
        setState(
          () => _message = const AuthFailure(AuthFailureReason.network).message,
        );
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Waiting for access')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(
              'Signed in as ${widget.session.email ?? widget.session.uid}',
              style: textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Text(
              'Your account has no organization or role yet. Ask an admin of '
              'your organization to assign one, then check again.',
              style: textTheme.bodyLarge,
            ),
            if (_message != null) ...[
              const SizedBox(height: 12),
              Text(_message!, style: textTheme.bodyMedium),
            ],
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _checking ? null : _checkAgain,
              child: const Text('Check again'),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => ref.read(authGatewayProvider).signOut(),
              child: const Text('Sign out'),
            ),
          ],
        ),
      ),
    );
  }
}

/// App bar action showing who is signed in, with a sign-out menu.
class SessionMenuButton extends ConsumerWidget {
  const SessionMenuButton({super.key, required this.session});

  final ActiveSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<void>(
      tooltip: 'Account',
      icon: const Icon(Icons.account_circle),
      itemBuilder: (context) => [
        PopupMenuItem<void>(
          enabled: false,
          child: Text(
            '${session.email ?? session.uid}\n'
            '${session.role.label} · ${session.orgId}',
          ),
        ),
        PopupMenuItem<void>(
          onTap: () => ref.read(authGatewayProvider).signOut(),
          child: const Text('Sign out'),
        ),
      ],
    );
  }
}
