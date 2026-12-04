import 'checklist_template.dart';

/// One problem in a template version's JSON.
///
/// [code] and [path] are identical to the TypeScript validator's output for
/// the same input (`functions/src/scoring/template.ts`); the shared fixtures
/// in `fixtures/scoring-golden/invalid-templates/` check that.
final class TemplateIssue implements Comparable<TemplateIssue> {
  const TemplateIssue(this.code, this.path);

  /// Stable machine-readable code, e.g. `unknown_question`.
  final String code;

  /// Location such as `rules[2].when.value`, or `$` for the whole document.
  final String path;

  @override
  int compareTo(TemplateIssue other) {
    final byPath = path.compareTo(other.path);
    return byPath != 0 ? byPath : code.compareTo(other.code);
  }

  @override
  bool operator ==(Object other) =>
      other is TemplateIssue && other.code == code && other.path == path;

  @override
  int get hashCode => Object.hash(code, path);

  @override
  String toString() => '$code at $path';
}

/// Thrown by [TemplateVersion.fromJson] for invalid input.
final class TemplateValidationException implements Exception {
  TemplateValidationException(List<TemplateIssue> issues)
    : issues = List.unmodifiable(issues);

  final List<TemplateIssue> issues;

  @override
  String toString() =>
      'TemplateValidationException: ${issues.map((i) => '$i').join('; ')}';
}

/// Template IDs: lowercase slugs of 3–40 characters (like org IDs).
final RegExp templateIdPattern = RegExp(r'^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$');

/// Question, option, rule and asset type IDs: snake_case, 1–40 characters.
final RegExp itemIdPattern = RegExp(r'^[a-z][a-z0-9_]{0,39}$');

/// Limits shared with the TypeScript validator.
abstract final class TemplateLimits {
  static const maxVersion = 9999;
  static const maxQuestions = 200;
  static const maxRules = 200;
  static const minOptions = 2;
  static const maxOptions = 50;
  static const maxTitle = 120;
  static const maxPrompt = 300;
  static const maxLabel = 80;
  static const maxAction = 200;
  static const maxUnit = 16;

  /// Numbers in templates and answers stay well inside the range both Dart
  /// and JavaScript represent exactly.
  static const maxAbsNumber = 1e9;
  static const maxDays = 3650;
}

final RegExp _blank = RegExp(r'^\s*$');

/// Whether [value] is a JSON number with no fractional part (`2` or `2.0`).
bool isJsonInteger(Object? value) =>
    value is num && value.isFinite && value == value.truncateToDouble();

/// Whether [value] is a finite number within ±[TemplateLimits.maxAbsNumber].
bool isBoundedNumber(Object? value) =>
    value is num &&
    value.isFinite &&
    value.abs() <= TemplateLimits.maxAbsNumber;

/// Whether [value] is a non-blank string of at most [max] UTF-16 code units.
bool isText(Object? value, int max) =>
    value is String && !_blank.hasMatch(value) && value.length <= max;

const _topLevelKeys = [
  'templateId',
  'version',
  'title',
  'assetType',
  'questions',
  'rules',
  'requiredPhotos',
  'reinspectionDays',
];
const _questionKeys = ['id', 'type', 'prompt', 'required'];
const _questionTypeKeys = {
  'yes_no': <String>[],
  'choice': ['options'],
  'number': ['min', 'max', 'unit'],
  'text': <String>[],
};
const _ruleKeys = ['id', 'when', 'severity', 'action'];
const _whenKeys = ['questionId', 'operator', 'value'];
const _dayKeys = ['pass', 'minor', 'major', 'critical'];

/// Checks a template version's JSON and returns every issue, sorted by path
/// then code. An empty list means [TemplateVersion.fromJson] will succeed.
List<TemplateIssue> validateTemplateJson(Object? json) {
  final issues = _Issues();
  if (json is! Map<String, Object?>) {
    issues.add('invalid_type', r'$');
    return issues.sorted;
  }
  issues.checkKeys(json, _topLevelKeys, _topLevelKeys, '');

  final templateId = json['templateId'];
  if (json.containsKey('templateId')) {
    if (templateId is! String) {
      issues.add('invalid_type', 'templateId');
    } else if (!templateIdPattern.hasMatch(templateId)) {
      issues.add('invalid_id', 'templateId');
    }
  }

  final version = json['version'];
  if (json.containsKey('version')) {
    if (version is! num) {
      issues.add('invalid_type', 'version');
    } else if (!isJsonInteger(version) ||
        version < 1 ||
        version > TemplateLimits.maxVersion) {
      issues.add('invalid_version', 'version');
    }
  }

  if (json.containsKey('title')) {
    issues.checkText(json['title'], TemplateLimits.maxTitle, 'title');
  }

  final assetType = json['assetType'];
  if (json.containsKey('assetType')) {
    if (assetType is! String) {
      issues.add('invalid_type', 'assetType');
    } else if (!itemIdPattern.hasMatch(assetType)) {
      issues.add('invalid_id', 'assetType');
    }
  }

  // Questions that are usable as rule and photo targets: valid ID (first
  // occurrence wins) and a known type.
  final questions = <String, _QuestionInfo>{};
  if (json.containsKey('questions')) {
    final list = json['questions'];
    if (list is! List<Object?>) {
      issues.add('invalid_type', 'questions');
    } else {
      if (list.isEmpty) issues.add('too_few', 'questions');
      if (list.length > TemplateLimits.maxQuestions) {
        issues.add('too_many', 'questions');
      }
      final seen = <String>{};
      for (var i = 0; i < list.length; i++) {
        final info = _checkQuestion(list[i], 'questions[$i]', seen, issues);
        if (info != null && !questions.containsKey(info.id)) {
          questions[info.id] = info;
        }
      }
    }
  }

  if (json.containsKey('rules')) {
    final list = json['rules'];
    if (list is! List<Object?>) {
      issues.add('invalid_type', 'rules');
    } else {
      if (list.length > TemplateLimits.maxRules) {
        issues.add('too_many', 'rules');
      }
      final seen = <String>{};
      for (var i = 0; i < list.length; i++) {
        _checkRule(list[i], 'rules[$i]', seen, questions, issues);
      }
    }
  }

  if (json.containsKey('requiredPhotos')) {
    final list = json['requiredPhotos'];
    if (list is! List<Object?>) {
      issues.add('invalid_type', 'requiredPhotos');
    } else {
      final seen = <String>{};
      for (var i = 0; i < list.length; i++) {
        final id = list[i];
        final path = 'requiredPhotos[$i]';
        if (id is! String) {
          issues.add('invalid_type', path);
        } else if (!questions.containsKey(id)) {
          issues.add('unknown_question', path);
        } else if (!seen.add(id)) {
          issues.add('duplicate_id', path);
        }
      }
    }
  }

  if (json.containsKey('reinspectionDays')) {
    _checkDays(json['reinspectionDays'], issues);
  }

  return issues.sorted;
}

final class _QuestionInfo {
  _QuestionInfo(this.id, this.type, this.optionIds);

  final String id;
  final QuestionType type;
  final Set<String> optionIds;
}

_QuestionInfo? _checkQuestion(
  Object? json,
  String path,
  Set<String> seenIds,
  _Issues issues,
) {
  if (json is! Map<String, Object?>) {
    issues.add('invalid_type', path);
    return null;
  }

  final rawType = json['type'];
  QuestionType? type;
  if (!json.containsKey('type')) {
    // Reported by checkKeys below.
  } else if (rawType is! String) {
    issues.add('invalid_type', '$path.type');
  } else if (!_questionTypeKeys.containsKey(rawType)) {
    issues.add('unknown_question_type', '$path.type');
  } else {
    type = QuestionType.fromWire(rawType);
  }
  // With an unknown type, accept any type-specific key rather than guess.
  final optional = type == null
      ? _questionTypeKeys.values.expand((keys) => keys).toList()
      : _questionTypeKeys[type.wireName]!;
  issues.checkKeys(json, _questionKeys, [..._questionKeys, ...optional], path);

  String? id;
  if (json.containsKey('id')) {
    final rawId = json['id'];
    if (rawId is! String) {
      issues.add('invalid_type', '$path.id');
    } else if (!itemIdPattern.hasMatch(rawId)) {
      issues.add('invalid_id', '$path.id');
    } else if (!seenIds.add(rawId)) {
      issues.add('duplicate_id', '$path.id');
    } else {
      id = rawId;
    }
  }

  if (json.containsKey('prompt')) {
    issues.checkText(json['prompt'], TemplateLimits.maxPrompt, '$path.prompt');
  }
  if (json.containsKey('required') && json['required'] is! bool) {
    issues.add('invalid_type', '$path.required');
  }

  final optionIds = <String>{};
  if (type == QuestionType.choice && json.containsKey('options')) {
    final options = json['options'];
    if (options is! List<Object?>) {
      issues.add('invalid_type', '$path.options');
    } else {
      if (options.length < TemplateLimits.minOptions) {
        issues.add('too_few', '$path.options');
      }
      if (options.length > TemplateLimits.maxOptions) {
        issues.add('too_many', '$path.options');
      }
      for (var i = 0; i < options.length; i++) {
        final option = options[i];
        final optionPath = '$path.options[$i]';
        if (option is! Map<String, Object?>) {
          issues.add('invalid_type', optionPath);
          continue;
        }
        issues.checkKeys(option, ['id', 'label'], ['id', 'label'], optionPath);
        if (option.containsKey('id')) {
          final optionId = option['id'];
          if (optionId is! String) {
            issues.add('invalid_type', '$optionPath.id');
          } else if (!itemIdPattern.hasMatch(optionId)) {
            issues.add('invalid_id', '$optionPath.id');
          } else if (!optionIds.add(optionId)) {
            issues.add('duplicate_id', '$optionPath.id');
          }
        }
        if (option.containsKey('label')) {
          issues.checkText(
            option['label'],
            TemplateLimits.maxLabel,
            '$optionPath.label',
          );
        }
      }
    }
  }

  if (type == QuestionType.number) {
    for (final key in const ['min', 'max']) {
      if (json.containsKey(key) && !isBoundedNumber(json[key])) {
        issues.add(
          json[key] is num ? 'invalid_value' : 'invalid_type',
          '$path.$key',
        );
      }
    }
    final min = json['min'];
    final max = json['max'];
    if (isBoundedNumber(min) &&
        isBoundedNumber(max) &&
        (min! as num) > (max! as num)) {
      issues.add('invalid_bounds', path);
    }
    if (json.containsKey('unit')) {
      issues.checkText(json['unit'], TemplateLimits.maxUnit, '$path.unit');
    }
  }

  return id == null || type == null ? null : _QuestionInfo(id, type, optionIds);
}

void _checkRule(
  Object? json,
  String path,
  Set<String> seenIds,
  Map<String, _QuestionInfo> questions,
  _Issues issues,
) {
  if (json is! Map<String, Object?>) {
    issues.add('invalid_type', path);
    return;
  }
  issues.checkKeys(json, _ruleKeys, _ruleKeys, path);

  if (json.containsKey('id')) {
    final id = json['id'];
    if (id is! String) {
      issues.add('invalid_type', '$path.id');
    } else if (!itemIdPattern.hasMatch(id)) {
      issues.add('invalid_id', '$path.id');
    } else if (!seenIds.add(id)) {
      issues.add('duplicate_id', '$path.id');
    }
  }

  if (json.containsKey('severity')) {
    final severity = json['severity'];
    if (severity is! String) {
      issues.add('invalid_type', '$path.severity');
    } else if (!Severity.values.any((s) => s.wireName == severity)) {
      issues.add('unknown_severity', '$path.severity');
    }
  }

  if (json.containsKey('action')) {
    issues.checkText(json['action'], TemplateLimits.maxAction, '$path.action');
  }

  if (!json.containsKey('when')) return;
  final when = json['when'];
  final whenPath = '$path.when';
  if (when is! Map<String, Object?>) {
    issues.add('invalid_type', whenPath);
    return;
  }
  issues.checkKeys(when, _whenKeys, _whenKeys, whenPath);

  _QuestionInfo? question;
  if (when.containsKey('questionId')) {
    final questionId = when['questionId'];
    if (questionId is! String) {
      issues.add('invalid_type', '$whenPath.questionId');
    } else {
      question = questions[questionId];
      if (question == null) {
        issues.add('unknown_question', '$whenPath.questionId');
      }
    }
  }

  RuleOperator? operator;
  if (when.containsKey('operator')) {
    final rawOperator = when['operator'];
    if (rawOperator is! String) {
      issues.add('invalid_type', '$whenPath.operator');
    } else if (!RuleOperator.values.any((o) => o.wireName == rawOperator)) {
      issues.add('unknown_operator', '$whenPath.operator');
    } else {
      operator = RuleOperator.fromWire(rawOperator);
      if (question != null && !question.type.operators.contains(operator)) {
        issues.add('operator_not_allowed', '$whenPath.operator');
        operator = null;
      }
    }
  }

  // The value can only be judged against a known question and operator.
  if (question == null || operator == null || !when.containsKey('value')) {
    return;
  }
  final value = when['value'];
  final valuePath = '$whenPath.value';
  switch (question.type) {
    case QuestionType.yesNo:
      if (value is! bool) issues.add('invalid_value', valuePath);
    case QuestionType.number:
      if (!isBoundedNumber(value)) issues.add('invalid_value', valuePath);
    case QuestionType.choice:
      if (operator == RuleOperator.isIn || operator == RuleOperator.notIn) {
        if (value is! List<Object?> || value.isEmpty) {
          issues.add('invalid_value', valuePath);
          return;
        }
        final seen = <String>{};
        for (var i = 0; i < value.length; i++) {
          final item = value[i];
          if (item is! String) {
            issues.add('invalid_value', '$valuePath[$i]');
          } else if (!question.optionIds.contains(item)) {
            issues.add('unknown_option', '$valuePath[$i]');
          } else if (!seen.add(item)) {
            issues.add('duplicate_id', '$valuePath[$i]');
          }
        }
      } else if (value is! String) {
        issues.add('invalid_value', valuePath);
      } else if (!question.optionIds.contains(value)) {
        issues.add('unknown_option', valuePath);
      }
    case QuestionType.text:
      // No operator is allowed for text, so this is unreachable.
      break;
  }
}

void _checkDays(Object? json, _Issues issues) {
  const path = 'reinspectionDays';
  if (json is! Map<String, Object?>) {
    issues.add('invalid_type', path);
    return;
  }
  issues.checkKeys(json, _dayKeys, _dayKeys, path);
  final days = <int>[];
  for (final key in _dayKeys) {
    if (!json.containsKey(key)) continue;
    final value = json[key];
    if (value is! num) {
      issues.add('invalid_type', '$path.$key');
    } else if (!isJsonInteger(value) ||
        value < 1 ||
        value > TemplateLimits.maxDays) {
      issues.add('invalid_days', '$path.$key');
    } else {
      days.add(value.toInt());
    }
  }
  // Worse findings must not wait longer: pass ≥ minor ≥ major ≥ critical.
  if (days.length == _dayKeys.length) {
    for (var i = 1; i < days.length; i++) {
      if (days[i] > days[i - 1]) {
        issues.add('days_out_of_order', path);
        break;
      }
    }
  }
}

final class _Issues {
  final List<TemplateIssue> _list = [];

  void add(String code, String path) => _list.add(TemplateIssue(code, path));

  /// Reports required keys that are missing and keys outside [allowed].
  void checkKeys(
    Map<String, Object?> json,
    List<String> required,
    List<String> allowed,
    String path,
  ) {
    String at(String key) => path.isEmpty ? key : '$path.$key';
    for (final key in required) {
      if (!json.containsKey(key)) add('missing_field', at(key));
    }
    for (final key in json.keys) {
      if (!allowed.contains(key)) add('unknown_field', at(key));
    }
  }

  void checkText(Object? value, int max, String path) {
    if (value is! String) {
      add('invalid_type', path);
    } else if (!isText(value, max)) {
      add('invalid_text', path);
    }
  }

  List<TemplateIssue> get sorted => List.unmodifiable(_list..sort());
}
