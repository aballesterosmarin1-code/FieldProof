import 'package:fieldproof_core/fieldproof_core.dart';

/// An answer as a supervisor reads it: Yes/No, the option's label, the
/// number with its unit, or the text in quotes. Without the question (the
/// template could not be loaded) the raw value is shown.
String describeAnswer(Question? question, Object value) {
  return switch ((question?.type, value)) {
    (QuestionType.yesNo, true) => 'Yes',
    (QuestionType.yesNo, false) => 'No',
    (QuestionType.choice, final String id) =>
      question!.options.where((o) => o.id == id).firstOrNull?.label ?? id,
    (QuestionType.number, final num n) =>
      question!.unit == null ? _number(n) : '${_number(n)} ${question.unit}',
    (QuestionType.text, final String text) => '“$text”',
    (_, final bool b) => b ? 'true' : 'false',
    (_, final num n) => _number(n),
    _ => '$value',
  };
}

String _number(num n) =>
    n == n.truncate() && n.abs() < 1e15 ? '${n.toInt()}' : '$n';

/// A receipt time in UTC, minutes precision: `2026-12-09 09:04 UTC`.
String describeReceivedAt(DateTime? instant) {
  if (instant == null) return 'unknown time';
  final t = instant.toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} '
      '${two(t.hour)}:${two(t.minute)} UTC';
}
