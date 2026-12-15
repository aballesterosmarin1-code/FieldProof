// Loads the Firebase JS SDK before Flutter starts, from this file instead of
// the inline <script> elements FlutterFire would otherwise inject. Hosting's
// Content-Security-Policy (firebase.json) allows no inline scripts; FlutterFire
// skips its own loading when `window.firebase_core` is already set.
//
// The version must be the one FlutterFire is tested against
// (supportedFirebaseJsSdkVersion in firebase_core_web). Checked against
// pubspec.lock by scripts/tests/hosting.test.mjs:
// firebase_core_web 4.2.0 → Firebase JS SDK 13.3.0

import * as core from "https://www.gstatic.com/firebasejs/13.3.0/firebase-app.js";
import * as auth from "https://www.gstatic.com/firebasejs/13.3.0/firebase-auth.js";
import * as firestore from "https://www.gstatic.com/firebasejs/13.3.0/firebase-firestore-pipelines.js";
import * as functions from "https://www.gstatic.com/firebasejs/13.3.0/firebase-functions.js";
import * as storage from "https://www.gstatic.com/firebasejs/13.3.0/firebase-storage.js";

window.firebase_core = core;
window.firebase_auth = auth;
window.firebase_firestore = firestore;
window.firebase_functions = functions;
window.firebase_storage = storage;
