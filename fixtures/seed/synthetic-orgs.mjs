// Synthetic reference data: two orgs, six sites and 300 assets.
//
// Everything is fictional and fully deterministic: the same version always
// produces byte-for-byte the same documents, so the emulator seed, the rules
// tests and (later) staging all load identical data. Values that look random,
// such as QR tokens, are derived from SHA-256 of a fixed label, never from
// Math.random() or the clock.
//
// The shape of every document matches what `firebase/firestore.rules`
// accepts from an admin client (plus `lastInspectionAt`, which only functions
// and this seed may write), and the rules tests check that.

import { createHash } from "node:crypto";

/** Bump when the generated data changes; it is part of every derived value. */
export const SEED_VERSION = 1;

/** Number of assets per org; 200 + 100 = the 300 assets of the reference dataset. */
const ASSET_COUNTS = { acme: 200, globex: 100 };

const ORGS = [
  { id: "acme", name: "Acme Facility Services", timezone: "Europe/Madrid" },
  { id: "globex", name: "Globex Building Care", timezone: "America/Bogota" },
];

// Three of Acme's buildings belong to Harbor Properties, the client of the
// demo client viewer (Daniel); the fourth belongs to another client so that
// client scoping can be shown later. Sites never carry coordinates.
const SITES = [
  { orgId: "acme", id: "harbor-building-a", name: "Harbor Building A", areaLabel: "Port district", clientId: "harbor-properties" },
  { orgId: "acme", id: "harbor-building-b", name: "Harbor Building B", areaLabel: "Port district", clientId: "harbor-properties" },
  { orgId: "acme", id: "harbor-building-c", name: "Harbor Building C", areaLabel: "Old town", clientId: "harbor-properties" },
  { orgId: "acme", id: "riverside-clinic", name: "Riverside Clinic", areaLabel: "Riverside", clientId: "riverside-health" },
  { orgId: "globex", id: "north-depot", name: "North Depot", areaLabel: "Industrial park", clientId: "globex-logistics" },
  { orgId: "globex", id: "data-hall-2", name: "Data Hall 2", areaLabel: "Campus east" },
];

// Asset types with their serial prefix and relative frequency.
const ASSET_TYPES = [
  { type: "fire_extinguisher", prefix: "FE", weight: 5 },
  { type: "emergency_light", prefix: "EL", weight: 3 },
  { type: "fire_door", prefix: "FD", weight: 2 },
  { type: "hvac_unit", prefix: "HV", weight: 2 },
];

/** First and last day (UTC) a seeded `lastInspectionAt` can fall on. */
const HISTORY_START = Date.UTC(2026, 5, 1); // 2026-06-01
const HISTORY_DAYS = 180;

function digest(label) {
  return createHash("sha256").update(`fieldproof-seed-v${SEED_VERSION}:${label}`).digest();
}

/** Deterministic integer in [0, max) for a label. */
function pick(label, max) {
  return digest(label).readUInt32BE(0) % max;
}

/** 32-character URL-safe token, as printed on an asset's QR label. */
export function qrTokenFor(orgId, assetId) {
  return digest(`qr:${orgId}:${assetId}`).toString("base64url").slice(0, 32);
}

function assetType(label) {
  const total = ASSET_TYPES.reduce((sum, t) => sum + t.weight, 0);
  let n = pick(`type:${label}`, total);
  for (const t of ASSET_TYPES) {
    if (n < t.weight) return t;
    n -= t.weight;
  }
  throw new Error("unreachable");
}

function buildAssets(orgId) {
  const sites = SITES.filter((s) => s.orgId === orgId);
  const assets = [];
  for (let i = 1; i <= ASSET_COUNTS[orgId]; i++) {
    const id = `${orgId}-asset-${String(i).padStart(4, "0")}`;
    const site = sites[(i - 1) % sites.length];
    const { type, prefix } = assetType(id);
    const data = {
      siteId: site.id,
      type,
      serial: `${prefix}-${orgId.slice(0, 2).toUpperCase()}${String(10000 + pick(`serial:${id}`, 90000))}`,
      qrToken: qrTokenFor(orgId, id),
    };
    // About one asset in six has never been inspected.
    if (pick(`inspected:${id}`, 6) !== 0) {
      const day = pick(`day:${id}`, HISTORY_DAYS);
      const minute = 7 * 60 + pick(`minute:${id}`, 10 * 60); // 07:00–16:59 UTC
      data.lastInspectionAt = new Date(HISTORY_START + day * 86_400_000 + minute * 60_000).toISOString();
    }
    assets.push({ orgId, id, data });
  }
  return assets;
}

/**
 * Returns the full dataset as Firestore document paths and plain data.
 * `lastInspectionAt` is an ISO 8601 string here; loaders store it as a
 * Firestore timestamp.
 */
export function buildSeed() {
  const orgs = ORGS.map(({ id, name, timezone }) => ({ path: `orgs/${id}`, data: { name, timezone } }));
  const sites = SITES.map(({ orgId, id, ...data }) => ({ path: `orgs/${orgId}/sites/${id}`, data }));
  const assets = ORGS.flatMap((org) =>
    buildAssets(org.id).map(({ orgId, id, data }) => ({ path: `orgs/${orgId}/assets/${id}`, data })),
  );
  return { version: SEED_VERSION, orgs, sites, assets };
}

/** SHA-256 over every path and value, in a fixed order, to compare two loads. */
export function seedDigest(seed = buildSeed()) {
  const hash = createHash("sha256");
  for (const doc of [...seed.orgs, ...seed.sites, ...seed.assets]) {
    const sorted = Object.fromEntries(Object.entries(doc.data).sort(([a], [b]) => a.localeCompare(b)));
    hash.update(`${doc.path}\n${JSON.stringify(sorted)}\n`);
  }
  return hash.digest("hex");
}
