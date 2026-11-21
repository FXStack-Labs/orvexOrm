// driver/src/driver-results.ts
// Shape of a query result on the bridge (plan §2.4) and the options a batch runs with.

import type { QueryOptions as ConnectionQueryOptions, QueryCanceller } from "./mysql/connection";
import type { ResultLimits } from "./mysql/result-set";
import type { DbQueryResult } from "./protocol/query-result";
import type { QueryOptions } from "./request";

export type QueryResult = {
  rows: DbQueryResult["rows"];
  columns?: string[];
  /** Rows found, on every database. */
  affectedRows: number;
  /** MySQL / MariaDB only; null on PostgreSQL. */
  changedRows: number | null;
  insertId: number | string | null;
  warnings: number;
  durationMs: number;
  waitMs: number;
};

export function queryResult(result: DbQueryResult, durationMs: number, waitMs: number): QueryResult {
  const shaped: QueryResult = {
    rows: result.rows,
    affectedRows: result.affectedRows,
    changedRows: result.changedRows,
    insertId: result.insertId,
    warnings: result.warnings,
    durationMs,
    waitMs,
  };
  if (result.columns !== undefined) shaped.columns = result.columns;
  return shaped;
}

/** Timeout and result limits of a batch (shared by its queries); no columns in a batch. */
export function batchOptions(
  options: QueryOptions,
  canceller: QueryCanceller | null,
  limits: ResultLimits | undefined,
): ConnectionQueryOptions {
  return { timeoutMs: options.timeoutMs, canceller: canceller ?? undefined, limits };
}
