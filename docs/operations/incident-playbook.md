# Incident playbook

What to do when something goes wrong with FieldProof in staging (and,
later, production). Staging holds synthetic data only, so a staging
incident is also the rehearsal for a real one.

## Roles

| Role | Does |
|---|---|
| Incident lead | opens the record, decides, keeps the timeline; one person at a time |
| Operator | runs the commands below; a second person reviews any data change |
| Contact for orgs | tells affected org admins what happened and what they need to do |

## First 30 minutes

1. **Open a record** (date, who noticed, what was seen, time in UTC).
   Every later step adds a line with its time.
2. **Classify:**

   | Class | Examples |
   |---|---|
   | Data exposure | a rule lets a user read another org's or client's data; a token or key leaked |
   | Data loss or corruption | documents deleted or overwritten, photos missing, wrong scores stored |
   | Abuse | scripted writes, runaway AI or function costs, photo floods |
   | Outage | functions failing, sign-in down, sync stuck |

3. **Contain** with the smallest step that stops the harm:

   | Situation | Containment |
   |---|---|
   | A rule is too open | roll back the rules release in the Firebase console ([staging runbook → Rollback](staging.md#rollback)) |
   | A function misbehaves | redeploy the previous source, or stop it (max instances 0) |
   | An account is compromised | disable the user in Auth and revoke its refresh tokens (`admin.auth().revokeRefreshTokens(uid)`); ID tokens stop working within an hour |
   | A role was granted wrongly | `setUserRole` to the right role (or `client_viewer` with no client) and revoke tokens |
   | AI cost or abuse | set `FIELDPROOF_AI_DAILY_DRAFT_LIMIT=0` or `FIELDPROOF_AI_PROVIDER=off` and redeploy functions; supervisors write reports by hand |
   | Scripted clients | enforce App Check ([staging runbook → App Check](staging.md#app-check)) once the apps send tokens |
   | A service-account key or CI identity leaked | disable the service account, then review its audit log |

   Devices keep working offline during containment; their queues retry
   once the backend answers again.

4. **Preserve evidence** before changing data: Cloud Audit Logs and
   function logs for the window, the rules release history, and an export
   of the affected documents (`gcloud firestore export … --collection-ids`).
   Logs never contain note text, answers or photo content by design; they
   carry IDs, codes and error classes.

## Recover

- Data loss or corruption: follow [backup and restore](backup-and-restore.md)
  — restore into a new database, compare, then copy back.
- Inspection state that looks wrong: inspections are rebuilt from their
  event log, so a new event or a fold redelivery recomputes them; events
  themselves are never edited.
- Approved reports: compare the PDF's SHA-256 with `pdfSha256` on the
  report; a mismatch means the file, not the report, was changed.

## Tell people

- Data exposure of real personal data: the org (data controller) must be
  told without undue delay so they can meet their own duties, e.g. the
  72-hour notice to the supervisory authority under GDPR art. 33. The
  record lists which orgs, which collections and which time window.
- Other classes: tell affected org admins what failed, what they should
  redo (for example resubmit an inspection), and when it was fixed.

## Close

Within a week: a short write-up (timeline, cause, what contained it, what
we change), a test that would have caught it (rules test, callable audit
row, abuse case), and updates to the [threat model](../security/threat-model.md)
and this playbook.

## Drills

| Drill | How | Last run |
|---|---|---|
| Restore | `npm run rehearse:restore` (emulators, every CI run); staging procedure in [backup and restore](backup-and-restore.md) | emulators 2026-12-15; staging not yet |
| Rules rollback | publish a previous release in the console, then redeploy `main` | not yet (staging not applied) |
| Direct-write abuse | `tests/rules/direct-rest.test.ts` (every CI run) | 2026-12-15 |
