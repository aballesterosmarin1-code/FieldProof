// Checks the console's Firebase Hosting configuration (firebase.json,
// .firebaserc). Run with `npm run test:scripts`.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { describe, it } from "node:test";
import { fileURLToPath } from "node:url";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "../..");
const json = (path) => JSON.parse(readFileSync(join(ROOT, path), "utf8"));

const firebase = json("firebase.json");
const rc = json(".firebaserc");
const hosting = firebase.hosting.find((h) => h.target === "console");
const all = hosting.headers.find((h) => h.source === "**").headers;
const header = (key) => all.find((h) => h.key === key)?.value;

describe("console hosting", () => {
  it("serves the Flutter web build as a single-page app", () => {
    assert.equal(hosting.public, "apps/console/build/web");
    assert.deepEqual(hosting.rewrites, [{ source: "**", destination: "/index.html" }]);
  });

  it("deploys to the staging project's default site", () => {
    const staging = rc.projects.staging;
    assert.deepEqual(rc.targets[staging].hosting.console, [staging]);
  });

  it("sends a strict Content-Security-Policy", () => {
    const csp = Object.fromEntries(
      header("Content-Security-Policy")
        .split(";")
        .map((d) => d.trim().split(/\s+/))
        .map(([name, ...values]) => [name, values]),
    );
    assert.deepEqual(csp["default-src"], ["'self'"]);
    // CanvasKit compiles WebAssembly; the only remote scripts are the
    // Firebase JS SDK modules; nothing inline.
    assert.deepEqual(csp["script-src"], ["'self'", "'wasm-unsafe-eval'", "https://www.gstatic.com/firebasejs/"]);
    assert.deepEqual(csp["object-src"], ["'none'"]);
    assert.deepEqual(csp["frame-ancestors"], ["'none'"]);
    assert.deepEqual(csp["base-uri"], ["'self'"]);
    for (const [name, values] of Object.entries(csp)) {
      assert.ok(!values.includes("'unsafe-eval'"), `${name} allows eval`);
      if (name !== "style-src") assert.ok(!values.includes("'unsafe-inline'"), `${name} allows inline code`);
      assert.ok(!values.includes("*") && !values.includes("http:"), `${name} allows any origin`);
      for (const v of values) assert.ok(!v.startsWith("http://"), `${name} allows plain http`);
    }
  });

  it("sets the other security headers", () => {
    assert.match(header("Strict-Transport-Security"), /^max-age=\d{8,}/);
    assert.equal(header("X-Content-Type-Options"), "nosniff");
    assert.equal(header("Referrer-Policy"), "no-referrer");
    assert.equal(header("Cross-Origin-Opener-Policy"), "same-origin");
    assert.match(header("Permissions-Policy"), /camera=\(\)/);
  });

  it("never lets index.html be cached so a release reaches browsers at once", () => {
    assert.equal(header("Cache-Control"), "no-cache");
  });
});

describe("console Firebase SDK loader", () => {
  const read = (path) => readFileSync(join(ROOT, path), "utf8");
  const loader = read("apps/console/web/firebase-sdk.js");
  const index = read("apps/console/web/index.html");

  it("loads every SDK module at the version FlutterFire supports", () => {
    const note = /firebase_core_web (\S+) → Firebase JS SDK (\S+)/.exec(loader);
    assert.ok(note, "version note missing");
    const lock = /\n  firebase_core_web:\n(?:    .*\n)*?    version: "([^"]+)"/.exec(read("pubspec.lock"));
    assert.equal(lock?.[1], note[1], "firebase_core_web changed: check its supportedFirebaseJsSdkVersion and update firebase-sdk.js");
    const versions = [...loader.matchAll(/gstatic\.com\/firebasejs\/([^/]+)\//g)].map((m) => m[1]);
    assert.equal(versions.length, 5);
    assert.deepEqual(new Set(versions), new Set([note[2]]));
  });

  it("sets the globals FlutterFire looks for, so it injects no inline script", () => {
    for (const name of ["core", "auth", "firestore", "functions", "storage"]) {
      assert.match(loader, new RegExp(`window\\.firebase_${name} = ${name};`));
    }
  });

  it("starts Flutter only after the SDK module ran", () => {
    const sdk = index.indexOf('<script type="module" src="firebase-sdk.js"></script>');
    const bootstrap = index.indexOf('<script src="flutter_bootstrap.js" defer></script>');
    assert.ok(sdk !== -1 && bootstrap > sdk);
    assert.doesNotMatch(index.replace(/<!--[\s\S]*?-->/g, ""), /<script>(?!<\/script>)/, "inline script in index.html");
  });
});
