import { assertFails, assertSucceeds, type RulesTestEnvironment } from "@firebase/rules-unit-testing";
import { Timestamp, doc, setDoc } from "firebase/firestore";
import {
  deleteObject,
  getBytes,
  getMetadata,
  listAll,
  ref,
  updateMetadata,
  uploadBytes,
  type FirebaseStorage,
} from "firebase/storage";
import { afterAll, beforeAll, beforeEach, describe, it } from "vitest";

import { claims, otherOrgClaims, startRulesEnv } from "./env.js";

let env: RulesTestEnvironment;

const photo = new Uint8Array([0xff, 0xd8, 0xff, 0xd9]); // smallest JPEG markers
const INSPECTION = "orgs/acme/inspections/insp_open";
const STORED = `${INSPECTION}/photos/01JFPH0T000000000000000001`;
const paths = [
  `${STORED}/photo.jpg`,
  `${STORED}/thumb.jpg`,
  `${STORED}/original.jpg`,
  `${INSPECTION}/uploads/01JFPH0T000000000000000002`,
  `${INSPECTION}/reports/rep_${"a".repeat(40)}.pdf`,
  `${INSPECTION}/reports/rep_${"a".repeat(40)}.PDF`,
  `${INSPECTION}/reports/draft.pdf`,
  "orgs/acme/inspections/insp-1/photos/photo-1.jpg",
  "orgs/acme/reports/report-1.pdf",
  "public/logo.png",
];
const [photoPath, thumbPath, otherFile, uploadPath, reportPath, ...closedPaths] = paths as [
  string,
  string,
  string,
  string,
  string,
  ...string[],
];

const inspection = (assignees: string[], status: string) => ({
  assetId: "acme-asset-001",
  siteId: "acme-harbor-a",
  templateId: "extinguisher-quarterly",
  templateVersion: 1,
  assignees,
  status,
  dueAt: Timestamp.fromDate(new Date("2026-12-10T16:00:00Z")),
  revision: 2,
  result: null,
  score: null,
  createdBy: "u-supervisor",
  requestHash: "x",
});

beforeAll(async () => {
  env = await startRulesEnv();
});

afterAll(async () => {
  await env.cleanup();
});

beforeEach(async () => {
  await env.clearStorage();
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await setDoc(doc(db, INSPECTION), inspection(["u-luis", "u-marta"], "in_progress"));
    await setDoc(doc(db, "orgs/acme/inspections/insp_assigned"), inspection(["u-luis"], "assigned"));
    await setDoc(doc(db, "orgs/acme/inspections/insp_submitted"), inspection(["u-luis"], "submitted"));
    await setDoc(doc(db, "orgs/acme/inspections/insp_marta"), inspection(["u-marta"], "in_progress"));
    for (const path of paths) {
      await uploadBytes(ref(ctx.storage(), path), photo, { contentType: "image/jpeg" });
    }
  });
});

const callers = [
  ["anonymous", () => env.unauthenticatedContext()],
  ["signed in without claims", () => env.authenticatedContext("user-1")],
  ["technician", () => env.authenticatedContext("u-luis", claims.technician)],
  ["supervisor", () => env.authenticatedContext("sup-1", claims.supervisor)],
  ["client viewer", () => env.authenticatedContext("cv-1", claims.clientViewer)],
  ["admin", () => env.authenticatedContext("admin-1", claims.admin)],
] as const;

const luis = () => env.authenticatedContext("u-luis", claims.technician).storage();

let idCounter = 100;
/** A fresh ULID-shaped photo ID per call. */
function nextId(): string {
  idCounter += 1;
  return `01JFPH0T${String(idCounter).padStart(18, "0")}`;
}

function upload(
  storage: FirebaseStorage,
  options: {
    inspectionId?: string;
    photoId?: string;
    bytes?: Uint8Array;
    contentType?: string;
    metadata?: Record<string, string> | undefined;
  } = {},
) {
  const path = `orgs/acme/inspections/${options.inspectionId ?? "insp_open"}/uploads/${options.photoId ?? nextId()}`;
  const customMetadata = "metadata" in options ? options.metadata : { questionId: "seal_condition", uploadedBy: "u-luis" };
  return uploadBytes(ref(storage, path), options.bytes ?? photo, {
    contentType: options.contentType ?? "image/jpeg",
    ...(customMetadata === undefined ? {} : { customMetadata }),
  });
}

describe("Storage rules deny by default", () => {
  it("lets the seed bypass rules, so denials below come from the rules", async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await assertSucceeds(getMetadata(ref(ctx.storage(), paths[0]!)));
    });
  });

  describe.each(callers)("%s", (_name, context) => {
    it.each([uploadPath, otherFile, ...closedPaths])("cannot read %s", async (path) => {
      const storage = context().storage();
      await assertFails(getBytes(ref(storage, path)));
      await assertFails(getMetadata(ref(storage, path)));
    });

    it.each(paths)("cannot upload over, change or delete %s", async (path) => {
      const storage = context().storage();
      await assertFails(uploadBytes(ref(storage, path), photo, { contentType: "image/jpeg" }));
      await assertFails(updateMetadata(ref(storage, path), { customMetadata: { questionId: "x" } }));
      await assertFails(deleteObject(ref(storage, path)));
    });

    it("cannot write outside the upload folder or list folders", async () => {
      const storage = context().storage();
      await assertFails(
        uploadBytes(ref(storage, `${INSPECTION}/photos/01JFPH0T000000000000000009/photo.jpg`), photo, {
          contentType: "image/jpeg",
        }),
      );
      await assertFails(uploadBytes(ref(storage, "orgs/acme/new.jpg"), photo, { contentType: "image/jpeg" }));
      await assertFails(listAll(ref(storage, "orgs/acme")));
      await assertFails(listAll(ref(storage, `${INSPECTION}/uploads`)));
      await assertFails(listAll(ref(storage, `${STORED}`)));
    });
  });
});

describe("photo uploads", () => {
  it("an assigned technician uploads a JPEG to an open inspection", async () => {
    await assertSucceeds(upload(luis()));
    await assertSucceeds(upload(luis(), { inspectionId: "insp_assigned" }));
    await assertSucceeds(
      upload(env.authenticatedContext("u-marta", claims.technician).storage(), {
        metadata: { questionId: "seal_condition", uploadedBy: "u-marta" },
      }),
    );
  });

  it("accepts the size limit exactly and refuses one byte more or an empty file", async () => {
    const limit = 8 * 1024 * 1024;
    const bytes = new Uint8Array(limit);
    bytes.set(photo);
    await assertSucceeds(upload(luis(), { bytes }));
    const over = new Uint8Array(limit + 1);
    over.set(photo);
    await assertFails(upload(luis(), { bytes: over }));
    await assertFails(upload(luis(), { bytes: new Uint8Array(0) }));
  });

  it.each(["image/png", "image/heic", "image/svg+xml", "text/html", "application/octet-stream", "image/jpeg; x=1"])(
    "refuses content type %s",
    async (contentType) => {
      await assertFails(upload(luis(), { contentType }));
    },
  );

  it.each([
    ["no metadata", undefined],
    ["no question", { uploadedBy: "u-luis" }],
    ["no uploader", { questionId: "seal_condition" }],
    ["another user as uploader", { questionId: "seal_condition", uploadedBy: "u-marta" }],
    ["a path-like question ID", { questionId: "../seal", uploadedBy: "u-luis" }],
    ["a too long question ID", { questionId: "q".repeat(65), uploadedBy: "u-luis" }],
    ["extra metadata (e.g. location)", { questionId: "seal_condition", uploadedBy: "u-luis", gps: "40.4,-3.7" }],
  ])("refuses an upload with %s", async (_name, metadata) => {
    await assertFails(upload(luis(), { metadata }));
  });

  it.each(["not-a-ulid", "01jfph0t000000000000000003", "81JFPH0T000000000000000003", "01JFPH0T00000000000000000"])(
    "refuses photo ID %s",
    async (photoId) => {
      await assertFails(upload(luis(), { photoId }));
    },
  );

  it("refuses inspections the technician is not assigned to, closed ones and missing ones", async () => {
    await assertFails(upload(luis(), { inspectionId: "insp_marta" }));
    await assertFails(upload(luis(), { inspectionId: "insp_submitted" }));
    await assertFails(upload(luis(), { inspectionId: "insp_missing" }));
  });

  it("refuses other roles and other orgs", async () => {
    for (const context of [
      env.authenticatedContext("u-luis", otherOrgClaims.technician),
      env.authenticatedContext("u-luis", claims.supervisor),
      env.authenticatedContext("u-luis", claims.admin),
      env.authenticatedContext("u-luis", claims.clientViewer),
      env.authenticatedContext("u-luis"),
      env.unauthenticatedContext(),
    ]) {
      await assertFails(upload(context.storage()));
    }
  });

  it("accepts a photo ID once: a retry after success is refused, nothing is overwritten", async () => {
    const photoId = nextId();
    await assertSucceeds(upload(luis(), { photoId }));
    await assertFails(upload(luis(), { photoId }));
    await assertFails(
      upload(env.authenticatedContext("u-marta", claims.technician).storage(), {
        photoId,
        metadata: { questionId: "seal_condition", uploadedBy: "u-marta" },
      }),
    );
  });

  it("never lets the uploader read the upload back", async () => {
    const photoId = nextId();
    await assertSucceeds(upload(luis(), { photoId }));
    await assertFails(getBytes(ref(luis(), `${INSPECTION}/uploads/${photoId}`)));
  });
});

describe("upload path spoofing", () => {
  it("refuses another org's inspection even when it lists the same user ID", async () => {
    await env.withSecurityRulesDisabled(async (ctx) => {
      await setDoc(doc(ctx.firestore(), "orgs/globex/inspections/insp_open"), inspection(["u-luis"], "in_progress"));
    });
    const path = `orgs/globex/inspections/insp_open/uploads/${nextId()}`;
    const metadata = { contentType: "image/jpeg", customMetadata: { questionId: "seal_condition", uploadedBy: "u-luis" } };
    await assertFails(uploadBytes(ref(luis(), path), photo, metadata));
    // The globex technician with that ID is let in: access follows the
    // claims and the path's own inspection, never the uploader's org.
    await assertSucceeds(
      uploadBytes(ref(env.authenticatedContext("u-luis", otherOrgClaims.technician).storage(), path), photo, metadata),
    );
  });

  it.each([
    (id: string) => `${INSPECTION}/uploads/${id}/extra`,
    (id: string) => `${INSPECTION}/uploads/${id}.jpg`,
    (id: string) => `${INSPECTION}/upload/${id}`,
    (id: string) => `${INSPECTION}/photos/${id}/photo.jpg`,
    (id: string) => `${INSPECTION}/photos/${id}/thumb.jpg`,
    (id: string) => `orgs/acme/inspections/insp_open/events/${id}`,
    (id: string) => `orgs/acme/uploads/${id}`,
  ])("refuses a well-formed upload written to %s", async (pathFor) => {
    const path = pathFor(nextId());
    await assertFails(
      uploadBytes(ref(luis(), path), photo, {
        contentType: "image/jpeg",
        customMetadata: { questionId: "seal_condition", uploadedBy: "u-luis" },
      }),
    );
  });

  it.each(["IMAGE/JPEG", "image/jpg", "image/pjpeg", " image/jpeg"])(
    "refuses the content type %j (only the exact image/jpeg passes)",
    async (contentType) => {
      await assertFails(upload(luis(), { contentType }));
    },
  );

  it("refuses an uploader that differs only in case", async () => {
    await assertFails(upload(luis(), { metadata: { questionId: "seal_condition", uploadedBy: "U-LUIS" } }));
  });
});

describe("processed photos", () => {
  it.each([photoPath, thumbPath])("assignees, supervisors and admins read %s", async (path) => {
    for (const context of [
      env.authenticatedContext("u-luis", claims.technician),
      env.authenticatedContext("u-marta", claims.technician),
      env.authenticatedContext("sup-1", claims.supervisor),
      env.authenticatedContext("admin-1", claims.admin),
    ]) {
      await assertSucceeds(getBytes(ref(context.storage(), path)));
    }
  });

  it.each([photoPath, thumbPath])("other technicians, client viewers and other orgs cannot read %s", async (path) => {
    for (const context of [
      env.authenticatedContext("u-ana", claims.technician),
      env.authenticatedContext("cv-1", claims.clientViewer),
      env.authenticatedContext("u-luis", otherOrgClaims.technician),
      env.authenticatedContext("sup-x", otherOrgClaims.supervisor),
      env.authenticatedContext("admin-x", otherOrgClaims.admin),
    ]) {
      await assertFails(getBytes(ref(context.storage(), path)));
    }
  });
});

describe("approved report PDFs", () => {
  it("supervisors and admins of the org read a report PDF", async () => {
    for (const context of [
      env.authenticatedContext("sup-1", claims.supervisor),
      env.authenticatedContext("admin-1", claims.admin),
    ]) {
      await assertSucceeds(getBytes(ref(context.storage(), reportPath)));
    }
  });

  it("technicians, client viewers, other orgs and anonymous callers cannot read it", async () => {
    for (const context of [
      env.unauthenticatedContext(),
      env.authenticatedContext("user-1"),
      env.authenticatedContext("u-luis", claims.technician),
      env.authenticatedContext("cv-1", claims.clientViewer),
      env.authenticatedContext("sup-x", otherOrgClaims.supervisor),
      env.authenticatedContext("admin-x", otherOrgClaims.admin),
    ]) {
      await assertFails(getBytes(ref(context.storage(), reportPath)));
    }
  });

  it("nobody writes, replaces or lists reports", async () => {
    for (const context of [
      env.authenticatedContext("sup-1", claims.supervisor),
      env.authenticatedContext("admin-1", claims.admin),
    ]) {
      const storage = context.storage();
      await assertFails(uploadBytes(ref(storage, reportPath), photo, { contentType: "application/pdf" }));
      await assertFails(
        uploadBytes(ref(storage, `${INSPECTION}/reports/rep_${"b".repeat(40)}.pdf`), photo, { contentType: "application/pdf" }),
      );
      await assertFails(deleteObject(ref(storage, reportPath)));
      await assertFails(listAll(ref(storage, `${INSPECTION}/reports`)));
    }
  });
});
