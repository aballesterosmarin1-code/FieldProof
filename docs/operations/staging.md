# Staging project: setup, deployment and rollback

Staging is a real Firebase project separate from the emulators
(`demo-fieldproof`) and from any later demo project. Everything in it is
synthetic data: the [photo policy](../photos/policy.md) applies (no people,
no real sites).

| Piece | Where |
|---|---|
| Project, Firestore, photo bucket, Auth, apps, App Check, budget, service accounts, CI identity | `infra/staging/` (Terraform) |
| Firestore + Storage rules, indexes, functions, web console (Hosting) | `.github/workflows/staging-deploy.yml` (manual) |
| Android internal test build, uptime checks and alerts | [Publishing](../release/publishing.md) |
| Per-project function settings | `functions/.env.staging` |
| Firebase CLI alias + Storage deploy target | `.firebaserc` (`staging`, target `photos`) |

**Status:** the configuration is checked in CI (`terraform validate`,
`terraform test` with mocked providers) but has not been applied to a real
Google Cloud account yet. The IAM role lists below are the expected minimum
and get confirmed on the first apply and deploy; anything added there is
recorded in this file.

## What Terraform creates

| Resource | Settings | Why |
|---|---|---|
| Project | billing account, `deletion_policy = PREVENT`, no default network | `terraform destroy` cannot take the data with it |
| APIs | Firebase, Firestore, Storage, Functions 2nd gen (Run, Build, Artifact Registry, Eventarc, Pub/Sub), App Check (Play Integrity, reCAPTCHA Enterprise), budgets, IAM/STS | everything the deploy and the apps touch |
| Auth (Identity Platform) | e-mail + password only, **self sign-up and self deletion off**, authorized domains = hosting domains + `console_domains` | accounts are created by an operator, as in the emulators |
| Firestore `(default)` | `europe-west1`, delete protection, point-in-time recovery (7 days), daily backups kept `backup_retention_days` (14) | restore rehearsal (roadmap week 12) |
| Photo bucket `<project>-photos` | `EUROPE-WEST1`, uniform access, public access prevention, soft delete 7 days, abort incomplete uploads after 1 day; linked to Firebase | private photo storage; deleted photos restorable for a week |
| Android + web apps | Play Integrity (Android), reCAPTCHA Enterprise score key (console) | App Check attestation |
| App Check for Firestore and Storage | `app_check_enforcement`, default **UNENFORCED** | monitoring first, see below |
| Budget | `budget_amount` `budget_currency` a month (default 25 EUR), alerts at 50 / 90 / 100 % of actual spend and 100 % of forecast, to `budget_alert_emails` and the billing admins | early warning |
| `fieldproof-functions` service account | Firestore user, Firebase Auth admin, log writer, Eventarc receiver, Run invoker; `storage.objectAdmin` **on the photo bucket only** | the functions no longer run as the default compute account (Editor) |
| `fieldproof-deployer` service account | Functions developer, Firebase viewer, Rules admin, Storage-for-Firebase viewer, Datastore index admin, Service Usage consumer, Artifact Registry reader; actAs the runtime account | CI deploys, nothing else |
| Workload Identity pool `github` | accepts only tokens with `repository = github_repository`, `ref = deploy_ref` (main) and `environment = staging` | no key file; other branches and forks get nothing |
| Storage service agent | `pubsub.publisher` | Storage triggers; the CLI would otherwise try to grant it during a deploy |

Budgets only notify. The hard cost limits are `maxInstances: 10` on every
function (`functions/src/index.ts`) and the photo size and pixel limits.

## First setup

Needs an operator with Owner on the billing account (or Billing Account
Administrator) and permission to create projects.

1. Create a state bucket once (versioned, in the same region):
   `gcloud storage buckets create gs://<state bucket> --location=europe-west1 --uniform-bucket-level-access`
   and `gcloud storage buckets update gs://<state bucket> --versioning`.
2. `cd infra/staging`, copy `terraform.tfvars.example` to `terraform.tfvars`
   and fill it in. Project IDs are global: if `fieldproof-staging` is taken,
   pick another and change it in **three** places that a test keeps in step:
   `variables.tf` default (or `project_id` in tfvars), `.firebaserc`
   (`projects.staging` and the `targets` key) and `functions/.env.staging`.
3. `terraform init -backend-config="bucket=<state bucket>"`, `terraform plan`,
   `terraform apply`.
4. `terraform output github_variables` → create the GitHub environment
   `staging` (Settings → Environments) with variables `STAGING_PROJECT_ID`,
   `STAGING_WIF_PROVIDER`, `STAGING_DEPLOYER_SA`. Restrict the environment
   to the `main` branch and add required reviewers.
5. Check `terraform output photo_bucket` and `functions_service_account`
   against `functions/.env.staging`.
6. Run **Deploy staging** (Actions → Deploy staging → Run workflow on
   `main`). If the first functions deploy reports a missing Artifact
   Registry cleanup policy, set it once by hand:
   `npx firebase functions:artifacts:setpolicy --project staging`.
7. Create the first admin with the Admin SDK (threat model: manual
   operator step), then use `setUserRole` from the console for everyone
   else.

## Deploying

Only through the workflow, only from `main`:

1. CI is green on the commit.
2. Actions → **Deploy staging** → Run workflow. Choose what to deploy:
   everything, everything but the console, rules + indexes only, functions
   only, or the console only (`hosting:console`).
3. The job checks the environment variables against `.firebaserc`, runs
   `npm run check` in `functions/` and every rules test on the emulators,
   then deploys with `firebase deploy --project staging --only …`, calls
   the `health` callable (must answer `status: ok`, `emulator: false`) and
   writes the commit SHA into the run summary.

The run summary is the deploy log: to know what is live, open the newest
successful run.

### Releasing rules changes

Rules are the authorization layer, so a rules change ships on its own run
(`firestore:rules,firestore:indexes,storage`) before any functions or app
change that depends on it, never in the same run as an unrelated function
change.

1. The change has rules tests, and the [role matrix](../security/role-matrix.md)
   test is green.
2. Deploy rules only.
3. Check in the console (Firestore → Rules, Storage → Rules) that the new
   release is active, and watch denied requests in Monitoring for 15 minutes.
4. Then deploy the functions or apps that rely on it.

Index changes build in the background; queries that need a new index fail
until it is ready (Firestore → Indexes shows the state).

## Rollback

| What broke | Roll back by | Notes |
|---|---|---|
| Firestore or Storage rules | Firebase console → Rules → history → select the previous release → **Publish**. Then revert the commit on `main` and redeploy rules so the repository matches. | Immediate, no redeploy needed. |
| A function | Revert the commit on `main`, run the workflow with `functions`. | Functions are not versioned by Firebase; the previous source is the rollback. Events written meanwhile are folded again by the next event (the fold is rebuilt from the whole log). |
| A function that must stop now | `gcloud functions delete <name> --region europe-west1 --project <project>` or set its max instances to 0 in Cloud Run; redeploy from `main` afterwards. | Callables then fail; apps keep working offline and their queues retry. |
| An index | Redeploy the previous `firestore.indexes.json`. | A deploy without `--force` does not delete indexes missing from the file. |
| Data | Point-in-time recovery (last 7 days) or a daily backup restored **into a new database**, then compared before switching. | [Backup and restore](backup-and-restore.md); rehearsed on the emulators in CI, not yet on staging. |
| Infrastructure | `terraform plan` with the previous commit of `infra/staging`; state history is in the versioned state bucket. | The project and Firestore refuse deletion by design. |

## App Check

Firestore and Storage start in **UNENFORCED** mode and callables with
`FIELDPROOF_ENFORCE_APP_CHECK=false`: the apps do not activate App Check
yet (release builds reach staging with `FIELDPROOF_FIREBASE=project`, see
[publishing](../release/publishing.md), but send no App Check token). To
enforce:

1. Ship app builds that activate App Check (Play Integrity on Android,
   reCAPTCHA Enterprise with `terraform output console_recaptcha_site_key`
   in the console; debug tokens for developer devices).
2. Watch Firebase console → App Check → metrics until verified requests are
   close to 100 %.
3. `app_check_enforcement = "ENFORCED"` + `terraform apply` (Firestore,
   Storage), and `FIELDPROOF_ENFORCE_APP_CHECK=true` in
   `functions/.env.staging` + functions deploy (callables). The `health`
   callable stays open for deploy checks.

Rolling back is the reverse: set UNENFORCED / `false` and apply / deploy.

`functions/test/callableAudit.test.ts` checks that with the flag on every
callable except `health` answers `401 UNAUTHENTICATED` to a request without
an App Check token before its handler runs.

## AI budget

`FIELDPROOF_AI_DAILY_DRAFT_LIMIT` in `functions/.env.staging` (50) caps the
report-draft model calls each org makes per UTC day; the default is 200 and
0 stops all calls. Every call counts, including ones whose answer is refused
or never arrives; a repeat request that finds a stored draft does not. When
the cap is reached `requestReportDraft` answers `resource-exhausted` with
`reason: "ai_budget_exhausted"`, `limit` and `resetsAt`, and supervisors
write the report by hand. Usage per day is in
`orgs/{org}/ai_usage/{YYYY-MM-DD}` (`reportDraftCalls`).

## Not done yet

- Real apply and first deploy (no cloud account in this environment).
- Android test build: the workflow exists ([publishing](../release/publishing.md))
  but has not run (no Android SDK here, no Play account); no device
  profiling yet (D54).
- Offline walk-through demo on staging and defect triage (D56).
- Sweeper for uploads the photo function never processed (photo policy).
- Assignment push notifications (D51).
