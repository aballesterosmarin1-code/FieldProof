/**
 * Per-org daily budget for report-draft model calls.
 *
 * Every call to the model costs money (or quota) whether its answer turns
 * out valid, invalid or never arrives, so one model call is reserved before
 * the request goes out and the reservation is never given back. Repeat
 * requests that find a stored draft make no call and use nothing.
 *
 * Days are UTC days: the counter of `orgs/{org}/ai_usage/{YYYY-MM-DD}` is
 * written only by functions (no client rule matches the path) and holds
 * `reportDraftCalls`. The limit comes from `FIELDPROOF_AI_DAILY_DRAFT_LIMIT`
 * (see deployConfig.ts); 0 lets no org call the model.
 */

/** Daily model calls per org when `FIELDPROOF_AI_DAILY_DRAFT_LIMIT` is unset. */
export const DEFAULT_DAILY_DRAFT_LIMIT = 200;

/** Highest accepted limit; a typo like 2000000 should fail the deploy. */
export const MAX_DAILY_DRAFT_LIMIT = 10_000;

export interface BudgetReservation {
  /** Whether a call was reserved (the counter was below the limit). */
  allowed: boolean;
  /** Calls counted for the day after this reservation (unchanged when refused). */
  used: number;
}

/** The UTC day a reservation counts against, as `YYYY-MM-DD`. */
export function budgetDay(now: Date): string {
  return now.toISOString().slice(0, 10);
}

/** When the budget of `day` is renewed: the next UTC midnight, ISO 8601. */
export function budgetResetsAt(day: string): string {
  const next = new Date(`${day}T00:00:00.000Z`);
  next.setUTCDate(next.getUTCDate() + 1);
  return next.toISOString();
}

/**
 * Pure counter step shared by the Firestore store and the test fakes: the
 * stored count (missing or malformed → 0) against the limit.
 */
export function reserveFrom(stored: unknown, limit: number): BudgetReservation {
  const current = typeof stored === "number" && Number.isSafeInteger(stored) && stored >= 0 ? stored : 0;
  if (current >= limit) return { allowed: false, used: current };
  return { allowed: true, used: current + 1 };
}
