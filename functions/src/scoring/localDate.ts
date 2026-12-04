/**
 * Calendar dates without time or zone (`YYYY-MM-DD`), as used for completion
 * and re-inspection dates. Mirrors `LocalDate` in `fieldproof_core`.
 */

const PATTERN = /^(\d{4})-(\d{2})-(\d{2})$/;

export interface LocalDateParts {
  year: number;
  month: number;
  day: number;
}

/** Parses a real date in years 2000–2999, or returns null. */
export function parseLocalDate(text: string): LocalDateParts | null {
  const match = PATTERN.exec(text);
  if (match === null) return null;
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  if (year < 2000 || year > 2999) return null;
  const utc = new Date(Date.UTC(year, month - 1, day));
  if (utc.getUTCFullYear() !== year || utc.getUTCMonth() !== month - 1 || utc.getUTCDate() !== day) return null;
  return { year, month, day };
}

function format(year: number, month: number, day: number): string {
  return `${String(year).padStart(4, "0")}-${String(month).padStart(2, "0")}-${String(day).padStart(2, "0")}`;
}

/** The date `days` calendar days after `date`. Throws for an invalid date. */
export function addDays(date: string, days: number): string {
  const parts = parseLocalDate(date);
  if (parts === null) throw new RangeError(`Not a valid YYYY-MM-DD date: ${date}`);
  const utc = new Date(Date.UTC(parts.year, parts.month - 1, parts.day + days));
  return format(utc.getUTCFullYear(), utc.getUTCMonth() + 1, utc.getUTCDate());
}

/**
 * The calendar date of `instant` in the IANA `timeZone` (the org's zone), so
 * an inspection finished at 23:30 in Bogotá counts for that day even though
 * it is already the next day in UTC.
 */
export function localDateIn(instant: Date, timeZone: string): string {
  if (Number.isNaN(instant.getTime())) throw new RangeError("Invalid instant.");
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(instant);
  const get = (type: string) => Number(parts.find((part) => part.type === type)?.value);
  return format(get("year"), get("month"), get("day"));
}
