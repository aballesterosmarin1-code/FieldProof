# Report drafts

A supervisor can ask for an AI draft of the report of a **submitted** inspection, edit it and approve or reject it. A draft is never a report on its own: it is labelled `AI draft - supervisor approval required`, only supervisors and admins can read it, and nothing on the inspection changes when one is made or decided. When drafting is off, the model is down or its draft is refused, the supervisor writes the report themselves.

Code: `functions/src/reports/` (callables, facts, validator, model boundary) and `apps/console/lib/reports/` (review page, opened with **Report** on a row of the Submitted queue).

## Flow

1. `requestReportDraft { inspectionId }` (supervisor or admin of the caller's org).
2. The server builds the **facts** from the submitted inspection only (below).
3. The configured model gets fixed instructions (`report-draft.v1`) and the facts as one quoted JSON string.
4. The model's JSON is checked for shape (`parseDraftContent`) and against the facts (`validateDraft`).
5. Valid → stored as `draft` under `orgs/{org}/ai_drafts/{draftId}` for review. Invalid → stored as `invalid` with the issue codes only, never the model's text.
6. `reviewReportDraft { draftId, decision, content?, note? }` approves (as drafted, or with the supervisor's edits) or rejects (reason required). Once per draft.
7. `approveReport { draftId }` turns the approved draft into the inspection's PDF report and locks the inspection; see [approved reports](approved-reports.md).

### Facts

Built by `factsFromSource` from:

- the events of the submitted revision (`submission.revision`, in server order), folded again; events after it are ignored;
- the authoritative scoring that `submitInspection` stored (result, failed rules, re-inspection date) and the completion date;
- the template version (question prompts, option labels, units).

They list every question with its answer in words and the rules it failed, the failed question IDs, the failed rules' actions (`allowedActions`) and the technicians' notes. E-mail addresses become `[email]` and phone-like runs of seven or more digits `[phone]` in notes and text answers; ISO dates are kept. At most 40 notes are passed on (`notesOmitted` counts the rest). `factsDigest` is the SHA-256 of the canonical facts.

### Draft content

| Field | Rule |
|---|---|
| `summary` | 1–1000 characters |
| `findings` | one `{questionId, text}` per failed question, text 1–500 characters |
| `nextSteps` | each exactly one of `allowedActions`, once |
| `limitations` | up to 5, 1–300 characters each |
| `reinspectionDue` | exactly the computed date |

No other fields; no links, markup, backticks, invisible/control characters, line or paragraph separators (U+2028/U+2029) or digits of other scripts, checked as written and after NFKC (full-width `＜b＞` or `ｈｔｔｐｓ:` count). Ordinary line breaks and accented letters are fine.

`functions/test/reportAbuse.test.ts` covers disguised contradictions, other date spellings and technician notes or text answers that try to steer the model (they reach it only as quoted JSON data, never change the scoring facts, and a draft that follows them is refused).

## Validator issues

Each issue is `{code, path, ref?}`, sorted by path then code. The console explains every code in plain words.

| Code | Meaning |
|---|---|
| `invalid_shape`, `unexpected_field`, `too_long`, `too_many`, `unsafe_text` | Not a well-formed draft |
| `unknown_question` | A finding names a question that does not exist |
| `question_not_failed` | A finding describes a question that did not fail |
| `duplicate_question` | Two findings for one question |
| `missing_finding` | A failed question has no finding (`ref` = question) |
| `action_not_allowed` | A next step is not an action of a failed rule |
| `duplicate_action` | A next step is listed twice |
| `reinspection_mismatch` | `reinspectionDue` differs from the computed date |
| `date_not_in_facts` | The text mentions a date other than the completion or re-inspection date, or any date not written `YYYY-MM-DD` (`21/12/2026`, `2026.12.21`, `Dec 14th`, `21 December`, `March 2027`) |
| `severity_not_in_results` | The text says *minor*, *major* or *critical* but no failed rule has that severity |
| `contradicts_result` | The wording contradicts the result (below) |

### Contradiction check

A conservative word list, applied to the summary, finding texts and limitations after NFKC normalization (so full-width look-alikes count) and after removing quoted template text: question prompts anywhere, and a question's answer label only in that question's own finding (an answer label such as *Passed* in the summary is a claim). Notes and text answers are never removed, so copying a note is still a claim.

| Result | Refused words |
|---|---|
| `pass` | fail, fails, failed, failing, failure, failures |
| `pass_with_findings` | the words above, and no findings, no defects, no issues, no problems, all checks passed, fully compliant |
| `fail` | pass, passes, passed, passing, and the clean phrases above |

It refuses some acceptable wording on purpose; the supervisor can always rephrase or write the report by hand.

## Requests and refusals

| Callable | Outcome |
|---|---|
| `requestReportDraft` | `{draftId, status, issues, created}`. Same facts, model and prompt version → same `draftId`; a repeat returns the stored draft with `created: false` and no model call. Invalid drafts get a new `rpt_inv_<ULID>` each time, so asking again calls the model again. |
| `reviewReportDraft` | `{draftId, status, edited, created}`. The same decision repeated by the same person → `created: false`. |

Refusals carry `details.reason`:

| Reason | When |
|---|---|
| `inspection_not_found` | No such inspection in the caller's org |
| `inspection_not_submitted` | The inspection is not `submitted` |
| `facts_unavailable` | The stored result or template cannot be read |
| `ai_disabled` | `FIELDPROOF_AI_PROVIDER=off`; nothing stored |
| `model_unavailable` | The model failed or took longer than 30 s; nothing stored, only the error class is logged |
| `ai_budget_exhausted` | The org used up today's model calls (`FIELDPROOF_AI_DAILY_DRAFT_LIMIT`, UTC days, default 200); `resource-exhausted` with `limit` and `resetsAt`, nothing stored, no model call |
| `draft_not_found` | No such draft in the caller's org |
| `draft_not_pending` | The draft was already decided, or is `invalid` |
| `draft_outdated` | The facts changed since the draft was made |
| `invalid_edit` | The edited content fails the shape or validator checks (`details.issues`) |

Approvals are validated again against freshly built facts, edits included, inside a transaction over the draft and the inspection, so two supervisors cannot both decide and an edit cannot bring in a contradiction.

## Stored draft

`orgs/{org}/ai_drafts/{draftId}`: `inspectionId`, `kind` (`report`), `label`, `status` (`draft`, `invalid`, `approved`, `rejected`), `content` (null when invalid), `issues`, `model`, `promptVersion`, `promptHash`, `factsDigest`, `facts`, `requestedBy`, `tokens`, `latencyMs`, `createdAt`, and after review `decision {decision, by, note, edited, digest, decidedAt}` and `approvedContent`. Read by supervisors and admins only; no client writes (see the [role matrix](../security/role-matrix.md)).

## Provider

`FIELDPROOF_AI_PROVIDER` in `functions/.env.<alias>`:

| Value | Model |
|---|---|
| `mock` (default) | `mock-report@1`: writes the draft the instructions ask for from the facts alone, deterministic, no keys. Used by the emulators and CI. |
| `off` | No drafting; `requestReportDraft` refuses with `ai_disabled`. |

Any other value fails loading the functions. A hosted or local model plugs in behind the same `ReportModel` interface; its output goes through the same validator.

## Tests

- `functions/test/reportDrafts.test.ts`: facts (masking, submitted events only, digest), the mock draft valid for every result, each validator code, request idempotency, roles and orgs, outage, timeout, an injected note the model followed, review edits, rejection, outdated drafts.
- `tests/rules/role-matrix.test.ts`: the `ai_drafts` rows of the role matrix.
- `apps/console/test/report_draft_test.dart`: request, approve as drafted, edits and next steps, refused edits, rejection reason, manual path.
