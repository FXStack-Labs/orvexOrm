// driver/src/request.ts
// Validates what an export receives besides params (plan §2.4): the SQL text, the query
// options and the queries of a batch. Every failure is PARAMS_INVALID and names no value.

import { type BindValue, readParams } from "./fivem/params";
import { DriverError } from "./protocol/envelope";
import { assertPoolSafe } from "./statement-guard";

export type QueryOptions = {
  readonly columns: boolean;
  /** PostgreSQL: column read back as insertId (RETURNING); ignored by MySQL. */
  readonly insertIdColumn: string | null;
  /** 0 = no limit (only through the orvex_query_timeout convar). */
  readonly timeoutMs: number;
};

export type BatchQuery = {
  readonly sql: string;
  readonly params: BindValue[];
  readonly insertIdColumn: string | null;
};

/** Ceiling of opts.timeoutMs when the orvex_query_timeout convar is 0 (no limit): one day. */
export const MAX_TIMEOUT_MS = 86_400_000;
export const MAX_BATCH_SIZE = 1000;

const OPTION_KEYS: ReadonlySet<string> = new Set(["columns", "insertIdColumn", "timeoutMs"]);

function invalid(message: string, index?: number): DriverError {
  return new DriverError("PARAMS_INVALID", message, index === undefined ? {} : { index });
}

/** msgpack turns an empty Lua table into an empty array. */
function isEmptyTable(raw: unknown): boolean {
  return Array.isArray(raw) && raw.length === 0;
}

function asRecord(raw: unknown, what: string): Readonly<Record<string, unknown>> {
  if (typeof raw !== "object" || raw === null || Array.isArray(raw)) throw invalid(`${what} must be a table`);
  return raw as Record<string, unknown>;
}

// ─── SQL ───

export function readSql(raw: unknown): string {
  if (typeof raw !== "string" || raw.trim() === "") throw invalid("sql must be a non-empty string");
  // PostgreSQL reads the SQL of a Parse message up to its first NUL.
  if (raw.includes("\0")) throw invalid("sql must not contain a NUL character");
  return raw;
}

// ─── Options ───

/** Options can only lower the convar timeout (the operator's bound), never raise it. */
function readTimeout(raw: unknown, convarMs: number): number {
  if (raw === undefined) return convarMs;
  if (typeof raw !== "number" || !Number.isInteger(raw) || raw <= 0) {
    throw invalid("option timeoutMs must be a positive integer (ms); 0 is only allowed through the convar");
  }
  return Math.min(raw, convarMs > 0 ? convarMs : MAX_TIMEOUT_MS);
}

function readInsertIdColumn(raw: unknown): string | null {
  if (raw === undefined) return null;
  if (typeof raw !== "string" || raw === "") throw invalid("option insertIdColumn must be a column name");
  return raw;
}

export function readQueryOptions(raw: unknown, queryTimeoutMs: number): QueryOptions {
  if (raw === undefined || raw === null || isEmptyTable(raw)) {
    return { columns: false, insertIdColumn: null, timeoutMs: queryTimeoutMs };
  }
  const options = asRecord(raw, "query options");
  for (const key of Object.keys(options)) {
    if (!OPTION_KEYS.has(key)) throw invalid("unknown query option (expected columns, insertIdColumn, timeoutMs)");
  }
  const { columns } = options;
  if (columns !== undefined && typeof columns !== "boolean") throw invalid("option columns must be a boolean");
  return {
    columns: columns === true,
    insertIdColumn: readInsertIdColumn(options.insertIdColumn),
    timeoutMs: readTimeout(options.timeoutMs, queryTimeoutMs),
  };
}

// ─── Batch ───

const IN_BATCH =
  "transaction control and table locks (START TRANSACTION, BEGIN, COMMIT, ROLLBACK, SAVEPOINT, LOCK TABLES...) " +
  "are not allowed inside a batch: the batch already runs its queries in one transaction";

/** assertPoolSafe, with advice of its own: "send them through batch" would contradict itself here. */
function assertBatchSafe(sql: string): void {
  try {
    assertPoolSafe(sql);
  } catch (error) {
    if (error instanceof DriverError && error.code === "STATEMENT_UNSUPPORTED") {
      throw new DriverError("STATEMENT_UNSUPPORTED", IN_BATCH);
    }
    throw error;
  }
}

function readBatchQuery(raw: unknown, index: number): BatchQuery {
  try {
    const query = asRecord(raw, "batch query");
    const count = query.n ?? 0;
    const sql = readSql(query.sql);
    assertBatchSafe(sql);
    return {
      sql,
      params: readParams(query.params, typeof count === "number" ? count : Number.NaN),
      insertIdColumn: readInsertIdColumn(query.insertIdColumn),
    };
  } catch (error) {
    if (!(error instanceof DriverError)) throw invalid(`batch query ${index}: invalid query`, index);
    throw new DriverError(error.code, `batch query ${index}: ${error.message}`, { index });
  }
}

export function readBatch(raw: unknown): BatchQuery[] {
  if (raw === undefined || raw === null || !Array.isArray(raw)) throw invalid("batch queries must be a list");
  if (raw.length > MAX_BATCH_SIZE) throw invalid(`a batch holds at most ${MAX_BATCH_SIZE} queries`);
  return raw.map((query, position) => readBatchQuery(query, position + 1));
}
