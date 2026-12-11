import sharp from "sharp";
import { describe, expect, it } from "vitest";

import { acceptPhoto, photoPaths, type PhotoDoc, type PhotoStore } from "../src/photos/acceptPhoto.js";
import { PHOTO_LIMITS, processPhoto } from "../src/photos/processPhoto.js";

// Abuse cases for the photo pipeline (docs/photos/policy.md): files that
// are not what they claim, metadata hidden in other JPEG segments, data
// appended to a valid photo, and object names built to escape the upload
// folder. The Storage rules stop most of these at upload time; the function
// must hold on its own, because rules only see the claimed content type.

const PHOTO_ID = "01JFPH0T0000000000000000AB";
const meta = { questionId: "seal_condition", uploadedBy: "luis" };

async function plainJpeg(width = 320, height = 240): Promise<Buffer> {
  return sharp({ create: { width, height, channels: 3, background: { r: 30, g: 120, b: 200 } } })
    .jpeg({ quality: 90 })
    .toBuffer();
}

/** Inserts a marker segment right after the start-of-image marker. */
function withSegment(jpeg: Buffer, marker: number, payload: Buffer): Buffer {
  const length = payload.length + 2;
  const header = Buffer.from([0xff, marker, length >> 8, length & 0xff]);
  return Buffer.concat([jpeg.subarray(0, 2), header, payload, jpeg.subarray(2)]);
}

const SECRET = "SECRET-7f3a";

/** Segments where cameras and editors hide text, each carrying SECRET. */
const hiddenSegments: [string, number, Buffer][] = [
  ["a comment (COM)", 0xfe, Buffer.from(`${SECRET} Luis Perez +34 600 000 000`)],
  [
    "XMP with GPS (APP1)",
    0xe1,
    Buffer.from(
      "http://ns.adobe.com/xap/1.0/\0" +
        `<x:xmpmeta xmlns:x="adobe:ns:meta/"><exif:GPSLatitude>40,25.0N</exif:GPSLatitude>${SECRET}</x:xmpmeta>`,
    ),
  ],
  ["Photoshop IPTC (APP13)", 0xed, Buffer.from(`Photoshop 3.0\u00008BIM\u0004\u0004\u0000\u0000${SECRET}`)],
  ["a vendor segment (APP15)", 0xef, Buffer.from(`${SECRET} maker notes`)],
  ["an Adobe segment (APP14)", 0xee, Buffer.from(`Adobe\u0000d\u0000\u0000\u0000\u0000\u0001${SECRET}`)],
];

function storeFor(options: {
  objects: Map<string, Buffer>;
  inspections?: Record<string, { status: string; assignees: string[] }>;
}) {
  const docs = new Map<string, PhotoDoc>();
  const calls: string[] = [];
  const inspections = options.inspections ?? { "acme/insp-1": { status: "in_progress", assignees: ["luis"] } };
  const store: PhotoStore = {
    async download(path) {
      calls.push(`download ${path}`);
      return options.objects.get(path) ?? null;
    },
    async save(path, bytes) {
      calls.push(`save ${path}`);
      options.objects.set(path, bytes);
    },
    async remove(path) {
      calls.push(`remove ${path}`);
      options.objects.delete(path);
    },
    async inspection(orgId, inspectionId) {
      calls.push(`inspection ${orgId}/${inspectionId}`);
      return inspections[`${orgId}/${inspectionId}`] ?? null;
    },
    async photoExists(orgId, inspectionId, photoId) {
      return docs.has(`${orgId}/${inspectionId}/${photoId}`);
    },
    async createPhoto(orgId, inspectionId, photoId, doc) {
      const key = `${orgId}/${inspectionId}/${photoId}`;
      calls.push(`create ${key}`);
      if (docs.has(key)) return false;
      docs.set(key, doc);
      return true;
    },
  };
  return { store, docs, calls };
}

async function run(bytes: Buffer, name = `orgs/acme/inspections/insp-1/uploads/${PHOTO_ID}`) {
  const objects = new Map([[name, bytes]]);
  const { store, docs, calls } = storeFor({ objects });
  const result = await acceptPhoto(store, { name, metadata: meta });
  return { result, objects, docs, calls };
}

describe("metadata hidden outside EXIF", () => {
  it.each(hiddenSegments)("drops %s", async (_name, marker, payload) => {
    const input = withSegment(await plainJpeg(), marker, payload);
    expect(input.includes(Buffer.from(SECRET))).toBe(true);
    const result = await processPhoto(input);
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    for (const out of [result.photo, result.thumb]) {
      expect(out.bytes.includes(Buffer.from(SECRET))).toBe(false);
      expect(out.bytes.includes(Buffer.from("GPSLatitude"))).toBe(false);
      // Entropy-coded data stuffs every 0xFF, so this pair is only a marker.
      expect(out.bytes.includes(Buffer.from([0xff, marker]))).toBe(false);
    }
  });

  it("drops every hidden segment at once and stores only the clean copy", async () => {
    let input = await plainJpeg();
    for (const [, marker, payload] of hiddenSegments) input = withSegment(input, marker, payload);
    const { result, objects, docs } = await run(input);
    expect(result.outcome).toBe("accepted");
    const paths = photoPaths("acme", "insp-1", PHOTO_ID);
    expect([...objects.keys()].sort()).toEqual([paths.photo, paths.thumb]);
    for (const bytes of objects.values()) {
      expect(bytes.includes(Buffer.from(SECRET))).toBe(false);
      const m = await sharp(bytes).metadata();
      expect([m.exif, m.xmp, m.iptc, m.icc, m.comments]).toEqual([undefined, undefined, undefined, undefined, undefined]);
    }
    expect(JSON.stringify(docs.get(`acme/insp-1/${PHOTO_ID}`))).not.toContain(SECRET);
  });
});

describe("files that are not what they claim", () => {
  it("cuts data appended after the end of the image (polyglot files)", async () => {
    const trailer = Buffer.from(`<script>${SECRET}</script>PK\u0003\u0004zip-entry`);
    const input = Buffer.concat([await plainJpeg(), trailer]);
    const result = await processPhoto(input);
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.photo.bytes.includes(Buffer.from(SECRET))).toBe(false);
    expect(result.photo.bytes.includes(Buffer.from("PK"))).toBe(false);
    expect([...result.photo.bytes.subarray(-2)]).toEqual([0xff, 0xd9]);
  });

  it.each([
    ["a PNG", async () => sharp({ create: { width: 80, height: 80, channels: 3, background: "red" } }).png().toBuffer()],
    ["a WebP", async () => sharp({ create: { width: 80, height: 80, channels: 3, background: "red" } }).webp().toBuffer()],
    ["a GIF", async () => Buffer.from("GIF89a\u0001\u0000\u0001\u0000")],
    ["an SVG", async () => Buffer.from(`<svg xmlns="http://www.w3.org/2000/svg"><script>${SECRET}</script></svg>`)],
    ["a HEIC header", async () => Buffer.concat([Buffer.from([0, 0, 0, 0x18]), Buffer.from("ftypheic"), Buffer.alloc(64)])],
    ["a PDF", async () => Buffer.from("%PDF-1.7\n1 0 obj\n")],
    ["an executable", async () => Buffer.concat([Buffer.from([0x7f, 0x45, 0x4c, 0x46]), Buffer.alloc(64)])],
    ["a JPEG behind a GIF header", async () => Buffer.concat([Buffer.from("GIF89a"), await plainJpeg()])],
  ])("refuses %s uploaded as image/jpeg and keeps nothing", async (_name, make) => {
    const { result, objects, docs } = await run(await make());
    expect(result).toMatchObject({ outcome: "rejected", reason: "not_jpeg" });
    expect(objects.size).toBe(0);
    expect(docs.get(`acme/insp-1/${PHOTO_ID}`)).toMatchObject({ status: "rejected", reason: "not_jpeg" });
  });

  it.each([
    ["HTML behind JPEG magic bytes", Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.from(`<html>${SECRET}</html>`)])],
    ["a JPEG header followed by zeros", Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xdb]), Buffer.alloc(4096)])],
    ["only the start and end markers", Buffer.from([0xff, 0xd8, 0xff, 0xd9])],
  ])("refuses %s as unreadable", async (_name, bytes) => {
    const { result, objects } = await run(bytes);
    expect(result).toMatchObject({ outcome: "rejected", reason: "unreadable" });
    expect(objects.size).toBe(0);
  });

  it("refuses an oversized upload before decoding it", async () => {
    const input = Buffer.concat([await plainJpeg(), Buffer.alloc(PHOTO_LIMITS.maxBytes, 0)]);
    const { result, calls } = await run(input);
    expect(result).toMatchObject({ outcome: "rejected", reason: "too_large" });
    expect(calls.filter((c) => c.startsWith("save"))).toEqual([]);
  });

  it.each([
    ["a very tall image", 64, PHOTO_LIMITS.maxSide + 1],
    ["more pixels than allowed", 7100, 7100],
  ])("refuses %s (decompression bomb)", async (_name, width, height) => {
    const input = await sharp({ create: { width, height, channels: 3, background: "white" } }).jpeg({ quality: 10 }).toBuffer();
    expect(input.length).toBeLessThan(PHOTO_LIMITS.maxBytes);
    const { result } = await run(input);
    expect(result).toMatchObject({ outcome: "rejected", reason: "too_many_pixels" });
  });

  it("stores CMYK photos as plain sRGB", async () => {
    const input = await sharp({ create: { width: 200, height: 150, channels: 3, background: "orange" } })
      .toColourspace("cmyk")
      .jpeg()
      .toBuffer();
    expect((await sharp(input).metadata()).space).toBe("cmyk");
    const result = await processPhoto(input);
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    const out = await sharp(result.photo.bytes).metadata();
    expect([out.space, out.channels, out.icc]).toEqual(["srgb", 3, undefined]);
  });
});

describe("object names", () => {
  it.each([
    `orgs/acme/inspections/../uploads/${PHOTO_ID}`,
    `orgs/acme/inspections/./uploads/${PHOTO_ID}`,
    `orgs/../inspections/insp-1/uploads/${PHOTO_ID}`,
    `orgs/acme/inspections/insp-1%2F..%2Fother/uploads/${PHOTO_ID}`,
    `orgs/acme/inspections/insp 1/uploads/${PHOTO_ID}`,
    `orgs/Acme/inspections/insp-1/uploads/${PHOTO_ID}`,
    `orgs/acme/inspections/insp-1/uploads/${PHOTO_ID}.jpg`,
    `/orgs/acme/inspections/insp-1/uploads/${PHOTO_ID}`,
    `orgs/acme//inspections/insp-1/uploads/${PHOTO_ID}`,
    `orgs/acme/inspections/insp-1/uploads/${PHOTO_ID}\n`,
    `orgs/acme/inspections/insp-1/uploads/../photos/${PHOTO_ID}`,
  ])("ignores %j without reading or writing anything", async (name) => {
    const { result, calls, objects } = await run(await plainJpeg(), name);
    expect(result).toEqual({ outcome: "ignored" });
    expect(calls).toEqual([]);
    expect(objects.size).toBe(1);
  });

  it("checks assignment in the org of the path, not the uploader's claim", async () => {
    // luis is assigned in acme; an upload placed under another org's
    // inspection with the same ID is judged against that org only.
    const name = `orgs/globex/inspections/insp-1/uploads/${PHOTO_ID}`;
    const objects = new Map([[name, await plainJpeg()]]);
    const { store, docs, calls } = storeFor({
      objects,
      inspections: {
        "acme/insp-1": { status: "in_progress", assignees: ["luis"] },
        "globex/insp-1": { status: "in_progress", assignees: ["sofia"] },
      },
    });
    expect(await acceptPhoto(store, { name, metadata: meta })).toMatchObject({
      outcome: "rejected",
      orgId: "globex",
      reason: "not_assigned",
    });
    expect(calls).toContain("inspection globex/insp-1");
    expect(calls).not.toContain("inspection acme/insp-1");
    expect(docs.has(`acme/insp-1/${PHOTO_ID}`)).toBe(false);
    expect(objects.size).toBe(0);
  });

  it("never writes outside the inspection's photos folder", async () => {
    const { calls } = await run(await plainJpeg());
    const writes = calls.filter((c) => c.startsWith("save "));
    expect(writes).toEqual([
      `save orgs/acme/inspections/insp-1/photos/${PHOTO_ID}/photo.jpg`,
      `save orgs/acme/inspections/insp-1/photos/${PHOTO_ID}/thumb.jpg`,
    ]);
  });
});
