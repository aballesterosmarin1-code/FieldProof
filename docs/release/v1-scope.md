# v1 scope

FieldProof v1 is frozen at release candidate **1.0.0-rc.1** (root `VERSION`). From here until v1.0.0 only fixes, tests, documentation and release work land; new features go to the v1.1 backlog below. The changelog is [CHANGELOG.md](../../CHANGELOG.md), generated from the `--no-ff` merges by `node scripts/changelog.mjs`.

`functions/test/releaseScope.test.ts` keeps this page honest: the two tables between the markers must list exactly the functions `functions/src/index.ts` deploys, and every package version (`package.json`, `functions/package.json`, both lockfiles, all `pubspec.yaml`) must equal `VERSION`, as must the first version heading of `CHANGELOG.md`.

## In v1

The README demo workflow works end to end on the emulators, with these limits stated:

1. An admin publishes a checklist template version; a supervisor assigns an inspection of an asset to one to five technicians.
2. Technicians find the asset by its QR code (typed; camera scanning is not wired up), answer the checklist, add notes, a signature and photos, online or offline.
3. Answers sync as append-only events with client-generated IDs; the fold detects conflicting answers and records them; a supervisor resolves each one.
4. Photos are re-encoded on the server without metadata; rejected photos are explained to the technician.
5. The technician submits; the server scores with the authoritative engine (the app's Dart preview matches it on the golden fixtures).
6. A supervisor requests a report draft (deterministic mock model), reviews and approves it; the approved PDF is locked with its SHA-256 and the inspection is closed.
7. The client viewer of that site's client reads the approved report and verifies the PDF hash.

Access is enforced by Firestore and Storage rules (deny by default, see the [role matrix](../security/role-matrix.md)) and by role checks inside each callable.

### Callables

<!-- callables:start -->
| Callable | Purpose |
|---|---|
| `health` | Liveness check, callable without signing in or App Check |
| `setUserRole` | Admin sets a user's role (and client) in the admin's org |
| `publishTemplateVersion` | Admin publishes the next immutable template version |
| `assignInspection` | Supervisor or admin assigns an inspection, idempotent per key |
| `submitInspection` | Assigned technician submits; authoritative score |
| `resolveConflict` | Supervisor or admin chooses the answer of a conflict |
| `requestReportDraft` | Supervisor or admin asks for a validated report draft |
| `reviewReportDraft` | Supervisor or admin approves (as drafted or edited) or rejects a draft |
| `approveReport` | Supervisor or admin turns an approved draft into the locked PDF report |
<!-- callables:end -->

### Triggers

<!-- triggers:start -->
| Trigger | Purpose |
|---|---|
| `onEventCreated` | Folds an inspection's event log after each new answer event |
| `onPhotoUploaded` | Checks, re-encodes and records each uploaded photo |
<!-- triggers:end -->

### Demo data

`npm run demo:reset` (emulators running) clears the Auth, Firestore and Storage emulators, then creates the demo accounts, the synthetic orgs/sites/assets, publishes the "Quarterly fire extinguisher check" as Ana (admin) and assigns one inspection in Harbor Building C to Luis and Mara as Priya (supervisor), all through the real callables. `npm run demo:seed` does the same without clearing and is safe to repeat. Both refuse non-loopback hosts and projects not named `demo-…`. See [setup](../setup.md#demo-reset).

## Not in v1 (v1.1 backlog)

| Item | Why it waits |
|---|---|
| Push notifications for assignments and review results | Needs FCM tokens per device and content rules; not built |
| Android internal test build on Play, profiling on a mid-range device | The release workflow, signing and Play upload exist ([publishing](publishing.md)) but have never run: no Android SDK in the build environment, no Play account |
| Hosted staging, web console and public demo | Terraform (incl. Hosting site, uptime checks and alerts) and the deploy workflow exist and are tested, but have never been applied (no cloud account) |
| App Check enforced in staging | Enforcement works (tested), but the apps don't activate App Check yet |
| Real report model (hosted or local) | Only the deterministic mock exists; the model boundary is a plain interface |
| Measured report-draft evaluation on 50 inspections | Not run |
| Photo tag suggestions and tag taxonomy | Not built |
| Camera QR scanning | The typed code works; the camera only needs to hand its text to the same lookup |
| Sweeper for unprocessed uploads (7-day retention) | Cloud Storage lifecycle rules can't select the upload paths; needs a scheduled function |
| Dependency and secret scanning in CI | Not added |
| Onboarding, empty states and outdoor (high-contrast) theme polish | Not done |

## Release steps

1. Merge the session branch with `--no-ff`, run `node scripts/changelog.mjs` and `git commit --amend --no-edit -- CHANGELOG.md` before pushing, so the merge commit itself carries the changelog (a changelog can't list the commit it is written in; on a branch the generator lists that branch's commits under "Not merged yet").
2. Tag the release candidate on that commit: `git tag -a v1.0.0-rc.1 -m "FieldProof 1.0.0-rc.1"`.
3. For v1.0.0: set `VERSION` and the package versions to `1.0.0` (the release test fails until they agree), regenerate the changelog, tag `v1.0.0`.
