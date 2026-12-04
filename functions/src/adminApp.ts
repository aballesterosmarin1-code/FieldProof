import { getApps, initializeApp } from "firebase-admin/app";

/**
 * Initializes the default Admin SDK app once.
 *
 * Checks for the default app by name: Firestore triggers create a named
 * internal app of their own, so "any app exists" is not enough.
 */
export function ensureAdminApp(): void {
  if (!getApps().some((app) => app.name === "[DEFAULT]")) initializeApp();
}
