/**
 * Role wire names, identical to `Role.wireName` in `fieldproof_core`.
 * Stored in the `role` custom claim; security rules compare against them.
 */
export const ROLES = ["technician", "supervisor", "client_viewer", "admin"] as const;

export type RoleName = (typeof ROLES)[number];

/** The custom claims FieldProof issues. Other claims on a user are kept as they are. */
export interface FieldProofClaims {
  org_id: string;
  role: RoleName;
  /**
   * The client whose approved reports a `client_viewer` reads. Only client
   * viewers have it; for every other role it is removed.
   */
  client_id?: string;
}

/**
 * Client IDs as sites carry them (`clientId`): lowercase slugs, 3–64
 * characters. Kept identical to `clientIdPattern` in `fieldproof_core`.
 */
export const CLIENT_ID_PATTERN = /^[a-z0-9][a-z0-9-]{1,62}[a-z0-9]$/;

/** Org IDs are Firestore document IDs: lowercase slugs, 3–40 characters. */
export const ORG_ID_PATTERN = /^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$/;

export function isRole(value: unknown): value is RoleName {
  return typeof value === "string" && (ROLES as readonly string[]).includes(value);
}

/**
 * Reads the FieldProof claims from a decoded token or a user's custom claims.
 * Returns null unless both claims are present and valid, so a malformed or
 * partial claim set never grants anything.
 */
export function readClaims(claims: Record<string, unknown> | undefined | null): FieldProofClaims | null {
  if (claims == null) return null;
  const orgId = claims["org_id"];
  const role = claims["role"];
  if (typeof orgId !== "string" || !ORG_ID_PATTERN.test(orgId) || !isRole(role)) {
    return null;
  }
  const clientId = claims["client_id"];
  if (role === "client_viewer" && typeof clientId === "string" && CLIENT_ID_PATTERN.test(clientId)) {
    return { org_id: orgId, role, client_id: clientId };
  }
  return { org_id: orgId, role };
}
