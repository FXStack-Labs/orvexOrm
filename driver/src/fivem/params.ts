// driver/src/fivem/params.ts
// Reads query params sent by Lua: msgpack turns a Lua table into an array or into a
// map keyed from 1, and drops nil values, so the expected count n travels separately.

import { DriverError } from "../protocol/envelope";

export type BindValue = string | number | bigint | boolean | null | Buffer;

type RawMap = Readonly<Record<string, unknown>>;

/** MySQL caps a prepared statement at 65535 placeholders; n is checked before any allocation. */
export const MAX_PARAMS = 65535;

const CANONICAL_POSITIVE_INTEGER = /^[1-9][0-9]*$/;

/**
 * Key of the binary marker built by BoundValues.binary (utils/bound_values.lua), through
 * Result.binary (database/result.lua) (S1: raw bytes are corrupted by the bridge).
 */
export const BINARY_MARKER = "__orvex_b64";
const BASE64 = /^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/;

// ─── Helpers ───

function nested(position: number): never {
  throw invalid(`params[${position}] is a nested table`, position);
}

function invalid(message: string, position?: number): DriverError {
  return new DriverError("PARAMS_INVALID", message, position === undefined ? {} : { index: position });
}

function isPlainMap(raw: unknown): raw is RawMap {
  return typeof raw === "object" && raw !== null && !Array.isArray(raw) && !Buffer.isBuffer(raw);
}

function assertCount(count: number): void {
  if (!Number.isInteger(count) || count < 0) {
    throw invalid("param count n must be a non-negative integer");
  }
  if (count > MAX_PARAMS) {
    throw invalid(`param count n must not exceed ${MAX_PARAMS}`);
  }
}

/** `{ __orvex_b64 = "..." }` and nothing else: the bytes of a binary Lua string. */
function binaryFrom(value: object, position: number): Buffer | null {
  const keys = Object.keys(value);
  if (!keys.includes(BINARY_MARKER)) return null;
  const encoded = (value as Record<string, unknown>)[BINARY_MARKER];
  if (keys.length !== 1 || typeof encoded !== "string" || !BASE64.test(encoded)) {
    throw invalid(`params[${position}] is not a valid binary value`, position);
  }
  return Buffer.from(encoded, "base64");
}

function toBindValue(value: unknown, position: number): BindValue {
  if (value === undefined || value === null) return null;
  switch (typeof value) {
    case "string":
    case "number":
    case "bigint":
    case "boolean":
      return value;
    default:
      if (Buffer.isBuffer(value)) return value;
      if (typeof value === "object") return binaryFrom(value, position) ?? nested(position);
      throw invalid(`params[${position}] has an unsupported type (${typeof value})`, position);
  }
}

function rawAt(raw: unknown, index: number): unknown {
  if (raw === undefined || raw === null) return undefined;
  if (Array.isArray(raw)) return raw[index];
  if (isPlainMap(raw)) return raw[String(index + 1)];
  throw invalid(`params must be a table, got ${typeof raw}`);
}

function assertArrayFits(raw: readonly unknown[], count: number): void {
  if (raw.length > count) {
    throw invalid(`params has ${raw.length} values but n is ${count}`);
  }
}

function assertMapKeysFit(raw: RawMap, count: number): void {
  for (const key of Object.keys(raw)) {
    const position = CANONICAL_POSITIVE_INTEGER.test(key) ? Number(key) : Number.NaN;
    if (!(position >= 1 && position <= count)) {
      throw invalid(`params key is outside 1..${count}`);
    }
  }
}

/**
 * Reads the param at a 0-based index; a hole or a missing tail value reads as null.
 * Module-private: only readParams calls it, after checking every key against 1..n.
 */
function paramAt(raw: unknown, index: number): BindValue {
  return toBindValue(rawAt(raw, index), index + 1);
}

// ─── Public API ───

/** The only entry point for bridge params: validates the whole table against n, then reads every param in order. */
export function readParams(raw: unknown, count: number): BindValue[] {
  assertCount(count);
  if (Array.isArray(raw)) assertArrayFits(raw, count);
  else if (isPlainMap(raw)) assertMapKeysFit(raw, count);
  return Array.from({ length: count }, (_, index) => paramAt(raw, index));
}
