// driver/src/config/options.ts
// Options carried by the connection string, with safe defaults (plan §8).
// Unknown or mysql2-only options are ignored with a warning, never an error.

import type { RawOption } from "./fields";
import { invalid } from "./fields";
import { CONNECTION_FIELD_ALIASES, isKnownKey, isOptionKey, OPTION_ALIASES, type OptionField } from "./option-keys";
import {
  type IntegerSpec,
  parseBoolean,
  parseInteger,
  parseRootCert,
  parseSslMode,
  parseTimezone,
  type Timezone,
} from "./option-values";
import type { RootCert, SslMode } from "./tls-policy";

export type DriverOptions = {
  readonly poolSize: number;
  readonly connectTimeoutMs: number;
  readonly acquireTimeoutMs: number;
  /** Requests allowed to wait for a pooled connection; beyond, POOL_BUSY. */
  readonly maxWaiting: number;
  readonly maxRows: number;
  readonly maxResultBytes: number;
  readonly timezone: Timezone;
  /** PostgreSQL cleartext password auth, only over TLS (plan §3.3). */
  readonly allowCleartextPassword: boolean;
  readonly sslmode: SslMode | undefined;
  readonly rootCert: RootCert | null;
};

export type OptionsResult = { readonly options: DriverOptions; readonly warnings: readonly string[] };

const MIB = 1024 * 1024;
const SECOND_MS = 1000;
/** Connections kept out of interactive sessions (ADR 0006: sessions <= poolSize - 2). */
export const POOL_RESERVE = 2;
/** The smallest pool that leaves one connection to interactive sessions. */
const MIN_POOL_FOR_SESSIONS = POOL_RESERVE + 1;
const SMALL_POOL_WARNING =
  `poolSize below ${MIN_POOL_FOR_SESSIONS}: interactive transactions (ORM.interactive) are refused with POOL_BUSY, ` +
  "since they may use poolSize - 2 connections at most";

export const DEFAULT_OPTIONS: DriverOptions = {
  poolSize: 10,
  connectTimeoutMs: 10_000,
  acquireTimeoutMs: 10_000,
  maxWaiting: 1000,
  maxRows: 10_000,
  maxResultBytes: 128 * MIB,
  timezone: "local",
  allowCleartextPassword: false,
  sslmode: undefined,
  rootCert: null,
};

type IntegerField = "poolSize" | "connectTimeoutMs" | "acquireTimeoutMs" | "maxWaiting" | "maxRows" | "maxResultBytes";

const INTEGER_SPECS: Readonly<Record<IntegerField, IntegerSpec>> = {
  poolSize: { min: 1, max: 100 },
  connectTimeoutMs: { min: 1000, max: 300_000 },
  acquireTimeoutMs: { min: 100, max: 300_000 },
  maxWaiting: { min: 0, max: 100_000 },
  maxRows: { min: 1, max: 10_000_000 },
  maxResultBytes: { min: MIB, max: 1024 * MIB },
};

/** Keys whose value is in seconds (libpq spelling); every other duration is in milliseconds. */
const SECOND_KEYS: ReadonlySet<string> = new Set(["connect_timeout"]);
const URL_AUTHORITY = "scheme://user:password@host:port/database";

// ─── Helpers ───

/** The single option given for a field; two aliases of one field are refused. */
function pick(raw: ReadonlyMap<string, RawOption>, field: OptionField): RawOption | undefined {
  const found = OPTION_ALIASES[field]
    .map((alias) => raw.get(alias))
    .filter((option): option is RawOption => option !== undefined)
    .sort((left, right) => left.position - right.position);
  const [first, second] = found;
  if (first !== undefined && second !== undefined) {
    throw invalid(`duplicate option "${second.key}" at position ${second.position} (same setting as "${first.key}")`);
  }
  return first;
}

function integer(raw: ReadonlyMap<string, RawOption>, field: IntegerField): number {
  const option = pick(raw, field);
  if (option === undefined) return DEFAULT_OPTIONS[field];
  const scale = SECOND_KEYS.has(option.key.toLowerCase()) ? SECOND_MS : 1;
  return parseInteger(option, INTEGER_SPECS[field], scale);
}

function optional<T>(option: RawOption | undefined, parse: (option: RawOption) => T, fallback: T): T {
  return option === undefined ? fallback : parse(option);
}

/**
 * The driver always talks utf8mb4 (UTF8 on PostgreSQL): `charset=utf8mb4`, which txAdmin
 * recipes append to the string they write, asks for what already happens.
 */
const SILENT_CHARSET = "utf8mb4";

function isSilentOption(lowerKey: string, option: RawOption): boolean {
  return lowerKey === "charset" && option.value.toLowerCase() === SILENT_CHARSET;
}

/**
 * Why a known key is ignored, naming the key only. A connection field reaches the options
 * only from a URL query (key=value reads it as a field): it belongs elsewhere in the URL.
 */
function ignoredReason(lowerKey: string): string {
  const field = CONNECTION_FIELD_ALIASES.get(lowerKey);
  if (field === "socketPath") return "in a URL, give the socket path as socketPath=/path or host=/path";
  if (field !== undefined) return `in a URL, write it in the authority (${URL_AUTHORITY})`;
  if (lowerKey === "charset") return `the driver always uses ${SILENT_CHARSET}`;
  return "it has no effect in OrvexORM 2.0";
}

function warningsFor(raw: ReadonlyMap<string, RawOption>): string[] {
  const warnings: string[] = [];
  for (const [lowerKey, option] of raw) {
    if (isOptionKey(lowerKey) || isSilentOption(lowerKey, option)) continue;
    warnings.push(
      isKnownKey(lowerKey)
        ? `ignored option "${option.key}": ${ignoredReason(lowerKey)}`
        : `ignored unknown option at position ${option.position}`,
    );
  }
  return warnings;
}

// ─── Public API ───

export function resolveOptions(raw: ReadonlyMap<string, RawOption>): OptionsResult {
  const options: DriverOptions = {
    poolSize: integer(raw, "poolSize"),
    connectTimeoutMs: integer(raw, "connectTimeoutMs"),
    acquireTimeoutMs: integer(raw, "acquireTimeoutMs"),
    maxWaiting: integer(raw, "maxWaiting"),
    maxRows: integer(raw, "maxRows"),
    maxResultBytes: integer(raw, "maxResultBytes"),
    timezone: optional(pick(raw, "timezone"), parseTimezone, DEFAULT_OPTIONS.timezone),
    allowCleartextPassword: optional(pick(raw, "allowCleartextPassword"), parseBoolean, false),
    sslmode: optional<SslMode | undefined>(pick(raw, "sslmode"), parseSslMode, undefined),
    rootCert: optional<RootCert | null>(pick(raw, "rootCert"), parseRootCert, null),
  };
  const sizeWarnings = options.poolSize < MIN_POOL_FOR_SESSIONS ? [SMALL_POOL_WARNING] : [];
  return { options, warnings: [...warningsFor(raw), ...sizeWarnings] };
}
