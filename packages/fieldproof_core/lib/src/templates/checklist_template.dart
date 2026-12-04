import '../wire_enum.dart';
import 'template_validation.dart';

/// Kind of answer a checklist question takes.
///
/// Photos and the sign-off signature are not question types: required photos
/// are listed on the template version, and the signature is its own event.
enum QuestionType implements WireEnum {
  /// `true` or `false`.
  yesNo('yes_no'),

  /// Exactly one option ID from the question's options.
  choice('choice'),

  /// A finite number, optionally within `min`..`max`.
  number('number'),

  /// Free text; never scored.
  text('text');

  const QuestionType(this.wireName);

  @override
  final String wireName;

  static QuestionType fromWire(String wireName) =>
      parseWireName(values, wireName, 'question type');

  /// Rule operators that may test answers to this type of question.
  List<RuleOperator> get operators => switch (this) {
    QuestionType.yesNo => const [RuleOperator.eq, RuleOperator.neq],
    QuestionType.choice => const [
      RuleOperator.eq,
      RuleOperator.neq,
      RuleOperator.isIn,
      RuleOperator.notIn,
    ],
    QuestionType.number => const [
      RuleOperator.eq,
      RuleOperator.neq,
      RuleOperator.lt,
      RuleOperator.lte,
      RuleOperator.gt,
      RuleOperator.gte,
    ],
    QuestionType.text => const [],
  };
}

/// Comparison in a scoring rule's `when` clause.
enum RuleOperator implements WireEnum {
  eq('eq'),
  neq('neq'),
  lt('lt'),
  lte('lte'),
  gt('gt'),
  gte('gte'),

  /// The answer is one of a list of option IDs.
  isIn('in'),

  /// The answer is none of a list of option IDs.
  notIn('not_in');

  const RuleOperator(this.wireName);

  @override
  final String wireName;

  static RuleOperator fromWire(String wireName) =>
      parseWireName(values, wireName, 'rule operator');
}

/// How serious a rule failure is. Declared from least to most serious.
enum Severity implements WireEnum {
  minor('minor'),
  major('major'),

  /// Any critical failure fails the whole inspection.
  critical('critical');

  const Severity(this.wireName);

  @override
  final String wireName;

  static Severity fromWire(String wireName) =>
      parseWireName(values, wireName, 'severity');
}

/// One option of a [QuestionType.choice] question.
final class ChoiceOption {
  const ChoiceOption({required this.id, required this.label});

  final String id;
  final String label;

  Map<String, Object?> toJson() => {'id': id, 'label': label};
}

/// One checklist item.
final class Question {
  const Question({
    required this.id,
    required this.type,
    required this.prompt,
    required this.required,
    this.options = const [],
    this.min,
    this.max,
    this.unit,
  });

  final String id;
  final QuestionType type;
  final String prompt;

  /// Whether the inspection is incomplete without an answer.
  final bool required;

  /// Options of a choice question; empty for other types.
  final List<ChoiceOption> options;

  /// Inclusive bounds and unit of a number question.
  final num? min;
  final num? max;
  final String? unit;

  Map<String, Object?> toJson() => {
    'id': id,
    'type': type.wireName,
    'prompt': prompt,
    'required': required,
    if (type == QuestionType.choice)
      'options': [for (final option in options) option.toJson()],
    if (min != null) 'min': min,
    if (max != null) 'max': max,
    if (unit != null) 'unit': unit,
  };
}

/// `{questionId, operator, value}`: the condition under which a rule fails.
final class RuleCondition {
  const RuleCondition({
    required this.questionId,
    required this.operator,
    required this.value,
  });

  final String questionId;
  final RuleOperator operator;

  /// A bool, a number, an option ID, or a list of option IDs, depending on
  /// the question type and operator.
  final Object value;

  Map<String, Object?> toJson() => {
    'questionId': questionId,
    'operator': operator.wireName,
    'value': value,
  };
}

/// `{id, when, severity, action}`. The rule *fails* when [when] is true.
final class ScoringRule {
  const ScoringRule({
    required this.id,
    required this.when,
    required this.severity,
    required this.action,
  });

  final String id;
  final RuleCondition when;
  final Severity severity;

  /// What the technician or client should do about the failure.
  final String action;

  Map<String, Object?> toJson() => {
    'id': id,
    'when': when.toJson(),
    'severity': severity.wireName,
    'action': action,
  };
}

/// Days until the next inspection, by the worst failure (or none).
final class ReinspectionDays {
  const ReinspectionDays({
    required this.pass,
    required this.minor,
    required this.major,
    required this.critical,
  });

  final int pass;
  final int minor;
  final int major;
  final int critical;

  /// Days for an inspection whose worst failure is [severity], or that had
  /// no failure when [severity] is null.
  int after(Severity? severity) => switch (severity) {
    null => pass,
    Severity.minor => minor,
    Severity.major => major,
    Severity.critical => critical,
  };

  Map<String, Object?> toJson() => {
    'pass': pass,
    'minor': minor,
    'major': major,
    'critical': critical,
  };
}

/// One version of a checklist template, as stored in
/// `orgs/{orgId}/templates/{templateId}/versions/{version}`.
///
/// The JSON shape is shared with the TypeScript engine in
/// `functions/src/scoring/`, and both validate it with the same issue codes.
/// Once published, a version never changes; inspections record the version
/// they used.
final class TemplateVersion {
  const TemplateVersion({
    required this.templateId,
    required this.version,
    required this.title,
    required this.assetType,
    required this.questions,
    required this.rules,
    required this.requiredPhotos,
    required this.reinspectionDays,
  });

  /// Validates [json] and builds the version.
  ///
  /// Throws [TemplateValidationException] listing every problem, so an editor
  /// can show them all at once.
  factory TemplateVersion.fromJson(Object? json) {
    final issues = validateTemplateJson(json);
    if (issues.isNotEmpty) {
      throw TemplateValidationException(issues);
    }
    // Safe casts: validation has checked every field below.
    final map = json! as Map<String, Object?>;
    return TemplateVersion(
      templateId: map['templateId']! as String,
      version: (map['version']! as num).toInt(),
      title: map['title']! as String,
      assetType: map['assetType']! as String,
      questions: [
        for (final q in map['questions']! as List<Object?>)
          _questionFromJson(q! as Map<String, Object?>),
      ],
      rules: [
        for (final r in map['rules']! as List<Object?>)
          _ruleFromJson(r! as Map<String, Object?>),
      ],
      requiredPhotos: List.unmodifiable(
        (map['requiredPhotos']! as List<Object?>).cast<String>(),
      ),
      reinspectionDays: _daysFromJson(
        map['reinspectionDays']! as Map<String, Object?>,
      ),
    );
  }

  final String templateId;
  final int version;
  final String title;

  /// Kind of asset this template inspects, e.g. `fire_extinguisher`.
  final String assetType;
  final List<Question> questions;
  final List<ScoringRule> rules;

  /// IDs of questions that need at least one accepted photo.
  final List<String> requiredPhotos;
  final ReinspectionDays reinspectionDays;

  /// The question with [id], or null.
  Question? question(String id) {
    for (final q in questions) {
      if (q.id == id) return q;
    }
    return null;
  }

  Map<String, Object?> toJson() => {
    'templateId': templateId,
    'version': version,
    'title': title,
    'assetType': assetType,
    'questions': [for (final q in questions) q.toJson()],
    'rules': [for (final r in rules) r.toJson()],
    'requiredPhotos': requiredPhotos,
    'reinspectionDays': reinspectionDays.toJson(),
  };
}

Question _questionFromJson(Map<String, Object?> json) {
  final type = QuestionType.fromWire(json['type']! as String);
  return Question(
    id: json['id']! as String,
    type: type,
    prompt: json['prompt']! as String,
    required: json['required']! as bool,
    options: [
      if (type == QuestionType.choice)
        for (final o
            in (json['options']! as List<Object?>).cast<Map<String, Object?>>())
          ChoiceOption(id: o['id']! as String, label: o['label']! as String),
    ],
    min: json['min'] as num?,
    max: json['max'] as num?,
    unit: json['unit'] as String?,
  );
}

ScoringRule _ruleFromJson(Map<String, Object?> json) {
  final when = json['when']! as Map<String, Object?>;
  final value = when['value']!;
  return ScoringRule(
    id: json['id']! as String,
    when: RuleCondition(
      questionId: when['questionId']! as String,
      operator: RuleOperator.fromWire(when['operator']! as String),
      value: value is List
          ? List<String>.unmodifiable(value.cast<String>())
          : value,
    ),
    severity: Severity.fromWire(json['severity']! as String),
    action: json['action']! as String,
  );
}

ReinspectionDays _daysFromJson(Map<String, Object?> json) => ReinspectionDays(
  pass: (json['pass']! as num).toInt(),
  minor: (json['minor']! as num).toInt(),
  major: (json['major']! as num).toInt(),
  critical: (json['critical']! as num).toInt(),
);
