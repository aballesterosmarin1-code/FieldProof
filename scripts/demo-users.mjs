#!/usr/bin/env node
// Creates the synthetic demo accounts in the Firebase Auth emulator and gives
// each one its `org_id` and `role` custom claims.
//
// Safe to run repeatedly: existing accounts keep their password and only get
// their claims reset to the persona's role. It only ever talks to an emulator
// on a loopback address, never to a real Firebase project. In a real project
// the first admin is bootstrapped once with the Admin SDK and every later
// change goes through the `setUserRole` callable; here the script uses the
// emulator's admin endpoint (`Bearer owner`) to play that bootstrap role.
//
// Usage: npm run demo:users   (with the emulators running)

const DEFAULT_HOST = "127.0.0.1:9099";

/** Shared password for every demo account. Emulator only. */
const DEMO_PASSWORD = "fieldproof-demo";

/** Project ID of the Emulator Suite; `demo-` projects never reach real Firebase. */
const PROJECT_ID = process.env.GCLOUD_PROJECT || "demo-fieldproof";

/**
 * Fictional people from docs/personas.md in the demo org `acme`, plus two
 * accounts in a second org, `globex`, for showing that orgs are isolated.
 * Orgs, sites and assets for both come from `npm run seed`.
 */
const DEMO_USERS = [
  { email: "luis.technician@acme-demo.example", displayName: "Luis (technician)", org: "acme", role: "technician" },
  { email: "mara.technician@acme-demo.example", displayName: "Mara (technician)", org: "acme", role: "technician" },
  { email: "priya.supervisor@acme-demo.example", displayName: "Priya (supervisor)", org: "acme", role: "supervisor" },
  { email: "daniel.client@acme-demo.example", displayName: "Daniel (client viewer)", org: "acme", role: "client_viewer", clientId: "harbor-properties" },
  { email: "ana.admin@acme-demo.example", displayName: "Ana (admin)", org: "acme", role: "admin" },
  { email: "omar.admin@globex-demo.example", displayName: "Omar (admin, Globex)", org: "globex", role: "admin" },
  { email: "sofia.technician@globex-demo.example", displayName: "Sofia (technician, Globex)", org: "globex", role: "technician" },
];

/** Returns the emulator base URL, refusing anything that is not loopback. */
function emulatorBaseUrl(host = process.env.FIREBASE_AUTH_EMULATOR_HOST || DEFAULT_HOST) {
  const url = new URL(`http://${host}`);
  const loopback = ["127.0.0.1", "localhost", "[::1]"];
  if (!loopback.includes(url.hostname)) {
    throw new Error(`Refusing to create demo users on non-loopback host "${host}".`);
  }
  return `${url.origin}/identitytoolkit.googleapis.com/v1`;
}

/** Calls an emulator admin endpoint; the emulator accepts `Bearer owner`. */
async function adminPost(baseUrl, path, body) {
  const response = await fetch(`${baseUrl}/projects/${PROJECT_ID}/${path}`, {
    method: "POST",
    headers: { "content-type": "application/json", authorization: "Bearer owner" },
    body: JSON.stringify(body),
  });
  const json = await response.json().catch(() => ({}));
  if (!response.ok) {
    throw new Error(`${path} failed: ${response.status} ${json?.error?.message ?? ""}`.trim());
  }
  return json;
}

/** Sets the persona's org and role claims, replacing any previous claims. */
async function assignClaims(baseUrl, user) {
  const lookup = await adminPost(baseUrl, "accounts:lookup", { email: [user.email] });
  const localId = lookup.users?.[0]?.localId;
  if (!localId) throw new Error(`Account ${user.email} not found after sign-up.`);
  await adminPost(baseUrl, "accounts:update", {
    localId,
    customAttributes: JSON.stringify({
      org_id: user.org,
      role: user.role,
      // Client viewers read only their own client's approved reports.
      ...(user.clientId ? { client_id: user.clientId } : {}),
    }),
  });
}

async function signUp(baseUrl, user) {
  const response = await fetch(`${baseUrl}/accounts:signUp?key=demo-api-key`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ email: user.email, password: DEMO_PASSWORD, displayName: user.displayName }),
  });
  if (response.ok) return "created";
  const body = await response.json().catch(() => ({}));
  if (body?.error?.message === "EMAIL_EXISTS") return "exists";
  throw new Error(`Sign-up failed for ${user.email}: ${response.status} ${body?.error?.message ?? ""}`.trim());
}

async function main() {
  const baseUrl = emulatorBaseUrl();
  for (const user of DEMO_USERS) {
    let outcome;
    try {
      outcome = await signUp(baseUrl, user);
      await assignClaims(baseUrl, user);
    } catch (error) {
      if (error?.cause?.code === "ECONNREFUSED") {
        throw new Error("Auth emulator is not running. Start it with `npm run emulators` first.");
      }
      throw error;
    }
    console.log(`${outcome.padEnd(7)} ${user.email} (${user.org}/${user.role})`);
  }
}

main().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
