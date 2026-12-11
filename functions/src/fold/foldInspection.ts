import { parseTemplate, TemplateValidationError, type TemplateVersion } from "../scoring/template.js";
import { foldEvents, type FoldedConflict, type FoldedState, type RawEvent } from "./foldEvents.js";

const OPEN_STATUSES = ["assigned", "in_progress"];

/** The stored inspection, as far as folding needs it. */
export interface StoredInspection {
  status: string;
  templateId: string;
  templateVersion: number;
  assignees: string[];
  /** `fold.digest` of the last write, if any. */
  foldDigest: string | null;
  /** Digest of every conflict document the last write stored, by conflict ID. */
  conflictDigests: Record<string, string>;
}

/**
 * Data access for one fold. The Admin SDK implementation runs `transaction`
 * as a Firestore transaction (reads first, then at most one write); tests
 * use a fake.
 */
export interface FoldStore {
  transaction<T>(orgId: string, inspectionId: string, fn: (tx: FoldTx) => Promise<T>): Promise<T>;
}

export interface FoldTx {
  inspection(): Promise<StoredInspection | null>;
  /** The stored template version document without server fields, or null. */
  templateVersion(templateId: string, version: number): Promise<unknown>;
  /** The org's IANA timezone, or null when unset. */
  orgTimezone(): Promise<string | null>;
  /** Every event of the inspection, with `receivedAt` as a `Date`. */
  events(): Promise<RawEvent[]>;
  /** Writes the folded state onto the inspection. */
  write(state: FoldedState): void;
  /** Creates or replaces one conflict document. */
  writeConflict(conflict: FoldedConflict): void;
  /**
   * Marks a stored conflict that the log no longer produces as withdrawn
   * (only possible when an event's receipt time sorts it before events that
   * were folded earlier). Never deletes it.
   */
  withdrawConflict(conflictId: string): void;
}

export type FoldOutcome =
  | { outcome: "folded"; revision: number; digest: string; openConflicts: number; conflictWrites: number }
  | { outcome: "unchanged"; revision: number; digest: string; openConflicts: number }
  | { outcome: "inspection_not_found" }
  | { outcome: "closed"; status: string }
  | { outcome: "template_unavailable"; templateId: string; templateVersion: number };

/**
 * Folds every event of an inspection into its state, in one transaction.
 *
 * Called by the event trigger for each new event. Redelivered or concurrent
 * triggers are harmless: each reads the full log, so the last one to commit
 * has seen every event, and a fold that would produce the stored digest
 * writes nothing (no revision bump, no timestamp churn).
 *
 * Inspections that are no longer open (submitted, approved) are left
 * alone (`closed`).
 *
 * Conflict documents are written in the same transaction, and only those
 * whose content changed since the last write, so a fold without new
 * conflicts costs no extra writes.
 */
export async function foldInspection(store: FoldStore, orgId: string, inspectionId: string): Promise<FoldOutcome> {
  return store.transaction(orgId, inspectionId, async (tx) => {
    const inspection = await tx.inspection();
    if (inspection === null) return { outcome: "inspection_not_found" };
    // Submitted (or later) inspections hold the authoritative result written
    // by `submitInspection`; a redelivered trigger must not replace it with
    // the preview. The rules accept no new events once submitted.
    if (!OPEN_STATUSES.includes(inspection.status)) return { outcome: "closed", status: inspection.status };

    let template: TemplateVersion;
    try {
      template = parseTemplate(await tx.templateVersion(inspection.templateId, inspection.templateVersion));
    } catch (error) {
      if (!(error instanceof TemplateValidationError)) throw error;
      return {
        outcome: "template_unavailable",
        templateId: inspection.templateId,
        templateVersion: inspection.templateVersion,
      };
    }

    const timeZone = (await tx.orgTimezone()) ?? "UTC";
    const state = foldEvents(inspection, template, timeZone, await tx.events());
    if (state.digest === inspection.foldDigest) {
      return { outcome: "unchanged", revision: state.revision, digest: state.digest, openConflicts: state.openConflicts };
    }
    tx.write(state);
    let conflictWrites = 0;
    for (const conflict of state.conflicts) {
      if (inspection.conflictDigests[conflict.conflictId] === conflict.digest) continue;
      tx.writeConflict(conflict);
      conflictWrites++;
    }
    const current = new Set(state.conflicts.map((conflict) => conflict.conflictId));
    for (const conflictId of Object.keys(inspection.conflictDigests).sort()) {
      if (current.has(conflictId)) continue;
      tx.withdrawConflict(conflictId);
      conflictWrites++;
    }
    return {
      outcome: "folded",
      revision: state.revision,
      digest: state.digest,
      openConflicts: state.openConflicts,
      conflictWrites,
    };
  });
}
