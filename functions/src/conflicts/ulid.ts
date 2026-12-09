import { randomBytes } from "node:crypto";

/** Crockford base32, the ULID alphabet. */
const ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";

/**
 * A ULID: 48-bit millisecond time then 80 random bits, 26 characters.
 * Server-written events use the same ID format as device events, so the
 * rules' and the fold's ID checks apply to every event alike.
 */
export function newUlid(now: Date = new Date(), random: Uint8Array = randomBytes(10)): string {
  let time = now.getTime();
  if (!Number.isInteger(time) || time < 0 || time >= 2 ** 48) throw new RangeError("time outside the ULID range");
  let timePart = "";
  for (let i = 0; i < 10; i++) {
    timePart = ALPHABET[time % 32] + timePart;
    time = Math.floor(time / 32);
  }
  let bits = 0n;
  for (const byte of random.subarray(0, 10)) bits = (bits << 8n) | BigInt(byte);
  let randomPart = "";
  for (let i = 0; i < 16; i++) {
    randomPart = ALPHABET[Number(bits & 31n)] + randomPart;
    bits >>= 5n;
  }
  return timePart + randomPart;
}
