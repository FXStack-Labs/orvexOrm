// driver/src/mysql/temporal.ts
// DATE, DATETIME and TIMESTAMP become milliseconds, read in the configured time zone
// (ADR 0007: local by default, as oxmysql; utc or a fixed offset on request). TIME stays text.

import type { Timezone } from "../config/option-values";
import { protocolError } from "../transport/packet-reader";

export type DateParts = {
  readonly year: number;
  readonly month: number;
  readonly day: number;
  readonly hour: number;
  readonly minute: number;
  readonly second: number;
  readonly microsecond: number;
};

export type TimeParts = {
  readonly negative: boolean;
  readonly days: number;
  readonly hours: number;
  readonly minutes: number;
  readonly seconds: number;
  readonly microsecond: number;
};

const DATE_TEXT = /^(\d{4})-(\d{2})-(\d{2})(?: (\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,6}))?)?$/;
const MICRO_DIGITS = 6;
const MINUTE_MS = 60_000;
const OFFSET = /^([+-])(\d{2}):(\d{2})$/;

function offsetMinutes(timezone: Timezone): number {
  const match = OFFSET.exec(timezone);
  if (match === null) return 0;
  const minutes = Number(match[2]) * 60 + Number(match[3]);
  return match[1] === "-" ? -minutes : minutes;
}

/** Milliseconds since the epoch, or null for a zero date (or a zero month or day). */
export function partsToMs(parts: DateParts, timezone: Timezone): number | null {
  if (parts.month === 0 || parts.day === 0) return null;
  const ms = Math.floor(parts.microsecond / 1000);
  // setFullYear, unlike the Date constructor, keeps years 0..99 as they are.
  const date = new Date(0);
  if (timezone === "local") {
    date.setFullYear(parts.year, parts.month - 1, parts.day);
    date.setHours(parts.hour, parts.minute, parts.second, ms);
    return date.getTime();
  }
  date.setUTCFullYear(parts.year, parts.month - 1, parts.day);
  date.setUTCHours(parts.hour, parts.minute, parts.second, ms);
  return date.getTime() - offsetMinutes(timezone) * MINUTE_MS;
}

/** "YYYY-MM-DD[ hh:mm:ss[.ffffff]]", as the text protocol sends dates. */
export function parseDateText(text: string): DateParts {
  const match = DATE_TEXT.exec(text);
  if (match === null) throw protocolError("malformed date value");
  const fraction = match[7] ?? "";
  return {
    year: Number(match[1]),
    month: Number(match[2]),
    day: Number(match[3]),
    hour: Number(match[4] ?? 0),
    minute: Number(match[5] ?? 0),
    second: Number(match[6] ?? 0),
    microsecond: fraction === "" ? 0 : Number(fraction.padEnd(MICRO_DIGITS, "0")),
  };
}

function pad(value: number, width = 2): string {
  return String(value).padStart(width, "0");
}

/** "[-]hh:mm:ss[.fff]", hours past 24 for days, `decimals` fractional digits (0..6). */
export function formatTime(parts: TimeParts, decimals: number): string {
  const hours = parts.days * 24 + parts.hours;
  const base = `${parts.negative ? "-" : ""}${pad(hours)}:${pad(parts.minutes)}:${pad(parts.seconds)}`;
  const digits = Math.min(decimals, MICRO_DIGITS);
  if (digits <= 0) return base;
  return `${base}.${pad(parts.microsecond, MICRO_DIGITS).slice(0, digits)}`;
}
