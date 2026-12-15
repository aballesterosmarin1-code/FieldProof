# Publishing: web console, Android test build, monitoring

How a release candidate reaches testers: the web console on Firebase Hosting,
the mobile app on the Play **internal testing** track, both talking to the
staging project ([staging setup](../operations/staging.md)). Everything is
manual and runs from `main` only.

**Status:** configured and checked in CI (Terraform tests with mocked
providers, `actionlint`, unit tests); the console's release build was built
and opened locally with the Hosting headers. Not yet run against a real
project or Play Console (no cloud or Play account here, no Android SDK on the
build machine).

| Piece | Where |
|---|---|
| Which backend a build talks to | `FirebaseTarget` in `packages/fieldproof_auth` (`--dart-define-from-file`) |
| Build settings check | `scripts/build-defines.mjs` (+ `scripts/tests/build-defines.test.mjs`) |
| Console hosting + headers | `firebase.json` `hosting` (target `console`), `.firebaserc`; checked by `scripts/tests/hosting.test.mjs` |
| Console deploy | `.github/workflows/staging-deploy.yml` (`hosting:console`) |
| Android build + Play upload | `.github/workflows/android-internal.yml` |
| Hosting site, Play publisher account, uptime checks, alerts | `infra/staging/monitoring.tf`, `iam.tf` |

## Emulators or a project

Every build talks to the Emulator Suite unless it is compiled with
`FIELDPROOF_FIREBASE=project` and the project's public config:

```sh
terraform -chdir=infra/staging output -json console_build_defines > /tmp/console.json
cd apps/console
flutter build web --release --no-web-resources-cdn --dart-define-from-file=/tmp/console.json
```

| Define | Console | Android |
|---|---|---|
| `FIELDPROOF_FIREBASE` | `project` | `project` |
| `FIREBASE_API_KEY` | web app key | Android app key |
| `FIREBASE_APP_ID` | `1:<number>:web:…` | `1:<number>:android:…` |
| `FIREBASE_MESSAGING_SENDER_ID` | project number | project number |
| `FIREBASE_PROJECT_ID` | `fieldproof-staging` | `fieldproof-staging` |
| `FIREBASE_STORAGE_BUCKET` | photo bucket | photo bucket |
| `FIREBASE_AUTH_DOMAIN` | `<project>.firebaseapp.com` | — |

These values are public by design (they ship inside every build); the rules,
the callables' role checks and later App Check protect the data. A wrong
value would still send a build to the wrong backend, so the apps refuse to
start, and `build-defines.mjs` refuses to write the file, when:

- the target is neither `emulators` nor `project`, or project values are
  given for an emulator build;
- a value is missing;
- the project ID is malformed or a `demo-` project (those exist only in the
  emulators);
- the app ID is malformed, belongs to another project number, or (script
  only) is for the other platform.

## Web console on Firebase Hosting

The console is a Flutter web build served from the project's default site
`https://<project>.web.app` (Terraform `google_firebase_hosting_site`), as a
single-page app (every path → `index.html`).

Headers on every response:

| Header | Value / why |
|---|---|
| `Content-Security-Policy` | `default-src 'self'`; scripts only from the site, plus `'wasm-unsafe-eval'` for CanvasKit and `https://www.gstatic.com/firebasejs/` for the Firebase JS SDK; no inline scripts; connections to Google APIs, `*.cloudfunctions.net` and Storage; `frame-ancestors 'none'`, `object-src 'none'`, `form-action 'none'` |
| `Strict-Transport-Security` | one year |
| `X-Content-Type-Options` | `nosniff` |
| `Referrer-Policy` | `no-referrer` (inspection IDs are in URLs) |
| `Permissions-Policy` | no camera, microphone, location or payment |
| `Cross-Origin-Opener-Policy` | `same-origin` |
| `Cache-Control` | `no-cache` (a release reaches browsers on the next load); CanvasKit one week, assets one hour |

Two build details keep that policy workable:

- `--no-web-resources-cdn` serves CanvasKit from the site instead of
  `gstatic.com/flutter-canvaskit`.
- FlutterFire normally loads the Firebase JS SDK by injecting inline
  `<script>` elements, which the policy blocks. `apps/console/web/firebase-sdk.js`
  imports the SDK modules itself and sets the globals FlutterFire checks
  first; `index.html` loads it as a module before the deferred
  `flutter_bootstrap.js`. The SDK version must be the one the locked
  `firebase_core_web` supports — `hosting.test.mjs` fails when the lock file
  moves to another `firebase_core_web` version until the note in
  `firebase-sdk.js` is updated.

Checked locally (release build with staging-shaped defines, served with the
headers from `firebase.json`, headless Chromium): the sign-in screen renders,
no CSP violations, a sign-in attempt reaches `identitytoolkit.googleapis.com`,
deep links answer 200.

### Deploying the console

Actions → **Deploy staging** → `hosting:console` (or the full set). The job
writes the defines from the environment variables, builds the console, checks
the project ID is in the compiled app, deploys, then fetches the site and
checks the title, the CSP and HSTS headers and a deep link.

Rollback: Firebase console → Hosting → release history → **Rollback** on the
previous release (immediate), then revert on `main`.

## Android internal test build

Actions → **Android internal test build** (on `main`, GitHub environment
`staging`). The job:

1. checks the signing secrets and the expected upload-key fingerprint exist;
2. writes and checks the Android defines;
3. runs `flutter analyze` and the mobile tests;
4. builds a release App Bundle with version code `1000 + run number`
   (always growing), obfuscated, debug symbols kept as an artifact;
5. verifies the bundle is signed with the upload key whose SHA-256 is
   `STAGING_ANDROID_UPLOAD_SHA256` — the same fingerprint given to Terraform
   (`android_sha256_fingerprints`) so Play Integrity vouches for it;
6. keeps the bundle 30 days as a workflow artifact and, unless unticked,
   uploads it to the **internal** track as `draft` (Play refuses `completed`
   until the app's first review) or `completed`.

Release signing reads `FIELDPROOF_UPLOAD_KEYSTORE`,
`FIELDPROOF_UPLOAD_STORE_PASSWORD`, `FIELDPROOF_UPLOAD_KEY_ALIAS` and
`FIELDPROOF_UPLOAD_KEY_PASSWORD` (`apps/mobile/android/app/build.gradle.kts`).
Without them a local `flutter build appbundle` signs with the debug key —
Play refuses those, and the workflow's fingerprint check stops them before
any upload.

The release manifest now requests `INTERNET` (the template only had it in the
debug and profile manifests, which was enough for the emulators).

### One-time setup

1. Generate the upload key (`keytool -genkeypair -keystore upload.jks
   -keyalg RSA -keysize 4096 -validity 10000 -alias upload`), keep it in the
   team's password manager.
2. Play Console: create the app with package `dev.fieldproof.fieldproof_mobile`,
   enable Play App Signing, add the internal testers list.
3. Put both SHA-256 fingerprints (upload key and Play's app signing key,
   lower-case hex without colons) into `android_sha256_fingerprints`,
   `terraform apply`.
4. Play Console → Users and permissions → invite
   `STAGING_PLAY_PUBLISHER_SA` (from `terraform output github_variables`)
   with *Release to testing tracks* for this app only.
5. GitHub environment `staging`: secrets `ANDROID_UPLOAD_KEYSTORE_B64`
   (`base64 -w0 upload.jks`), `ANDROID_UPLOAD_STORE_PASSWORD`,
   `ANDROID_UPLOAD_KEY_ALIAS`, `ANDROID_UPLOAD_KEY_PASSWORD`; variable
   `STAGING_ANDROID_UPLOAD_SHA256`; the other variables come from
   `terraform output github_variables`.
6. The first bundle must be uploaded by hand in Play Console (Play's rule
   for new apps); later runs upload through the API.

## Monitoring

Terraform creates, alerting the `budget_alert_emails` channels:

| Check | What | Alert |
|---|---|---|
| Uptime `FieldProof console` | `GET https://<project>.web.app/` every 5 min, body contains `<title>FieldProof Console</title>` | more than one checker region failing for 10 min |
| Uptime `FieldProof health callable` | `POST /health` with `{"data":{}}` every 5 min, body contains `"status":"ok"` | same policy |
| Log metric `fieldproof_function_errors` | log entries with severity ≥ ERROR from the functions (Cloud Run) | more than `function_error_threshold` (5) in 5 minutes; closes itself after 30 min quiet |

The function logs carry error codes and classes only, never inspection
content ([threat model](../security/threat-model.md)), so an alert can be
read without exposing data. First response steps are in the
[incident playbook](../operations/incident-playbook.md).

## Not done yet

- Real deploy, first Play upload and the monitoring alerts firing for real.
- App Check activation in the apps (needed before enforcement).
- Crash reporting on devices (Crashlytics) — v1.1.
- iOS builds.
