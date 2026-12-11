import 'package:fieldproof_auth/fieldproof_auth.dart';
import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'inspections/assignments_page.dart';
import 'inspections/scan_page.dart';
import 'photos/photo_queue.dart';
import 'sync/sync_queue.dart';
import 'sync/sync_status_page.dart';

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

/// Mobile layout after sign-in: a bottom navigation bar with the areas the
/// role can use. Only technicians work in the mobile app; other roles are
/// pointed to the console. The security rules enforce access either way.
///
/// Technicians also get the sync banner and status button, and the shell
/// sends writes left in the local queue: once when it opens (after a
/// restart, possibly mid-sync) and whenever the connection returns.
class MobileShell extends ConsumerStatefulWidget {
  const MobileShell({super.key, required this.session});

  final ActiveSession session;

  @override
  ConsumerState<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends ConsumerState<MobileShell> {
  int _selected = 0;

  bool get _isTechnician => widget.session.role == Role.technician;

  void _resume() {
    final orgId = widget.session.membership.orgId;
    final uid = widget.session.uid;
    ref.read(syncQueueProvider.notifier).resume(orgId: orgId, uid: uid);
    ref.read(photoQueueProvider.notifier).resume(orgId: orgId, uid: uid);
  }

  @override
  void initState() {
    super.initState();
    if (_isTechnician) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _resume();
      });
    }
  }

  @override
  void didUpdateWidget(MobileShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session.role != widget.session.role) _selected = 0;
    if (oldWidget.session.uid != widget.session.uid && _isTechnician) {
      _resume();
    }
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

    ref.listen(connectionProvider((session.membership.orgId, session.uid)), (
      previous,
      next,
    ) {
      if (next.value == true && previous?.value != true) _resume();
    });
    final area = areas[_selected.clamp(0, areas.length - 1)];
    return Scaffold(
      appBar: AppBar(
        title: const Text('FieldProof'),
        actions: [
          SyncStatusButton(session: session),
          SessionMenuButton(session: session),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            SyncBanner(session: session),
            Expanded(
              child: switch (area) {
                MobileArea.assignments => AssignmentsPage(session: session),
                MobileArea.scan => ScanPage(session: session),
              },
            ),
          ],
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
