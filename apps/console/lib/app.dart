import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:material_ui/material_ui.dart';

/// Root widget of the web console for supervisors, admins and client viewers.
class FieldProofConsoleApp extends StatelessWidget {
  const FieldProofConsoleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'FieldProof Console',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0B5CAD)),
      ),
      home: SessionGate(
        title: 'FieldProof Console',
        builder: (context, session) => ConsoleHomeScreen(session: session),
      ),
    );
  }
}

/// Describes the console area each role will get and marks the signed-in
/// user's own. Role-aware navigation replaces this screen in a later
/// milestone.
class ConsoleHomeScreen extends StatelessWidget {
  const ConsoleHomeScreen({super.key, required this.session});

  final ActiveSession session;

  static const _areas = {
    Role.supervisor: 'Assign inspections, resolve conflicts, approve reports',
    Role.admin: 'Manage checklist templates, scoring rules and users',
    Role.clientViewer: 'Read approved reports for your own sites',
  };

  @override
  Widget build(BuildContext context) {
    final roles = Role.values.where((r) => r.usesConsole);
    return Scaffold(
      appBar: AppBar(
        title: const Text('FieldProof Console'),
        actions: [SessionMenuButton(session: session)],
      ),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            'Signed in to ${session.orgId} as ${session.role.label}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (!session.role.usesConsole) ...[
            const SizedBox(height: 8),
            const Text(
              'Technicians work in the FieldProof mobile app; the console has '
              'no area for your role.',
            ),
          ],
          const SizedBox(height: 16),
          for (final role in roles)
            Card(
              child: ListTile(
                title: Text(role.label),
                subtitle: Text(_areas[role]!),
                selected: role == session.role,
                trailing: role == session.role ? const Text('Your role') : null,
              ),
            ),
        ],
      ),
    );
  }
}
