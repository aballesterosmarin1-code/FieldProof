# Scoring golden fixtures

One set of JSON files, run by both scoring engines:

| Engine | Where | Test |
|---|---|---|
| Preview (Dart, offline on the device) | `packages/fieldproof_core/lib/src/templates/` | `packages/fieldproof_core/test/scoring_golden_test.dart` |
| Authoritative (TypeScript, Cloud Functions) | `functions/src/scoring/` | `functions/test/scoring.golden.test.ts` |

Both tests read every `*.json` file in these folders, so a new fixture is picked up by both engines without code changes. The CI job **Scoring parity** runs the two tests side by side; if either engine's output differs from the expected JSON, the build fails. When the engines disagree in production, the TypeScript result wins and the app labels its own result "preview".

## Folders

- `templates/` — valid template versions (`<templateId>-v<version>.json`). Each must validate with no issues and survive a parse → serialize round trip unchanged.
- `cases/` — `{name, description, template, input, expected}` or, for input the engines must refuse, `{…, expectedError}` (`invalid_input` or `invalid_completed_on`). `template` names a file in `templates/` without `.json`.
- `invalid-templates/` — `{name, description, template, expectedIssues}`. `expectedIssues` is the exact list of `{code, path}` both validators return, sorted by path and then code (UTF-16 code-unit order).

## Scoring input and output

Input: `answers` (question ID → value; `null` means unanswered), `photos` (question IDs with at least one accepted photo) and `completedOn` (the completion date in the org's timezone, `YYYY-MM-DD`).

Output fields:

| Field | Meaning |
|---|---|
| `result` | `pass`, `pass_with_findings` (failures, none critical), `fail` (any critical failure) or `incomplete` (a required answer or photo is missing) |
| `highestSeverity` | Worst failed rule (`minor` < `major` < `critical`), or `null` |
| `failedRules` | `{ruleId, questionId, severity, action}` in template rule order |
| `skippedRules` | Rules whose question has no valid answer |
| `missingRequired`, `missingPhotos` | Question IDs in template order |
| `invalidAnswers` | `{questionId, reason}` (`unknown_question`, `invalid_value`), sorted by question ID; these answers are ignored |
| `score` | `{passed, evaluated}` rule counts |
| `reinspectionDue` | `completedOn` plus `reinspectionDays` for the worst severity (or `pass`); `null` while incomplete |

Numbers are compared by value, so `0.0` equals `0`. Free-text questions are never scored. All companies, assets and answers here are synthetic.
