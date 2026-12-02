import { getApps, initializeApp } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";

import type { UserClaimsStore } from "./setUserRole.js";

/** `UserClaimsStore` backed by Firebase Auth through the Admin SDK. */
export function adminClaimsStore(): UserClaimsStore {
  if (getApps().length === 0) initializeApp();
  const auth = getAuth();
  return {
    async getClaims(uid) {
      try {
        const user = await auth.getUser(uid);
        return { ...(user.customClaims ?? {}) };
      } catch (error) {
        if ((error as { code?: string }).code === "auth/user-not-found") return null;
        throw error;
      }
    },
    async setClaims(uid, claims) {
      await auth.setCustomUserClaims(uid, claims);
    },
  };
}
