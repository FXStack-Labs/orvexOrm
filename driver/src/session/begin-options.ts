// driver/src/session/begin-options.ts
// Options of the begin export (plan §2.4): isolation level, read-only, time limit. Every
// failure is PARAMS_INVALID and names no value.

import type { IsolationLevel } from "../config/settings";
import { DriverError } from "../protocol/envelope";

export type BeginOptions = {
  /** null: the level every pooled connection has (orvex_transaction_isolation_level). */
  readonly isolation: IsolationLevel | null;
  readonly readOnly: boolean;
  /** Hard limit of the session, at most orvex_transaction_timeout. */
  readonly timeoutMs: number;
};

const KEYS: ReadonlySet<string> = new Set(["isolation", "readOnly", "timeoutMs"]);
const LEVELS: ReadonlySet<string> = new Set(["READ UNCOMMITTED", "READ COMMITTED", "REPEATABLE READ", "SERIALIZABLE"]);

function invalid(message: string): DriverError {
  return new DriverError("PARAMS_INVALID", message);
}

function readIsolation(raw: unknown): IsolationLevel | null {
  if (raw === undefined) return null;
  const level =
    typeof raw === "string"
      ? raw
          .trim()
          .toUpperCase()
          .replace(/[-_\s]+/g, " ")
      : "";
  if (!LEVELS.has(level)) {
    throw invalid("option isolation must be READ UNCOMMITTED, READ COMMITTED, REPEATABLE READ or SERIALIZABLE");
  }
  return level as IsolationLevel;
}

function readTimeout(raw: unknown, maxMs: number): number {
  if (raw === undefined) return maxMs;
  if (typeof raw !== "number" || !Number.isInteger(raw) || raw <= 0) {
    throw invalid("option timeoutMs must be a positive integer (ms)");
  }
  return Math.min(raw, maxMs);
}

/** msgpack turns an empty Lua table into an empty array. */
export function readBeginOptions(raw: unknown, transactionTimeoutMs: number): BeginOptions {
  if (raw === undefined || raw === null || (Array.isArray(raw) && raw.length === 0)) {
    return { isolation: null, readOnly: false, timeoutMs: transactionTimeoutMs };
  }
  if (typeof raw !== "object" || Array.isArray(raw)) throw invalid("begin options must be a table");
  const options = raw as Record<string, unknown>;
  for (const key of Object.keys(options)) {
    if (!KEYS.has(key)) throw invalid("unknown begin option (expected isolation, readOnly, timeoutMs)");
  }
  if (options.readOnly !== undefined && typeof options.readOnly !== "boolean") {
    throw invalid("option readOnly must be a boolean");
  }
  return {
    isolation: readIsolation(options.isolation),
    readOnly: options.readOnly === true,
    timeoutMs: readTimeout(options.timeoutMs, transactionTimeoutMs),
  };
}

/** Session ids are crypto.randomUUID() strings; anything else cannot name a session. */
export function readSessionId(raw: unknown): string {
  if (typeof raw !== "string" || raw === "" || raw.length > 64) throw invalid("sessionId must be a session id string");
  return raw;
}
