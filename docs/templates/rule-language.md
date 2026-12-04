# Checklist templates: rule language and re-inspection dates

A checklist template describes one type of inspection: its questions, the photos it needs and the rules that turn answers into a result. Admins write templates in the console (**Checklist templates**); technicians run them in the mobile app.

All examples are synthetic. The full shared examples are in [`fixtures/scoring-golden/templates/`](../../fixtures/scoring-golden/templates/).

## Versions are immutable

- A template is stored as `orgs/{orgId}/templates/{templateId}` (title, asset type, latest version) with one document per version under `versions/{n}`.
- Versions are numbered 1, 2, 3… without gaps. **A published version never changes.** Editing a template in the console publishes its next version; earlier versions stay readable.
- An inspection records the version it was assigned with and is always scored with that version, so a later edit never changes a finished result.
- Only the admin-only `publishTemplateVersion` callable writes templates. The Firestore rules refuse every client write, admins included (see the [role matrix](../security/role-matrix.md)). The callable:
  - takes the org from the caller's token, never from the payload;
  - validates the version with the authoritative TypeScript validator (`functions/src/scoring/template.ts`), the same rules the console checks as you type;
  - requires `baseVersion` = the latest version the edit started from, and `version` = `baseVersion + 1`;
  - refuses with `details.reason`:

| Reason | When | Console shows |
|---|---|---|
| `invalid_template` | The validator found problems (`details.issues`, each `{code, path}`) | Every problem in words |
| `wrong_version` | `version` ≠ `baseVersion + 1` | Version must follow the latest |
| `stale_version` | Someone published after this edit started (`details.latestVersion`) | Offer to load the newer version |
| `unchanged` | The content equals the latest version | Change something first |

The new version and the template summary are written in one Firestore transaction; the version document is *created*, so an existing version can never be overwritten even by a retry. Of several admins publishing from the same base at once, exactly one succeeds and the others get `stale_version`.

## Template version fields

| Field | Rules |
|---|---|
| `templateId` | Lowercase slug, 3–40 characters (`extinguisher-quarterly`). Fixed after version 1. |
| `version` | Whole number, 1–9999 |
| `title` | Non-blank, ≤ 120 characters |
| `assetType` | `lower_snake_case` ID, e.g. `fire_extinguisher` |
| `questions` | 1–200 questions with unique IDs |
| `rules` | 0–200 rules with unique IDs |
| `requiredPhotos` | Question IDs that need at least one accepted photo (no repeats) |
| `reinspectionDays` | `{pass, minor, major, critical}`, see below |

Unknown fields are refused, so a typo such as `"requried": true` is reported instead of ignored.

### Questions

| `type` | Answer | Extra fields |
|---|---|---|
| `yes_no` | `true` or `false` | – |
| `choice` | One option ID | `options`: 2–50 `{id, label}` with unique IDs |
| `number` | A number within ±1,000,000,000 | optional `min`, `max` (inclusive, `min` ≤ `max`), `unit` (≤ 16 characters) |
| `text` | Text up to 2,000 characters | – (never scored) |

Every question has an `id` (`lower_snake_case`), a `prompt` (≤ 300 characters) and `required` (`true` makes the inspection `incomplete` until it is answered). An answer of the wrong kind, a number outside `min`/`max` or an unknown option is ignored and listed as an invalid answer.

## The rule language

A rule describes a **failure**:

```json
{ "id": "low_pressure",
  "when": { "questionId": "pressure_bar", "operator": "lt", "value": 8 },
  "severity": "critical",
  "action": "Take out of service and recharge" }
```

The rule **fails when `when` is true** for the answer to `questionId`. Read it as "if the pressure is below 8 bar, that is a critical failure; take it out of service and recharge".

Operators allowed per question type:

| Question type | Operators | `value` |
|---|---|---|
| `yes_no` | `eq`, `neq` | `true` or `false` |
| `choice` | `eq`, `neq` | one option ID of that question |
| `choice` | `in`, `not_in` | a non-empty list of distinct option IDs |
| `number` | `eq`, `neq`, `lt`, `lte`, `gt`, `gte` | a number within ±1,000,000,000 |
| `text` | none | – |

- Numbers compare by value: `2` equals `2.0`. Limits are as written: `lt 8` fails at 7.9 and passes at 8; use `lte` to include the limit.
- A rule whose question has no valid answer is **skipped**, not failed. Use `required: true` to make sure the question is answered. `neq true` on an optional yes/no question fails only when it is answered `false`.
- Several rules may test one question (for example `low_pressure` with `lt 8` and `high_pressure` with `gt 18`).
- `severity` is `minor`, `major` or `critical`; `action` (≤ 200 characters) tells the technician or client what to do. AI report drafts may only recommend actions taken from the template.

## Result

1. A required answer or a required photo is missing → **`incomplete`** (no result date; the inspection cannot be submitted).
2. Otherwise any failed `critical` rule → **`fail`**.
3. Otherwise any failed rule → **`pass_with_findings`**.
4. Otherwise → **`pass`**.

The score shown next to the result is `passed / evaluated` rules; skipped rules do not count.

## Re-inspection date policy

```json
"reinspectionDays": { "pass": 90, "minor": 60, "major": 30, "critical": 7 }
```

- The next inspection is due on the **completion date plus the days for the worst failed severity**, or `pass` when nothing failed. One critical failure among minor ones uses `critical`.
- Each value is a whole number from 1 to 3650, and they must not grow with severity: `pass ≥ minor ≥ major ≥ critical`. A worse result never gets a later date.
- The completion date is the **calendar date in the org's timezone** (the org's IANA `timezone`, e.g. `Europe/Madrid`), not the UTC date. An inspection completed at 00:30 on 1 April in Madrid (22:30 UTC on 31 March) counts from 1 April.
- Days are calendar days, so daylight-saving changes never shift the date, and the date carries across month and year ends and leap days as on a calendar (30 days after 2028-02-15 is 2028-03-16).
- `incomplete` inspections have no due date.

The authoritative date is computed by Cloud Functions (`localDateIn` + `addDays` in `functions/src/scoring/`); the device shows the same calculation as a preview. Both are checked against the shared golden fixtures.

## Console editor

The editor works on the version's JSON in the field order above:

- **New template** starts from a small valid example (version 1); **Edit as vN** loads the latest version renumbered to the next one.
- Every change is checked with the shared validator. Problems are listed in words with their place, e.g. "Rule 2, condition, question: refers to a question that does not exist", and **Publish** stays disabled until there are none.
- When the draft is valid, a summary shows the number of questions and rules by severity, the required photos and the re-inspection days.
- If someone published meanwhile, the editor says so and offers to load the newer version (your edits are replaced, so copy anything you want to keep first).
