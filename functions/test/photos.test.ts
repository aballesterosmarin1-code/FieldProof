import sharp from "sharp";
import { describe, expect, it } from "vitest";

import { acceptPhoto, photoPaths, type PhotoDoc, type PhotoStore } from "../src/photos/acceptPhoto.js";
import { PHOTO_LIMITS, processPhoto } from "../src/photos/processPhoto.js";

/** A camera-like JPEG: EXIF with GPS, orientation, maker and a comment. */
async function cameraJpeg(width = 400, height = 300, orientation = 1): Promise<Buffer> {
  return sharp({ create: { width, height, channels: 3, background: { r: 200, g: 40, b: 40 } } })
    .jpeg({ quality: 90 })
    .withMetadata({ orientation })
    .withExifMerge({
      IFD0: { Make: "Acme Phones", Model: "Field 9", Copyright: "Luis Pérez" },
      IFD3: { GPSLatitudeRef: "N", GPSLatitude: "40/1 25/1 0/1", GPSLongitudeRef: "W", GPSLongitude: "3/1 42/1 0/1" },
    })
    .toBuffer();
}

describe("processPhoto", () => {
  it("re-encodes without EXIF, GPS, XMP or ICC data", async () => {
    const input = await cameraJpeg();
    const before = await sharp(input).metadata();
    expect(before.exif).toBeDefined();
    expect(input.includes(Buffer.from("Acme Phones"))).toBe(true);

    const result = await processPhoto(input);
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    for (const out of [result.photo, result.thumb]) {
      const meta = await sharp(out.bytes).metadata();
      expect(meta.format).toBe("jpeg");
      expect(meta.exif).toBeUndefined();
      expect(meta.xmp).toBeUndefined();
      expect(meta.icc).toBeUndefined();
      expect(meta.orientation).toBeUndefined();
      for (const text of ["Acme Phones", "Field 9", "Luis", "Exif", "GPS"]) {
        expect(out.bytes.includes(Buffer.from(text))).toBe(false);
      }
      // No APP1 (EXIF/XMP) or APP13 segment at all.
      expect(out.bytes.includes(Buffer.from([0xff, 0xe1]))).toBe(false);
      expect(out.bytes.includes(Buffer.from([0xff, 0xed]))).toBe(false);
    }
    expect(result.photo).toMatchObject({ width: 400, height: 300 });
    expect(result.thumb).toMatchObject({ width: 320, height: 240 });
    expect(result.photo.sha256).toMatch(/^[0-9a-f]{64}$/);
  });

  it("turns photos upright from their EXIF orientation before dropping it", async () => {
    // Orientation 6: stored landscape, shown rotated 90° clockwise.
    expect((await sharp(await cameraJpeg(400, 300, 6)).metadata()).orientation).toBe(6);
    const result = await processPhoto(await cameraJpeg(400, 300, 6));
    expect(result.ok && [result.photo.width, result.photo.height]).toEqual([300, 400]);
    expect(result.ok && [result.thumb.width, result.thumb.height]).toEqual([240, 320]);
  });

  it("shrinks large photos to the stored size and never enlarges small ones", async () => {
    const large = await processPhoto(await cameraJpeg(4000, 3000));
    expect(large.ok && [large.photo.width, large.photo.height]).toEqual([2048, 1536]);
    const small = await processPhoto(await cameraJpeg(200, 100));
    expect(small.ok && [small.photo.width, small.photo.height, small.thumb.width]).toEqual([200, 100, 200]);
  });

  it("gives the same output for the same upload", async () => {
    const input = await cameraJpeg();
    const [a, b] = await Promise.all([processPhoto(input), processPhoto(input)]);
    expect(a.ok && b.ok && a.photo.sha256 === b.photo.sha256).toBe(true);
  });

  it.each([
    ["an empty file", async () => Buffer.alloc(0), "empty"],
    ["a file over the size limit", async () => Buffer.alloc(PHOTO_LIMITS.maxBytes + 1, 0xff), "too_large"],
    ["a PNG", async () => sharp({ create: { width: 100, height: 100, channels: 3, background: "blue" } }).png().toBuffer(), "not_jpeg"],
    ["text named .jpg", async () => Buffer.from("<html>not a photo</html>"), "not_jpeg"],
    ["a JPEG header with garbage", async () => Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(500, 7)]), "unreadable"],
    ["a truncated JPEG", async () => (await cameraJpeg(800, 600)).subarray(0, 3000), "unreadable"],
    ["a tiny image", async () => cameraJpeg(40, 300), "too_small"],
    ["a decompression bomb", async () => sharp({ create: { width: 12_001, height: 64, channels: 3, background: "white" } }).jpeg().toBuffer(), "too_many_pixels"],
  ])("refuses %s", async (_name, make, reason) => {
    expect(await processPhoto(await make())).toEqual({ ok: false, reason });
  });
});

const PHOTO_ID = "01JFPH0T0000000000000000AA";
const UPLOAD = `orgs/acme/inspections/insp-1/uploads/${PHOTO_ID}`;

function fakeStore(options: {
  inspection?: { status: string; assignees: readonly string[] } | null | undefined;
  upload?: Buffer | null;
}) {
  const objects = new Map<string, Buffer>();
  if (options.upload !== null && options.upload !== undefined) objects.set(UPLOAD, options.upload);
  const docs = new Map<string, PhotoDoc>();
  const calls: string[] = [];
  const store: PhotoStore = {
    async download(path) {
      calls.push(`download ${path}`);
      return objects.get(path) ?? null;
    },
    async save(path, bytes) {
      calls.push(`save ${path}`);
      objects.set(path, bytes);
    },
    async remove(path) {
      calls.push(`remove ${path}`);
      objects.delete(path);
    },
    async inspection() {
      const found = options.inspection === undefined ? { status: "in_progress", assignees: ["luis"] } : options.inspection;
      return found === null ? null : { status: found.status, assignees: [...found.assignees] };
    },
    async photoExists(_o, _i, id) {
      return docs.has(id);
    },
    async createPhoto(_o, _i, id, doc) {
      calls.push(`create ${id}`);
      if (docs.has(id)) return false;
      docs.set(id, doc);
      return true;
    },
  };
  return { store, objects, docs, calls };
}

const meta = { questionId: "seal_condition", uploadedBy: "luis" };

describe("acceptPhoto", () => {
  it("stores the cleaned photo and thumbnail, records it and removes the upload", async () => {
    const { store, objects, docs, calls } = fakeStore({ upload: await cameraJpeg() });
    const result = await acceptPhoto(store, { name: UPLOAD, metadata: meta, timeCreated: "2026-12-11T09:00:00.000Z" });
    expect(result).toEqual({ outcome: "accepted", orgId: "acme", inspectionId: "insp-1", photoId: PHOTO_ID });
    const paths = photoPaths("acme", "insp-1", PHOTO_ID);
    expect([...objects.keys()].sort()).toEqual([paths.photo, paths.thumb]);
    expect((await sharp(objects.get(paths.photo)!).metadata()).exif).toBeUndefined();
    expect(docs.get(PHOTO_ID)).toMatchObject({
      status: "accepted",
      questionId: "seal_condition",
      uploadedBy: "luis",
      uploadedAt: "2026-12-11T09:00:00.000Z",
      photoPath: paths.photo,
      thumbPath: paths.thumb,
      width: 400,
      height: 300,
      thumbWidth: 320,
      reason: null,
    });
    // The document is written after both files and before the upload goes.
    expect(calls.slice(-4)).toEqual([`save ${paths.photo}`, `save ${paths.thumb}`, `create ${PHOTO_ID}`, `remove ${UPLOAD}`]);
  });

  it("skips redelivered events without touching the stored photo", async () => {
    const { store, objects, docs, calls } = fakeStore({ upload: await cameraJpeg() });
    await acceptPhoto(store, { name: UPLOAD, metadata: meta });
    const stored = new Map(objects);
    calls.length = 0;
    const again = await acceptPhoto(store, { name: UPLOAD, metadata: meta });
    expect(again.outcome).toBe("duplicate");
    expect(objects).toEqual(stored);
    expect(docs.size).toBe(1);
    expect(calls).toEqual([`remove ${UPLOAD}`]);
  });

  it("treats a concurrent delivery that created the document first as a duplicate", async () => {
    const { store, docs } = fakeStore({ upload: await cameraJpeg() });
    const results = await Promise.all([1, 2, 3].map(() => acceptPhoto(store, { name: UPLOAD, metadata: meta })));
    expect(results.map((r) => r.outcome).sort()).toEqual(["accepted", "duplicate", "duplicate"]);
    expect(docs.size).toBe(1);
  });

  it("ignores objects outside the upload folder and bad photo IDs", async () => {
    const { store, calls } = fakeStore({ upload: await cameraJpeg() });
    for (const name of [
      photoPaths("acme", "insp-1", PHOTO_ID).photo,
      "orgs/acme/inspections/insp-1/uploads/not-a-ulid",
      `orgs/acme/inspections/insp-1/uploads/${PHOTO_ID}/extra`,
      `orgs/acme/reports/${PHOTO_ID}`,
    ]) {
      expect(await acceptPhoto(store, { name, metadata: meta })).toEqual({ outcome: "ignored" });
    }
    expect(calls).toEqual([]);
  });

  it.each([
    ["missing metadata", {}, undefined, "bad_metadata"],
    ["a malformed question ID", { ...meta, questionId: "../x" }, undefined, "bad_metadata"],
    ["a deleted inspection", meta, null, "inspection_not_found"],
    ["a submitted inspection", meta, { status: "submitted", assignees: ["luis"] }, "inspection_closed"],
    ["an uploader no longer assigned", meta, { status: "in_progress", assignees: ["marta"] }, "not_assigned"],
  ] as const)("rejects an upload with %s and keeps nothing", async (_name, metadata, inspection, reason) => {
    const { store, objects, docs } = fakeStore({ upload: await cameraJpeg(), inspection });
    const result = await acceptPhoto(store, { name: UPLOAD, metadata });
    expect(result).toMatchObject({ outcome: "rejected", reason });
    expect(objects.size).toBe(0);
    expect(docs.get(PHOTO_ID)).toMatchObject({ status: "rejected", reason });
  });

  it("rejects a file that is not a usable JPEG and records why", async () => {
    const { store, objects, docs } = fakeStore({ upload: Buffer.from("GIF89a....") });
    expect(await acceptPhoto(store, { name: UPLOAD, metadata: meta })).toMatchObject({ outcome: "rejected", reason: "not_jpeg" });
    expect(objects.size).toBe(0);
    expect(docs.get(PHOTO_ID)).toEqual({
      status: "rejected",
      questionId: "seal_condition",
      uploadedBy: "luis",
      uploadedAt: null,
      reason: "not_jpeg",
    });
  });

  it("stores no metadata value it cannot vouch for on a rejection", async () => {
    const { store, docs } = fakeStore({ upload: await cameraJpeg() });
    await acceptPhoto(store, { name: UPLOAD, metadata: { questionId: "a".repeat(65), uploadedBy: "x/y" } });
    expect(docs.get(PHOTO_ID)).toMatchObject({ questionId: null, uploadedBy: null, reason: "bad_metadata" });
  });

  it("does nothing more when the upload is already gone", async () => {
    const { store, docs } = fakeStore({ upload: null });
    expect((await acceptPhoto(store, { name: UPLOAD, metadata: meta })).outcome).toBe("duplicate");
    expect(docs.size).toBe(0);
  });
});
