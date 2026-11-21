// driver/src/postgres/temporal.ts
// date, timestamp and timestamptz in ISO DateStyle (forced at connection) → milliseconds.
// date and timestamp are read in the configured time zone (ADR 0007: local by default);
// timestamptz carries its own offset. ±infinity stays a string, and so does a value beyond
// the JavaScript date range (±8.64e15 ms, about year 275760; PostgreSQL goes further).
// time, timetz and interval are text, decoded elsewhere.

import type { Timezone } from "../config/option-values";
import { partsToMs } from "../mysql/temporal";
import { protocolError } from "../transport/packet-reader";

const DATE_TIME =
  /^(\d{4,})-(\d{2})-(\d{2})(?: (\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,6}))?)?(?:([+-])(\d{2})(?::(\d{2}))?(?::(\d{2}))?)?( BC)?$/;
const INFINITY: ReadonlySet<string> = new Set(["infinity", "-infinity"]);
const MICRO_DIGITS = 6;
const SECOND_MS = 1000;
/** Largest distance from the epoch a JavaScript Date can represent. */
const MAX_DATE_MS = 8.64e15;

type Parsed = { readonly ms: number; readonly offsetSeconds: number | null };

function parse(text: string, timezone: Timezone): Parsed {
  const match = DATE_TIME.exec(text);
  if (match === null) throw protocolError("malformed date value");
  const year = Number(match[1]);
  const fraction = match[7] ?? "";
  const ms = partsToMs(
    {
      year: match[12] === undefined ? year : 1 - year,
      month: Number(match[2]),
      day: Number(match[3]),
      hour: Number(match[4] ?? 0),
      minute: Number(match[5] ?? 0),
      second: Number(match[6] ?? 0),
      microsecond: fraction === "" ? 0 : Number(fraction.padEnd(MICRO_DIGITS, "0")),
    },
    timezone,
  );
  if (ms === null) throw protocolError("malformed date value");
  if (Number.isNaN(ms)) return { ms: Number.NaN, offsetSeconds: null };
  if (match[8] === undefined) return { ms, offsetSeconds: null };
  const seconds = Number(match[9]) * 3600 + Number(match[10] ?? 0) * 60 + Number(match[11] ?? 0);
  return { ms, offsetSeconds: match[8] === "-" ? -seconds : seconds };
}

/** Milliseconds when representable, the server text otherwise (out of range). */
function inRange(ms: number, text: string): number | string {
  return Number.isFinite(ms) && Math.abs(ms) <= MAX_DATE_MS ? ms : text;
}

export function dateToMs(text: string, timezone: Timezone): number | string {
  if (INFINITY.has(text)) return text;
  return inRange(parse(text, timezone).ms, text);
}

export function timestampToMs(text: string, timezone: Timezone): number | string {
  if (INFINITY.has(text)) return text;
  return inRange(parse(text, timezone).ms, text);
}

export function timestamptzToMs(text: string): number | string {
  if (INFINITY.has(text)) return text;
  const { ms, offsetSeconds } = parse(text, "utc");
  if (Number.isNaN(ms)) return text;
  if (offsetSeconds === null) throw protocolError("malformed date value");
  return inRange(ms - offsetSeconds * SECOND_MS, text);
}
