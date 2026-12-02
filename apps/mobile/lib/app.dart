import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:material_ui/material_ui.dart';

/// Root widget of the technician app.
class FieldProofMobileApp extends StatelessWidget {
  const FieldProofMobileApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'FieldProof',
      debugShowCheckedModeBanner: false,
      theme: _outdoorTheme(),
      home: SessionGate(
        title: 'FieldProof',
        builder: (context, session) => MobileShell(session: session),
      ),
    );
  }
}

/// High-contrast light theme with large tap targets, for use outdoors and
/// with gloves.
ThemeData _outdoorTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF0B5CAD),
    contrastLevel: 1.0,
  );
  return ThemeData(
    colorScheme: scheme,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    visualDensity: VisualDensity.standard,
  );
}

/// First screen after sign-i/// Mobile layout after sign-in: a bottom navigation bar with the areas the
/// role can use. Only technicians work in the mobile app; other roles are
/// pointed to the console. The security rules enforce access either way.
class MobileShell extends StatefulWidget {
  const MobileShell({super.key, required this.session});

  final ActiveSession session;

  @override
  State<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends State<MobileShell> {
  int _selected = 0;

  @override
  void didUpdateWidget(MobileShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session.role != widget.session.role) _selected = 0;
  }

  static const _icons = {
    MobileArea.assignments: Icons.assignment_outlined,
    MobileArea.scan: Icons.qr_code_scanner,
  };

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final areas = MobileArea.visibleTo(session.role);
    final textTheme = Theme.of(context).textTheme;
    final appBar = AppBar(
      title: const Text('FieldProof'),
      actions: [SessionMenuButton(session: session)],
    );

    if (areas.isEmpty) {
      return Scaffold(
        appBar: appBar,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'You are signed in as ${session.role.label.toLowerCase()}. '
              'Inspections are assigned to technicians; use the FieldProof '
              'console for your work.',
              style: textTheme.bodyLarge,
            ),
          ),
        ),
      );
    }

    final area = areas[_selected.clamp(0, areas.length - 1)];
    return Scaffold(
      appBar: appBar,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(area.label, style: textTheme.headlineSmall),
              const SizedBox(height: 12),
              Text(area.description, style: textTheme.bodyLarge),
            ],
          ),
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: areas.indexOf(area),
        onDestinationSelected: (i) => setState(() => _selected = i),
        destinations: [
          for (final a in areas)
            NavigationDestination(icon: Icon(_icons[a]), label: a.label),
        ],
      ),
    );
  }
}
