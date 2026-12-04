import '../wire_enum.dart';
import 'checklist_template.dart';
import 'template_validation.dart';

/// A calendar date with no time or zone, e.g. the day an inspection was
/// completed in the org's timezone.
final class LocalDate implements Comparable<LocalDate> {
  LocalDate._(this.year, this.month, this.day);

  /// Parses `YYYY-MM-DD` for a real date in years 2000–2999.
  ///
  /// Throws [FormatException] for anything else (`2026-02-30`, `2026-2-3`).
  factory LocalDate.parse(String text) {
    final match = _pattern.firstMatch(text);
    if (match == null) throw FormatException('Not a YYYY-MM-DD date', text);
    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    final day = int.parse(match.group(3)!);
    final utc = DateTime.utc(year, month, day);
    if (year < 2000 ||
        year > 2999 ||
        utc.year != year ||
        utc.month != month ||
        utc.day != day) {
      throw FormatException('Not a valid date', text);
    }
    return LocalDate._(year, month, day);
  }

  static final RegExp _pattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

  final int year;
  final int month;
  final int day;

  /// The date [days] calendar days later. Calendar arithmetic, so clock
  /// changes in the org's timezone never shift the result.
  LocalDate plusDays(int days) {
    final utc = DateTime.utc(year, month, day + days);
    return LocalDate._(utc.year, utc.month, utc.day);
  }

  @override
  int compareTo(LocalDate other) => toString().compareTo(other.toString());

  @override
  bool operator ==(Object other) =>
      other is LocalDate &&
      other.year == year &&
      other.month == month &&
      other.day == day;

  @override
  int get hashCode => Object.hash(year, month, day);

  @override
  String toString() =>
      '${year.toString().padLeft(4, '0')}-'
      '${month.toString().padLeft(2, '0')}-'
      '${day.toString().padLeft(2, '0')}';
}

/// Overall outcome of scoring one inspection.
enum InspectionResult implements WireEnum {
  /// Every evaluated rule passed.
  pass('pass'),

  /// Some rules failed, none of them critical.
  passWithFindings('pass_with_findings'),

  /// At least one critical rule failed.
  fail('fail'),

  /// A required answer or photo is missing; no re-inspection date yet.
  incomplete('incomplete');

  const InspectionResult(this.wireName);

  @override
  final String wireName;

  static InspectionResult fromWire(String wireName) =>
      parseWireName(values, wireName, 'inspection result');
}

/// Thrown by [ScoringInput.fromJson] for malformed input.
final class ScoringInputException implements Exception {
  const ScoringInputException(this.code, this.message);

  /// `invalid_input` or `invalid_completed_on`, as in the TypeScript engine.
  final String code;
  final String message;

  @override
  String toString() => 'ScoringInputException($code): $message';
}

/// What the scoring engines need besides the template version.
final class ScoringInput {
  const ScoringInput({
    required this.answers,
    required this.photos,
    required this.completedOn,
  });

  /// Reads `{answers, photos, completedOn}`.
  factory ScoringInput.fromJson(Object? json) {
    if (json is! Map<String, Object?>) {
      throw const ScoringInputException('invalid_input', 'Expected an object.');
    }
    const keys = {'answers', 'photos', 'completedOn'};
    if (json.length != keys.length || !json.keys.every(keys.contains)) {
      throw const ScoringInputException(
        'invalid_input',
        'Expected exactly answers, photos and completedOn.',
      );
    }
    final answers = json['answers'];
    final photos = json['photos'];
    final completedOn = json['completedOn'];
    if (answers is! Map<String, Object?>) {
      throw const ScoringInputException(
        'invalid_input',
        'answers must be an object keyed by question ID.',
      );
    }
    if (photos is! List<Object?> || photos.any((p) => p is! String)) {
      throw const ScoringInputException(
        'invalid_input',
        'photos must be a list of question IDs.',
      );
    }
    if (completedOn is! String) {
      throw const ScoringInputException(
        'invalid_completed_on',
        'completedOn must be a YYYY-MM-DD string.',
      );
    }
    final LocalDate date;
    try {
      date = LocalDate.parse(completedOn);
    } on FormatException {
      throw const ScoringInputException(
        'invalid_completed_on',
        'completedOn must be a real YYYY-MM-DD date.',
      );
    }
    return ScoringInput(
      answers: Map.unmodifiable(answers),
      photos: Set.unmodifiable(photos.cast<String>()),
      completedOn: date,
    );
  }

  /// Folded answers by question ID. A `null` value means "not answered".
  final Map<String, Object?> answers;

  /// IDs of questions that have at least one accepted photo.
  final Set<String> photos;

  /// Completion date in the org's timezone.
  final LocalDate completedOn;
}

/// A rule whose condition held for the given answers.
final class RuleFailure {
  const RuleFailure(this.rule);

  final ScoringRule rule;

  Map<String, Object?> toJson() => {
    'ruleId': rule.id,
    'questionId': rule.when.questionId,
    'severity': rule.severity.wireName,
    'action': rule.action,
  };
}

/// An answer the engine ignored.
final class InvalidAnswer {
  const InvalidAnswer(this.questionId, this.reason);

  final String questionId;

  /// `unknown_question` or `invalid_value`.
  final String reason;

  Map<String, Object?> toJson() => {'questionId': questionId, 'reason': reason};
}

/// The output of [scoreInspection]. Its JSON form is what the golden
/// fixtures and the TypeScript engine produce.
final class ScoreResult {
  const ScoreResult({
    required this.result,
    required this.highestSeverity,
    required this.failedRules,
    required this.skippedRules,
    required this.missingRequired,
    required this.missingPhotos,
    required this.invalidAnswers,
    required this.passedRules,
    required this.reinspectionDue,
  });

  final InspectionResult result;

  /// Worst failed rule, or null when nothing failed.
  final Severity? highestSeverity;

  /// In template rule order.
  final List<RuleFailure> failedRules;

  /// Rule IDs not evaluated because their question has no valid answer.
  final List<String> skippedRules;

  /// Required question IDs without a valid answer, in template order.
  final List<String> missingRequired;

  /// Required photo question IDs without a photo, in template order.
  final List<String> missingPhotos;

  /// Sorted by question ID.
  final List<InvalidAnswer> invalidAnswers;
  final int passedRules;

  /// Null while the inspection is incomplete.
  final LocalDate? reinspectionDue;

  int get evaluatedRules => passedRules + failedRules.length;

  Map<String, Object?> toJson() => {
    'result': result.wireName,
    'highestSeverity': highestSeverity?.wireName,
    'failedRules': [for (final f in failedRules) f.toJson()],
    'skippedRules': skippedRules,
    'missingRequired': missingRequired,
    'missingPhotos': missingPhotos,
    'invalidAnswers': [for (final a in invalidAnswers) a.toJson()],
    'score': {'passed': passedRules, 'evaluated': evaluatedRules},
    'reinspectionDue': reinspectionDue?.toString(),
  };
}

/// Preview scoring of an inspection on the device.
///
/// Mirrors `scoreInspection` in `functions/src/scoring/score.ts`, which is
/// authoritative; both must pass every fixture in `fixtures/scoring-golden/`.
ScoreResult scoreInspection(TemplateVersion template, ScoringInput input) {
  final valid = <String, Object>{};
  final invalid = <InvalidAnswer>[];
  for (final id in input.answers.keys.toList()..sort()) {
    final value = input.answers[id];
    final question = template.question(id);
    if (question == null) {
      invalid.add(InvalidAnswer(id, 'unknown_question'));
    } else if (value == null) {
      // Cleared or never answered.
    } else if (!isValidAnswer(question, value)) {
      invalid.add(InvalidAnswer(id, 'invalid_value'));
    } else {
      valid[id] = value;
    }
  }

  final missingRequired = [
    for (final q in template.questions)
      if (q.required && !valid.containsKey(q.id)) q.id,
  ];
  final missingPhotos = [
    for (final id in template.requiredPhotos)
      if (!input.photos.contains(id)) id,
  ];

  final failed = <RuleFailure>[];
  final skipped = <String>[];
  var passed = 0;
  Severity? highest;
  for (final rule in template.rules) {
    final answer = valid[rule.when.questionId];
    if (answer == null) {
      skipped.add(rule.id);
    } else if (conditionHolds(rule.when, answer)) {
      failed.add(RuleFailure(rule));
      if (highest == null || rule.severity.index > highest.index) {
        highest = rule.severity;
      }
    } else {
      passed++;
    }
  }

  final InspectionResult result;
  if (missingRequired.isNotEmpty || missingPhotos.isNotEmpty) {
    result = InspectionResult.incomplete;
  } else if (highest == Severity.critical) {
    result = InspectionResult.fail;
  } else if (highest != null) {
    result = InspectionResult.passWithFindings;
  } else {
    result = InspectionResult.pass;
  }

  return ScoreResult(
    result: result,
    highestSeverity: highest,
    failedRules: List.unmodifiable(failed),
    skippedRules: List.unmodifiable(skipped),
    missingRequired: List.unmodifiable(missingRequired),
    missingPhotos: List.unmodifiable(missingPhotos),
    invalidAnswers: List.unmodifiable(invalid),
    passedRules: passed,
    reinspectionDue: result == InspectionResult.incomplete
        ? null
        : input.completedOn.plusDays(template.reinspectionDays.after(highest)),
  );
}

/// Maximum length of a text answer, in UTF-16 code units.
const maxTextAnswer = 2000;

/// Whether [value] is an acceptable answer to [question].
bool isValidAnswer(Question question, Object value) => switch (question.type) {
  QuestionType.yesNo => value is bool,
  QuestionType.choice =>
    value is String && question.options.any((o) => o.id == value),
  QuestionType.number =>
    isBoundedNumber(value) &&
        (question.min == null || (value as num) >= question.min!) &&
        (question.max == null || (value as num) <= question.max!),
  QuestionType.text => isText(value, maxTextAnswer),
};

/// Whether [condition] holds for a valid [answer].
bool conditionHolds(RuleCondition condition, Object answer) {
  final expected = condition.value;
  return switch (condition.operator) {
    RuleOperator.eq => answer == expected,
    RuleOperator.neq => answer != expected,
    RuleOperator.lt => (answer as num) < (expected as num),
    RuleOperator.lte => (answer as num) <= (expected as num),
    RuleOperator.gt => (answer as num) > (expected as num),
    RuleOperator.gte => (answer as num) >= (expected as num),
    RuleOperator.isIn => (expected as List<String>).contains(answer),
    RuleOperator.notIn => !(expected as List<String>).contains(answer),
  };
}
