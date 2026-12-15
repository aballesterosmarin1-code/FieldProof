# Local setup

Everything runs locally on the Firebase Local Emulator Suite. No real Firebase project, paid credentials or model keys are needed, and the project ID `demo-fieldproof` makes the Firebase tools refuse to reach any real resource.

## Requirements

| Tool | Version | Used for |
|---|---|---|
| Flutter | 3.47 or newer (CI pins 3.50.1), Dart 3.13+ | Mobile app, web console, `fieldproof_core` |
| Node.js | 22 | Cloud Functions, Firebase CLI, rules tests |
| Java | 21 | Firestore and Storage emulators |
| Chrome | any recent | Running the web console with `flutter run -d chrome` |

The Firebase CLI is a dev dependency (`firebase-tools`), so `npm install` is enough; no global install is needed. The first emulator start downloads the emulator binaries to `~/.cache/firebase/emulators`.

## First run

```bash
flutter pub get                     # whole Dart workspace (apps + packages)
npm install                         # Firebase CLI and rules test tooling
npm --prefix functions install      # Cloud Functions dependencies
dart run melos run check            # Dart: format check, analyze, tests
npm --prefix functions run check    # Functions: typecheck, tests, build
npm run test:rules                  # Firestore and Storage rules tests, incl. the role matrix
npm run test:auth                   # setUserRole against the Auth emulator
npm run test:conflicts              # scripted second devices, fold and resolver on the Firestore emulator
```

## Emulator workflow

```bash
npm run emulators
```

This builds the functions and starts Auth, Functions, Firestore and Storage. The Emulator UI is at <http://127.0.0.1:4000>.

| Emulator | Address |
|---|---|
| Emulator UI | 127.0.0.1:4000 |
| Auth | 127.0.0.1:9099 |
| Functions | 127.0.0.1:5001 |
| Firestore | 127.0.0.1:8080 |
| Storage | 127.0.0.1:9199 |
| Hub | 127.0.0.1:4400 |

Notes:

- Emulator data is kept in memory and lost when the emulators stop.
- After changing function code, run `npm run functions:build` in another terminal; the Functions emulator reloads the built code.
- Rules files (`firebase/firestore.rules`, `firebase/storage.rules`) reload automatically while the emulators run.
- `npm run test:rules` starts its own Firestore and Storage emulators with `firebase emulators:exec` and stops them afterwards, so stop `npm run emulators` first if the ports are busy.
- To check the functions are up, call the `health` callable:

  ```bash
  curl -s -X POST -H 'content-type: application/json' -d '{"data":{}}' \
    http://127.0.0.1:5001/demo-fieldproof/europe-west1/health
  ```

## Running the apps

Both apps sign in against the Auth emulator (project `demo-fieldproof`); there is no real Firebase project yet. Start the emulators and create the demo accounts first, then:

```bash
cd apps/console && flutter run -d chrome                  # web console
cd apps/mobile && flutter run                             # mobile app, iOS simulator or desktop
cd apps/mobile && flutter run --dart-define=FIREBASE_EMULATOR_HOST=10.0.2.2   # Android emulator
```

`FIREBASE_EMULATOR_HOST` defaults to `127.0.0.1`; the Android emulator reaches the host machine at `10.0.2.2`.

After sign-in the apps read `org_id` and `role` from the ID token's custom claims. A signed-in account without valid claims sees a "Waiting for access" screen with a **Check again** button, which forces a token refresh so a newly assigned role applies at once. These checks only decide what the apps show; security rules and callables check the same claims on the server.

## Demo accounts

With the emulators running, create the synthetic demo accounts in the Auth emulator:

```bash
npm run demo:users
```

The script only talks to an emulator on a loopback address and can be run repeatedly; existing accounts keep their password and get their claims reset to the persona's role. All accounts use the password `fieldproof-demo`. Five are the fictional people from the [personas](personas.md) in the demo org `acme`; two more belong to a second org, `globex`, to show that orgs are isolated.

| Email | Persona | Org | Role claim |
|---|---|---|---|
| `luis.technician@acme-demo.example` | Luis | acme | technician |
| `mara.technician@acme-demo.example` | Mara | acme | technician |
| `priya.supervisor@acme-demo.example` | Priya | acme | supervisor |
| `daniel.client@acme-demo.example` | Daniel | acme | client viewer |
| `ana.admin@acme-demo.example` | Ana | acme | admin |
| `omar.admin@globex-demo.example` | Omar | globex | admin |
| `sofia.technician@globex-demo.example` | Sofia | globex | technician |

Each account gets the custom claims `{"org_id": "<org>", "role": "<role>"}`. The script sets them through the emulator's admin endpoint, which stands in for the one-off Admin SDK bootstrap of a real project's first admin. The `.example` domain is reserved, so these addresses can never reach a real inbox.

## Synthetic seed data

With the emulators running, load the synthetic orgs, sites and assets into the Firestore emulator:

```bash
npm run seed
```

| Org | Name | Timezone | Sites | Assets |
|---|---|---|---|---|
| `acme` | Acme Facility Services | Europe/Madrid | Harbor Building A, B and C (client `harbor-properties`), Riverside Clinic (client `riverside-health`) | 200 |
| `globex` | Globex Building Care | America/Bogota | North Depot, Data Hall 2 | 100 |

Assets are fire extinguishers, emergency lights, fire doors and HVAC units, spread over their org's sites, each with a serial number and a random-looking QR token. About five in six have a `lastInspectionAt` between June and November 2026; the rest have never been inspected.

The data comes from `fixtures/seed/synthetic-orgs.mjs` and is deterministic: values that look random are derived from SHA-256 of fixed labels, so every run and every machine gets the same documents. The script writes them with fixed IDs, reads them back and prints a digest of the stored data, so running it twice changes nothing and prints the same digest. Documents the seed did not create are left alone and counted. Like the demo accounts script, it refuses any host that is not a loopback address. `tests/rules/seed.test.ts` checks that an admin could have created every seeded site and asset through the security rules.

Sign in as a demo account after seeding to see the data its role allows: technicians, supervisors and admins of `acme` see Acme's 4 sites and 200 assets, Globex accounts see only Globex's, and the client viewer sees no sites or assets yet. The full list is in the [role matrix](security/role-matrix.md).

## Roles and the `setUserRole` callable

Roles are custom claims, set only by the `setUserRole` callable (`functions/src/claims/`):

- The caller must be signed in with `role: "admin"` and a valid `org_id` in their ID token.
- The payload is exactly `{ "uid": "...", "role": "technician" | "supervisor" | "client_viewer" | "admin" }`. Any other field, including an `orgId`, is rejected: the org always comes from the caller's token.
- The target must have no org yet or already belong to the caller's org. Users of another org get the same `not-found` as unknown UIDs.
- Admins cannot change their own role, so an org cannot lock itself out by accident.
- Other custom claims on the user are kept; nothing is written if the org and role are already the same (`changed: false`).

The new claims reach the user's ID token at its next refresh (at most an hour), or immediately when the app forces a refresh. With the emulators running, an admin's ID token can be used directly:

```bash
curl -s -X POST -H 'content-type: application/json' \
  -H "authorization: Bearer $ADMIN_ID_TOKEN" \
  -d '{"data":{"uid":"<target uid>","role":"supervisor"}}' \
  http://127.0.0.1:5001/demo-fieldproof/europe-west1/setUserRole
```

## Demo reset

`npm run demo:reset` prepares the emulators for the [demo workflow](../README.md#demo-workflow) in one step (emulators running: `npm run emulators`):

1. deletes every account in the Auth emulator, every document in the Firestore emulator and every object in the Storage emulator;
2. runs the demo accounts script and the synthetic seed above;
3. signs in as Ana (admin) and publishes the "Quarterly fire extinguisher check" template (`fixtures/scoring-golden/templates/extinguisher-quarterly-v1.json`) through `publishTemplateVersion`;
4. signs in as Priya (supervisor) and assigns an inspection of the first fire extinguisher in Harbor Building C to Luis and Mara through `assignInspection`, due at midnight UTC seven days later.

`npm run demo:seed` runs steps 2–4 without clearing anything: a template that is already published and the demo inspection (found by its idempotency key) are left as they are, so it is safe to repeat. Both refuse emulator hosts that are not loopback addresses and project IDs that don't start with `demo-`. CI runs reset, seed and reset again (`npm run smoke:demo`). The [v1 scope](release/v1-scope.md) lists what the demo covers and what is left for v1.1.

## Continuous integration

`.github/workflows/ci.yml` runs on every push to `main` and every pull request:

| Job | Steps |
|---|---|
| Flutter analyze and tests | `flutter pub get --enforce-lockfile`, `dart run melos run check`, web console build |
| Cloud Functions | `npm ci`, `npm run check` (typecheck, Vitest, build) |
| Scoring parity | Dart and TypeScript engines on `fixtures/scoring-golden/` |
| Security rules | `npm ci`, `npm run test:rules` on the Firestore and Storage emulators (including the [role matrix](security/role-matrix.md) check), demo accounts script run twice on the Auth emulator, synthetic seed run twice on the Firestore emulator (`npm run smoke:seed`), `npm run test:auth` (`setUserRole` writing real claims on the Auth emulator), `npm run test:conflicts` ([conflict sequences](sync/conflicts.md) with scripted devices on the Firestore emulator), `npm run rehearse:restore`, `npm run smoke:demo` (demo reset/seed through the real callables) |
| Release tools | `npm run test:scripts` (changelog generator and demo script unit tests) |
| Staging infrastructure | `terraform fmt -check`, `validate` and `test` in `infra/staging` (mocked providers) |

CI needs no secrets and no Firebase project. Deploying to the staging
project is a separate, manual workflow: see
[staging operations](operations/staging.md).
