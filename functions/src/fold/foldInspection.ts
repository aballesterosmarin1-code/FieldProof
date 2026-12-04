import { parseTemplate, TemplateValidationError, type TemplateVersion } from "../scoring/template.js";
import { foldEvents, type FoldedState, type RawEvent } from "./foldEvents.js";

/** The stored inspection, as far as folding needs it. */
export interface StoredInspection {
  status: string;
  templateId: string;
  templateVersion: number;
  assignees: string[];
  /** `fold.digest` of the last write, if any. */
  foldDigest: string | null;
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
}

export type FoldOutcome =
  | { outcome: "folded"; revision: number; digest: string }
  | { outcome: "unchanged"; revision: number; digest: string }
  | { outcome: "inspection_not_found" }
  | { outcome: "template_unavailable"; templateId: string; templateVersion: number };

/**
 * Folds every event of an inspection into its state, in one transaction.
 *
 * Called by the event trigger for each new event. Redelivered or concurrent
 * triggers are harmless: each reads the full log, so the last one to commit
 * has seen every event, and a fold that would produce the stored digest
 * writes nothing (no revision bump, no timestamp churn).
 */
export async function foldInspection(store: FoldStore, orgId: string, inspectionId: string): Promise<FoldOutcome> {
  return store.transaction(orgId, inspectionId, async (tx) => {
    const inspection = await tx.inspection();
    if (inspection === null) return { outcome: "inspection_not_found" };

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
      return { outcome: "unchanged", revision: state.revision, digest: state.digest };
    }
    tx.write(state);
    return { outcome: "folded", revision: state.revision, digest: state.digest };
  });
}
