// driver/src/postgres/query-result.ts
// PostgreSQL answer → the shared result shape: affectedRows from the command tag,
// changedRows null, insertId read from the column named by insertIdColumn (the dialect
// adds RETURNING), warnings counted from WARNING notices.

import type { QueryOptions } from "../mysql/connection";
import type { DbQueryResult } from "../protocol/query-result";
import { affectedRowsOf } from "./command-tag";
import type { PgResponse } from "./extended-query";

function insertIdOf(response: PgResponse, column: string | null | undefined): number | string | null {
  if (column === null || column === undefined) return null;
  const value = response.rows[0]?.[column];
  return typeof value === "number" || typeof value === "string" ? value : null;
}

export function toPgQueryResult(response: PgResponse, warnings: number, options: QueryOptions): DbQueryResult {
  const result: DbQueryResult = {
    rows: response.rows,
    affectedRows: affectedRowsOf(response.tag),
    changedRows: null,
    insertId: insertIdOf(response, options.insertIdColumn),
    warnings,
  };
  if (options.columns === true) result.columns = response.columns;
  return result;
}
