// driver/src/config/option-values.ts
// Parsers for single option values. Messages name the key and its position, never the value.

import { posix } from "node:path";
import type { RawOption } from "./fields";
import { invalid } from "./fields";
import type { RootCert, SslMode } from "./tls-policy";

export type Timezone = "local" | "utc" | `${"+" | "-"}${string}`;

export type IntegerSpec = { readonly min: number; readonly max: number };

const INTEGER_PATTERN = /^[0-9]+$/;
const OFFSET_PATTERN = /^[+-]([01][0-9]):([0-5][0-9])$/;
const MAX_OFFSET_HOURS = 14;
const DRIVE_LETTER = /^[A-Za-z]:/;
// biome-ignore lint/suspicious/noControlCharactersInRegex: control characters are what this refuses.
export const CONTROL_CHARACTER = /[\u0000-\u001f\u007f]/;
const SYSTEM_STORE = "system";

const SSL_MODES: ReadonlyMap<string, SslMode> = new Map([
  ["disable", "disable"],
  ["disabled", "disable"],
  ["allow", "allow"],
  ["prefer", "prefer"],
  ["preferred", "prefer"],
  ["require", "require"],
  ["required", "require"],
  ["verify-ca", "verify-ca"],
  ["verify-full", "verify-full"],
  ["verify-identity", "verify-full"],
]);

const SSL_FLAGS: ReadonlyMap<string, SslMode> = new Map([
  ["true", "verify-full"],
  ["1", "verify-full"],
  ["false", "disable"],
  ["0", "disable"],
]);

const BOOLEANS: ReadonlyMap<string, boolean> = new Map([
  ["true", true],
  ["1", true],
  ["false", false],
  ["0", false],
]);

function badValue(option: RawOption, expectation: string): Error {
  return invalid(`option "${option.key}" at position ${option.position} must be ${expectation}`);
}

/** Integer in the unit of the key (`scale` converts it to the internal unit, e.g. seconds → ms). */
export function parseInteger(option: RawOption, spec: IntegerSpec, scale: number): number {
  const value = INTEGER_PATTERN.test(option.value) ? Number(option.value) * scale : Number.NaN;
  if (!(value >= spec.min && value <= spec.max)) {
    throw badValue(option, `an integer in ${spec.min / scale}..${spec.max / scale}`);
  }
  return value;
}

export function parseBoolean(option: RawOption): boolean {
  const value = BOOLEANS.get(option.value.toLowerCase());
  if (value === undefined) throw badValue(option, "true, false, 1 or 0");
  return value;
}

export function parseTimezone(option: RawOption): Timezone {
  const value = option.value.toLowerCase();
  if (value === "local") return "local";
  if (value === "utc" || value === "z") return "utc";
  const offset = OFFSET_PATTERN.exec(option.value);
  if (offset === null || Number(offset[1]) > MAX_OFFSET_HOURS) {
    throw badValue(option, "local, utc or an offset like +02:00");
  }
  return option.value as Timezone;
}

// ─── TLS ───

function parseSslObject(option: RawOption): SslMode {
  let parsed: unknown;
  try {
    parsed = JSON.parse(option.value);
  } catch {
    parsed = null;
  }
  const isObject = typeof parsed === "object" && parsed !== null && !Array.isArray(parsed);
  const keys = isObject ? Object.keys(parsed as object) : [];
  const reject = isObject ? (parsed as { rejectUnauthorized?: unknown }).rejectUnauthorized : undefined;
  const valid =
    isObject &&
    keys.every((key) => key === "rejectUnauthorized") &&
    (reject === undefined || typeof reject === "boolean");
  if (!valid) throw badValue(option, 'true, false or {"rejectUnauthorized": false}');
  return reject === false ? "require" : "verify-full";
}

/** sslmode (libpq names and MySQL ssl-mode names) or the ssl alias (boolean or mysql2 object). */
export function parseSslMode(option: RawOption): SslMode {
  if (option.key.toLowerCase() === "ssl") {
    const flag = SSL_FLAGS.get(option.value.toLowerCase());
    if (flag !== undefined) return flag;
    if (option.value.trim().startsWith("{")) return parseSslObject(option);
    throw badValue(option, 'true, false or {"rejectUnauthorized": false}');
  }
  const mode = SSL_MODES.get(option.value.toLowerCase().replace(/_/g, "-"));
  if (mode === undefined) throw badValue(option, "one of disable, allow, prefer, require, verify-ca, verify-full");
  return mode;
}

/**
 * sslrootcert: "system", or a file path relative to the resource folder, without '..' or
 * control characters. J2 reads it through realpath and checks it stays in the resource.
 */
export function parseRootCert(option: RawOption): RootCert {
  if (option.value === SYSTEM_STORE) return { kind: "system" };
  const path = option.value.replace(/\\/g, "/");
  const escapes = path.split("/").includes("..");
  const lastSegment = path.split("/").at(-1);
  if (path === "" || path.startsWith("/") || DRIVE_LETTER.test(path) || escapes || CONTROL_CHARACTER.test(path)) {
    throw badValue(option, 'a path relative to the orvexorm resource, without "..", or "system"');
  }
  if (lastSegment === "" || lastSegment === ".") throw badValue(option, "a file path, not a folder");
  return { kind: "file", path: posix.normalize(path) };
}
