import { HttpsError, type CallableRequest } from "firebase-functions/v2/https";

import { CLIENT_ID_PATTERN, isRole, readClaims, type FieldProofClaims, type RoleName } from "./roles.js";

/** Payload of the `setUserRole` callable. */
export interface SetUserRoleRequest {
  /** Firebase Auth UID of the user whose role changes. */
  uid: string;
  /** New role in the caller's org. */
  role: RoleName;
  /** Required for `client_viewer` (the client whose reports they read), refused for other roles. */
  clientId?: string;
}

/** Response of the `setUserRole` callable. */
export interface SetUserRoleResponse {
  uid: string;
  orgId: string;
  role: RoleName;
  /** The client of a client viewer, null for other roles. */
  clientId: string | null;
  /** False when the user already had exactly this org and role (nothing written). */
  changed: boolean;
}

/**
 * The slice of Firebase Auth the callable needs. The Admin SDK implements it in
 * production; tests use an in-memory fake.
 */
export interface UserClaimsStore {
  /** Custom claims of the user, or null if no such user exists. */
  getClaims(uid: string): Promise<Record<string, unknown> | null>;
  /** Replaces the user's custom claims. */
  setClaims(uid: string, claims: Record<string, unknown>): Promise<void>;
}

const UID_MAX_LENGTH = 128;

/**
 * Validates the untrusted callable payload. Unknown fields are rejected, in
 * particular `orgId`: the org always comes from the caller's own token.
 */
export function parseSetUserRoleRequest(data: unknown): SetUserRoleRequest {
  if (typeof data !== "object" || data === null || Array.isArray(data)) {
    throw new HttpsError("invalid-argument", "Expected an object with uid and role.");
  }
  const record = data as Record<string, unknown>;
  const unknownKeys = Object.keys(record).filter((key) => key !== "uid" && key !== "role" && key !== "clientId");
  if (unknownKeys.length > 0) {
    throw new HttpsError("invalid-argument", `Unexpected field(s): ${unknownKeys.sort().join(", ")}.`);
  }
  const { uid, role } = record;
  if (typeof uid !== "string" || uid.length === 0 || uid.length > UID_MAX_LENGTH || uid.trim() !== uid) {
    throw new HttpsError("invalid-argument", "uid must be a non-empty string of at most 128 characters.");
  }
  if (!isRole(role)) {
    throw new HttpsError("invalid-argument", "role must be one of technician, supervisor, client_viewer, admin.");
  }
  const { clientId } = record;
  if (role === "client_viewer") {
    if (typeof clientId !== "string" || !CLIENT_ID_PATTERN.test(clientId)) {
      throw new HttpsError("invalid-argument", "A client viewer needs a clientId: a lowercase slug of 3 to 64 characters.");
    }
    return { uid, role, clientId };
  }
  if (clientId !== undefined) {
    throw new HttpsError("invalid-argument", "Only client viewers have a clientId.");
  }
  return { uid, role };
}

/**
 * Sets the `org_id` and `role` custom claims of a user, and `client_id` for
 * client viewers (the only role scoped to one client of the org).
 *
 * Authorization is checked here, not in the client: the caller must be an
 * admin according to their verified ID token, and can only manage users who
 * have no org yet or already belong to the caller's org. Users of another org
 * get the same `not-found` as unknown UIDs, so the callable reveals nothing
 * about other orgs. Admins cannot change their own role, so an org can never
 * lock itself out by accident.
 *
 * Claims reach the target's ID token on its next refresh (at most an hour, or
 * immediately when the app forces a refresh); security rules then use them.
 */
export async function setUserRole(
  request: Pick<CallableRequest<unknown>, "auth" | "data">,
  store: UserClaimsStore,
): Promise<SetUserRoleResponse> {
  if (request.auth == null) {
    throw new HttpsError("unauthenticated", "Sign in to manage roles.");
  }
  const caller = readClaims(request.auth.token as Record<string, unknown>);
  if (caller === null || caller.role !== "admin") {
    throw new HttpsError("permission-denied", "Only org admins can manage roles.");
  }

  const { uid, role, clientId } = parseSetUserRoleRequest(request.data);
  if (uid === request.auth.uid) {
    throw new HttpsError("failed-precondition", "Admins cannot change their own role; ask another admin.");
  }

  const current = await store.getClaims(uid);
  if (current === null) {
    throw new HttpsError("not-found", "No such user.");
  }
  const currentOrg = current["org_id"];
  if (currentOrg !== undefined && currentOrg !== caller.org_id) {
    throw new HttpsError("not-found", "No such user.");
  }

  const next: FieldProofClaims = { org_id: caller.org_id, role, ...(clientId === undefined ? {} : { client_id: clientId }) };
  const changed =
    current["org_id"] !== next.org_id || current["role"] !== next.role || current["client_id"] !== next.client_id;
  if (changed) {
    // A client ID left over from an earlier client viewer role is dropped.
    const { client_id: _old, ...others } = current;
    await store.setClaims(uid, { ...others, ...next });
  }
  return { uid, orgId: next.org_id, role, clientId: clientId ?? null, changed };
}
