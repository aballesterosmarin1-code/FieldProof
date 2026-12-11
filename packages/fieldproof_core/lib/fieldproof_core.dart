/// Domain models shared by the FieldProof mobile app and web console.
///
/// This package is pure Dart (no Flutter or Firebase imports) so it can be
/// unit-tested quickly and reused by both apps.
library;

export 'src/event_type.dart';
export 'src/inspection_status.dart';
export 'src/inspections/inspection.dart';
export 'src/inspections/inspection_event.dart';
export 'src/inspections/qr_lookup.dart';
export 'src/inspections/signature.dart';
export 'src/inspections/ulid.dart';
export 'src/navigation.dart';
export 'src/photos/photo_queue.dart';
export 'src/photos/photo_record.dart';
export 'src/role.dart';
export 'src/session.dart';
export 'src/sync/sync_queue.dart';
export 'src/templates/checklist_template.dart';
export 'src/templates/scoring.dart';
export 'src/templates/template_issue_text.dart';
export 'src/templates/template_validation.dart';
export 'src/wire_enum.dart';
