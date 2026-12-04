import 'template_validation.dart';

/// A [TemplateIssue] in words an admin can act on, e.g.
/// "Rule 2, condition, question: refers to a question that does not exist".
String describeTemplateIssue(TemplateIssue issue) =>
    '${describeTemplatePath(issue.path)}: '
    '${templateIssueMessages[issue.code] ?? issue.code}';

/// A validator path such as `questions[2].options[0].id` as
/// "Question 3, option 1, ID". `$` is the whole template.
String describeTemplatePath(String path) {
  if (path == r'$') return 'Template';
  final parts = <String>[];
  for (final segment in path.split('.')) {
    final match = _segment.firstMatch(segment);
    if (match == null) {
      parts.add(segment);
      continue;
    }
    final name = match.group(1)!;
    final label = _labels[name] ?? name;
    final index = match.group(2);
    parts.add(index == null ? label : '$label ${int.parse(index) + 1}');
  }
  final text = parts.join(', ');
  return text[0].toUpperCase() + text.substring(1);
}

final RegExp _segment = RegExp(r'^([A-Za-z_]+)(?:\[(\d+)\])?$');

const _labels = {
  'templateId': 'template ID',
  'version': 'version',
  'title': 'title',
  'assetType': 'asset type',
  'questions': 'question',
  'options': 'option',
  'rules': 'rule',
  'requiredPhotos': 'required photo',
  'reinspectionDays': 're-inspection days',
  'when': 'condition',
  'questionId': 'question',
  'operator': 'operator',
  'value': 'value',
  'severity': 'severity',
  'action': 'action',
  'id': 'ID',
  'type': 'type',
  'prompt': 'prompt',
  'required': 'required',
  'label': 'label',
  'min': 'minimum',
  'max': 'maximum',
  'unit': 'unit',
  'pass': 'pass',
  'minor': 'minor',
  'major': 'major',
  'critical': 'critical',
};

/// One phrase per issue code of [validateTemplateJson].
const templateIssueMessages = {
  'invalid_type': 'has the wrong kind of value',
  'missing_field': 'is missing',
  'unknown_field': 'is not a template field',
  'invalid_id':
      'is not a valid ID (template IDs: lowercase-with-dashes, 3–40 '
      'characters; other IDs: lower_snake_case, up to 40 characters)',
  'invalid_version': 'must be a whole number from 1 to 9999',
  'invalid_text': 'must be non-blank text within the length limit',
  'too_few': 'has too few entries',
  'too_many': 'has too many entries',
  'duplicate_id': 'reuses an ID that is already taken',
  'unknown_question_type': 'must be one of yes_no, choice, number or text',
  'invalid_bounds':
      'must be a number within ±1,000,000,000, and the minimum no larger '
      'than the maximum',
  'unknown_question': 'refers to a question that does not exist',
  'unknown_operator': 'must be one of eq, neq, lt, lte, gt, gte, in or not_in',
  'operator_not_allowed': 'cannot be used with this type of question',
  'invalid_value': "does not fit the question's type and the operator",
  'unknown_option': "is not one of the question's options",
  'unknown_severity': 'must be minor, major or critical',
  'invalid_days': 'must be a whole number of days from 1 to 3650',
  'days_out_of_order':
      'must not grow with severity (pass ≥ minor ≥ major ≥ critical)',
};
