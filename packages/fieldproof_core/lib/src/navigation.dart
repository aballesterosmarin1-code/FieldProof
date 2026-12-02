import 'role.dart';

/// A top-level area of the web console.
///
/// Navigation only hides what a role cannot use; the Firestore rules are what
/// actually enforce access. Each area lists the roles the rules let in, so
/// the two stay in step (see `firebase/firestore.rules`).
enum ConsoleArea {
  /// Inspections waiting to be assigned, in progress and in conflict.
  assignments(
    'assignments',
    'Assignments',
    'Assign inspections to technicians and resolve sync conflicts.',
    {Role.supervisor, Role.admin},
  ),

  /// Submitted inspections awaiting review, and approved reports.
  reports(
    'reports',
    'Reports',
    'Review submitted inspections and read approved reports.',
    {Role.supervisor, Role.admin, Role.clientViewer},
  ),

  /// The org's sites and the assets on them, with their QR labels.
  sites(
    'sites',
    'Sites and assets',
    'Browse sites and assets. Admins add and edit them and print QR labels.',
    {Role.supervisor, Role.admin},
  ),

  /// Checklist templates and scoring rules.
  templates(
    'templates',
    'Checklist templates',
    'Create and version checklist templates and scoring rules.',
    {Role.admin},
  ),

  /// Members of the org and their roles.
  users(
    'users',
    'Users and roles',
    'Invite people and assign roles. Changing your own role is not allowed.',
    {Role.admin},
  );

  const ConsoleArea(this.path, this.label, this.description, this.roles);

  /// URL segment for the area, e.g. `/reports`.
  final String path;

  /// Name shown in the navigation.
  final String label;

  /// One sentence on what the area is for.
  final String description;

  /// Roles that see this area.
  final Set<Role> roles;

  /// Whether [role] sees this area.
  bool allows(Role role) => roles.contains(role);

  /// The areas [role] sees, in navigation order. Empty for technicians, who
  /// work in the mobile app.
  static List<ConsoleArea> visibleTo(Role role) => [
    for (final area in values)
      if (area.allows(role)) area,
  ];
}

/// A top-level destination in the mobile app.
enum MobileArea {
  /// Inspections assigned to the signed-in technician, available offline.
  assignments(
    'My assignments',
    'Inspections assigned to you will appear here, including when you are '
        'offline.',
  ),

  /// Scan an asset's QR label to open it.
  scan(
    'Scan asset',
    'Scan the QR label on an asset to open its details and start an '
        'inspection.',
  );

  const MobileArea(this.label, this.description);

  /// Name shown in the navigation bar.
  final String label;

  /// One sentence on what the area is for.
  final String description;

  /// The areas [role] sees. Only technicians use the mobile app; every other
  /// role gets none and is pointed to the console.
  static List<MobileArea> visibleTo(Role role) =>
      role == Role.technician ? values : const [];
}
