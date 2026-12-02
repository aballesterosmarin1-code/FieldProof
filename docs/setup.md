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
npm run test:rules                  # Firestore and Storage rules tests
npm run test:auth                   # setUserRole against the Auth emulator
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

The script only talks to an emulator on a loopback address and can be run repeatedly; existing accounts keep their password and get their claims reset to the persona's role. All accounts use the password `fieldproof-demo` and belong to the fictional demo org `acme` (see [personas](personas.md)).

| Email | Persona | Role claim |
|---|---|---|
| `luis.technician@acme-demo.example` | Luis | technician |
| `mara.technician@acme-demo.example` | Mara | technician |
| `priya.supervisor@acme-demo.example` | Priya | supervisor |
| `daniel.client@acme-demo.example` | Daniel | client viewer |
| `ana.admin@acme-demo.example` | Ana | admin |

Each account gets the custom claims `{"org_id": "acme", "role": "<role>"}`. The script sets them through the emulator's admin endpoint, which stands in for the one-off Admin SDK bootstrap of a real project's first admin. The Firestore rules are still deny-by-default, so the claims grant no data access yet. The `.example` domain is reserved, so these addresses can never reach a real inbox.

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

## Continuous integration

`.github/workflows/ci.yml` runs on every push to `main` and every pull request:

| Job | Steps |
|---|---|
| Flutter analyze and tests | `flutter pub get --enforce-lockfile`, `dart run melos run check`, web console build |
| Cloud Functions | `npm ci`, `npm run check` (typecheck, Vitest, build) |
| Security rules | `npm ci`, `npm run test:rules` on the Firestore and Storage emulators, demo accounts script run twice on the Auth emulator, `npm run test:auth` (`setUserRole` writing real claims on the Auth emulator) |

CI needs no secrets and no Firebase project.
