import 'package:fieldproof_core/fieldproof_core.dart';

/// Status in words for technicians.
String statusLabel(InspectionStatus status) => switch (status) {
  InspectionStatus.assigned => 'Not started',
  InspectionStatus.inProgress => 'In progress',
  InspectionStatus.submitted => 'Submitted',
  InspectionStatus.approved => 'Approved',
};

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// A deadline in the device's local time, e.g. `Thu 10 Dec, 17:00`.
String formatDue(DateTime instant) {
  final local = instant.toLocal();
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  return '${days[local.weekday - 1]} ${local.day} ${_months[local.month - 1]}, '
      '$hh:$mm';
}

/// The device's local calendar date, for the preview's completion date.
LocalDate localDate(DateTime instant) {
  final local = instant.toLocal();
  return LocalDate.parse(
    '${local.year.toString().padLeft(4, '0')}-'
    '${local.month.toString().padLeft(2, '0')}-'
    '${local.day.toString().padLeft(2, '0')}',
  );
}

String resultLabel(InspectionResult result) => switch (result) {
  InspectionResult.pass => 'Pass',
  InspectionResult.passWithFindings => 'Pass with findings',
  InspectionResult.fail => 'Fail',
  InspectionResult.incomplete => 'Incomplete',
};

/// The server's result wire name in words (`submitInspection`).
String serverResultLabel(String wireName) => switch (wireName) {
  'pass' => 'Pass',
  'pass_with_findings' => 'Pass with findings',
  'fail' => 'Fail',
  _ => wireName,
};
