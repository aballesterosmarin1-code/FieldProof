import { createHash } from "node:crypto";

import sharp from "sharp";

/** Limits for uploaded photos; the Storage rules enforce the byte size too. */
export const PHOTO_LIMITS = {
  /** Largest upload the rules accept. */
  maxBytes: 8 * 1024 * 1024,
  /** Smallest side of a usable photo. */
  minSide: 64,
  /** Largest side and pixel count we decode at all (decompression bombs). */
  maxSide: 12_000,
  maxPixels: 50_000_000,
  /** Long side of the stored photo and of its thumbnail. */
  storedSide: 2048,
  thumbSide: 320,
  /** JPEG quality of both outputs. */
  quality: 82,
} as const;

/** Why an upload was not accepted; stored on the photo document. */
export type PhotoRejection =
  | "empty"
  | "too_large"
  | "not_jpeg"
  | "unreadable"
  | "too_small"
  | "too_many_pixels";

export interface ProcessedImage {
  bytes: Buffer;
  width: number;
  height: number;
  /** Hex SHA-256 of `bytes`. */
  sha256: string;
}

export type ProcessResult =
  | { ok: true; photo: ProcessedImage; thumb: ProcessedImage }
  | { ok: false; reason: PhotoRejection };

const JPEG_START = [0xff, 0xd8, 0xff];

function sha256(bytes: Buffer): string {
  return createHash("sha256").update(bytes).digest("hex");
}

async function encode(pipeline: sharp.Sharp): Promise<ProcessedImage> {
  const { data, info } = await pipeline.toBuffer({ resolveWithObject: true });
  return { bytes: data, width: info.width, height: info.height, sha256: sha256(data) };
}

/**
 * Checks an uploaded photo and re-encodes it.
 *
 * The bytes must really be a JPEG (the content type is the client's claim).
 * The image is decoded and encoded again, turned upright from its EXIF
 * orientation first, so the outputs carry no metadata at all: no EXIF, GPS,
 * XMP, maker notes, comments or embedded thumbnails. Pixels are never kept
 * from the original file.
 */
export async function processPhoto(input: Buffer): Promise<ProcessResult> {
  if (input.length === 0) return { ok: false, reason: "empty" };
  if (input.length > PHOTO_LIMITS.maxBytes) return { ok: false, reason: "too_large" };
  if (!JPEG_START.every((b, i) => input[i] === b)) return { ok: false, reason: "not_jpeg" };

  const options: sharp.SharpOptions = {
    limitInputPixels: PHOTO_LIMITS.maxPixels,
    failOn: "error",
    sequentialRead: true,
  };
  let meta: sharp.Metadata;
  try {
    // Reading the header decodes no pixels, so it runs without the pixel
    // limit; a too large image is then reported as such, not as unreadable.
    meta = await sharp(input, { ...options, limitInputPixels: false }).metadata();
  } catch {
    return { ok: false, reason: "unreadable" };
  }
  if (meta.format !== "jpeg") return { ok: false, reason: "not_jpeg" };
  const width = meta.width ?? 0;
  const height = meta.height ?? 0;
  if (width > PHOTO_LIMITS.maxSide || height > PHOTO_LIMITS.maxSide || width * height > PHOTO_LIMITS.maxPixels) {
    return { ok: false, reason: "too_many_pixels" };
  }
  if (Math.min(width, height) < PHOTO_LIMITS.minSide) return { ok: false, reason: "too_small" };

  const resized = (side: number) =>
    sharp(input, options)
      .rotate()
      .resize({ width: side, height: side, fit: "inside", withoutEnlargement: true })
      .jpeg({ quality: PHOTO_LIMITS.quality, mozjpeg: true });
  try {
    const photo = await encode(resized(PHOTO_LIMITS.storedSide));
    const thumb = await encode(resized(PHOTO_LIMITS.thumbSide));
    return { ok: true, photo, thumb };
  } catch {
    // Truncated or corrupt scan data only shows up while decoding.
    return { ok: false, reason: "unreadable" };
  }
}
