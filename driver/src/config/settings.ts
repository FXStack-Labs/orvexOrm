// driver/src/config/settings.ts
// Settings read from their own convars rather than from the connection string.

import { DriverError } from "../protocol/envelope";

export type IsolationLevel = "READ UNCOMMITTED" | "READ COMMITTED" | "REPEATABLE READ" | "SERIALIZABLE";

export type DriverSettings = {
  /** orvex_query_timeout, 0 = disabled (a negative value also disables it, as in 1.x). */
  readonly queryTimeoutMs: number;
  /** orvex_boot_wait_ms: how long requests wait for the very first connection. */
  readonly bootWaitMs: number;
  /** orvex_transaction_timeout: hard limit of an interactive transaction. */
  readonly transactionTimeoutMs: number;
  /** orvex_transaction_isolation_level, falling back to mysql_transaction_isolation_level. */
  readonly isolationLevel: IsolationLevel;
  /** Interactive sessions one resource may hold at once (plan §8). */
  readonly sessionsPerResource: number;
  /** orvex_large_result_rows: a result (or batch) above this many rows is warned about; 0 = off. */
  readonly largeResultRows: number;
};

export type ReadConvar = (name: string) => string;

export const DEFAULT_SETTINGS: DriverSettings = {
  queryTimeoutMs: 60_000,
  bootWaitMs: 60_000,
  transactionTimeoutMs: 30_000,
  isolationLevel: "READ COMMITTED",
  sessionsPerResource: 2,
  largeResultRows: 10_000,
};

const DAY_MS = 86_400_000;
/** ADR 0006: an interactive transaction lasts 300 s at most. */
const MAX_TRANSACTION_TIMEOUT_MS = 300_000;
/** The highest maxRows: a larger threshold could never be reached. */
const MAX_LARGE_RESULT_ROWS = 10_000_000;
const SIGNED_INTEGER = /^-?[0-9]+$/;

const ISOLATION_NAMES: ReadonlySet<string> = new Set([
  "READ UNCOMMITTED",
  "READ COMMITTED",
  "REPEATABLE READ",
  "SERIALIZABLE",
]);

/** Numeric levels of mysql_transaction_isolation_level, as oxmysql maps them. */
const ISOLATION_NUMBERS: ReadonlyMap<string, IsolationLevel> = new Map([
  ["1", "REPEATABLE READ"],
  ["2", "READ COMMITTED"],
  ["3", "READ UNCOMMITTED"],
  ["4", "SERIALIZABLE"],
]);

function invalidConvar(name: string, expectation: string): DriverError {
  return new DriverError("CONFIG_INVALID", `convar ${name} must be ${expectation}`);
}

function readInteger(readConvar: ReadConvar, name: string, fallback: number, min: number, max: number): number {
  const text = readConvar(name).trim();
  if (text === "") return fallback;
  const value = SIGNED_INTEGER.test(text) ? Number(text) : Number.NaN;
  if (!(value >= min && value <= max)) throw invalidConvar(name, `an integer in ${min}..${max}`);
  return value;
}

export const LARGE_RESULT_CONVAR = "orvex_large_result_rows";
const ORVEX_ISOLATION = "orvex_transaction_isolation_level";
const LEGACY_ISOLATION = "mysql_transaction_isolation_level";

const QUERY_TIMEOUT_OFF_WARNING =
  "orvex_query_timeout is 0 or less: queries have no time limit, so a stuck query holds its connection forever";
const LEGACY_ISOLATION_WARNING = `${LEGACY_ISOLATION} is not 1..4 or a level name; using READ COMMITTED, as oxmysql does`;

type Read<T> = { readonly value: T; readonly warnings: readonly string[] };

function readQueryTimeout(readConvar: ReadConvar): Read<number> {
  const name = "orvex_query_timeout";
  const value = readInteger(readConvar, name, DEFAULT_SETTINGS.queryTimeoutMs, Number.MIN_SAFE_INTEGER, DAY_MS);
  return value > 0 ? { value, warnings: [] } : { value: 0, warnings: [QUERY_TIMEOUT_OFF_WARNING] };
}

function parseIsolation(text: string): IsolationLevel | undefined {
  const numbered = ISOLATION_NUMBERS.get(text);
  if (numbered !== undefined) return numbered;
  const level = text.toUpperCase().replace(/[-_\s]+/g, " ");
  return ISOLATION_NAMES.has(level) ? (level as IsolationLevel) : undefined;
}

/**
 * The orvex convar is strict. The legacy oxmysql convar mirrors oxmysql: any value it does
 * not know falls back to READ COMMITTED with a warning, so a migrated server keeps working.
 */
function readIsolation(readConvar: ReadConvar): Read<IsolationLevel> {
  const orvexText = readConvar(ORVEX_ISOLATION).trim();
  if (orvexText !== "") {
    const level = parseIsolation(orvexText);
    if (level === undefined) {
      throw invalidConvar(ORVEX_ISOLATION, "READ UNCOMMITTED, READ COMMITTED, REPEATABLE READ, SERIALIZABLE or 1..4");
    }
    return { value: level, warnings: [] };
  }
  const legacyText = readConvar(LEGACY_ISOLATION).trim();
  if (legacyText === "") return { value: DEFAULT_SETTINGS.isolationLevel, warnings: [] };
  const level = parseIsolation(legacyText);
  if (level === undefined) return { value: DEFAULT_SETTINGS.isolationLevel, warnings: [LEGACY_ISOLATION_WARNING] };
  return { value: level, warnings: [] };
}

export type SettingsResult = { readonly settings: DriverSettings; readonly warnings: readonly string[] };

export function readSettings(readConvar: ReadConvar): SettingsResult {
  const queryTimeout = readQueryTimeout(readConvar);
  const isolation = readIsolation(readConvar);
  const settings: DriverSettings = {
    queryTimeoutMs: queryTimeout.value,
    bootWaitMs: readInteger(readConvar, "orvex_boot_wait_ms", DEFAULT_SETTINGS.bootWaitMs, 0, 600_000),
    transactionTimeoutMs: readInteger(
      readConvar,
      "orvex_transaction_timeout",
      DEFAULT_SETTINGS.transactionTimeoutMs,
      1000,
      MAX_TRANSACTION_TIMEOUT_MS,
    ),
    isolationLevel: isolation.value,
    sessionsPerResource: DEFAULT_SETTINGS.sessionsPerResource,
    largeResultRows: readInteger(
      readConvar,
      LARGE_RESULT_CONVAR,
      DEFAULT_SETTINGS.largeResultRows,
      0,
      MAX_LARGE_RESULT_ROWS,
    ),
  };
  return { settings, warnings: [...queryTimeout.warnings, ...isolation.warnings] };
}
