import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:material_ui/material_ui.dart';

import 'client/client_reports_page.dart';
import 'conflicts/assignments_page.dart';
import 'templates/templates_page.dart';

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
        builder: (context, session) => ConsoleShell(session: session),
      ),
    );
  }
}

/// Console layout: a navigation rail with only the areas the signed-in role
/// can use. Hiding an area is a convenience; the security rules enforce it.
class ConsoleShell extends StatefulWidget {
  const ConsoleShell({super.key, required this.session});

  final ActiveSession session;

  @override
  State<ConsoleShell> createState() => _ConsoleShellState();
}

class _ConsoleShellState extends State<ConsoleShell> {
  int _selected = 0;

  @override
  void didUpdateWidget(ConsoleShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A refreshed token can change the role; never keep an index that points
    // past the new, possibly shorter, list.
    if (oldWidget.session.role != widget.session.role) _selected = 0;
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final areas = ConsoleArea.visibleTo(session.role);
    final appBar = AppBar(
      title: const Text('FieldProof Console'),
      actions: [SessionMenuButton(session: session)],
    );

    if (areas.isEmpty) {
      return Scaffold(
        appBar: appBar,
        body: const _Message(
          title: 'No console area for your role',
          body:
              'Technicians work in the FieldProof mobile app. Ask an admin if '
              'you need console access.',
        ),
      );
    }

    final area = areas[_selected.clamp(0, areas.length - 1)];
    final content = switch (area) {
      ConsoleArea.assignments => AssignmentsPage(session: session),
      ConsoleArea.templates => TemplatesPage(session: session),
      ConsoleArea.reports when session.role == Role.clientViewer =>
        ClientReportsPage(session: session),
      _ => ConsoleAreaPage(area: area, session: session),
    };

    // A rail needs at least two destinations; one area is shown on its own.
    if (areas.length == 1) {
      return Scaffold(appBar: appBar, body: content);
    }

    return Scaffold(
      appBar: appBar,
      body: Row(
        children: [
          NavigationRail(
            selectedIndex: areas.indexOf(area),
            labelType: NavigationRailLabelType.all,
            onDestinationSelected: (i) => setState(() => _selected = i),
            destinations: [
              for (final a in areas)
                NavigationRailDestination(
                  icon: Icon(_icons[a]),
                  label: Text(a.label),
                ),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: content),
        ],
      ),
    );
  }

  static const _icons = {
    ConsoleArea.assignments: Icons.assignment_ind_outlined,
    ConsoleArea.reports: Icons.fact_check_outlined,
    ConsoleArea.sites: Icons.place_outlined,
    ConsoleArea.templates: Icons.checklist_outlined,
    ConsoleArea.users: Icons.group_outlined,
  };
}

/// Placeholder for console areas filled in by later milestones: states what
/// the area will hold.
class ConsoleAreaPage extends StatelessWidget {
  const ConsoleAreaPage({super.key, required this.area, required this.session});

  final ConsoleArea area;
  final ActiveSession session;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Text(area.label, style: textTheme.headlineSmall),
        const SizedBox(height: 4),
        Text(
          'Signed in to ${session.orgId} as ${session.role.label}',
          style: textTheme.bodySmall,
        ),
        const SizedBox(height: 16),
        Text(area.description, style: textTheme.bodyLarge),
      ],
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(body, style: textTheme.bodyLarge),
        ],
      ),
    );
  }
}
