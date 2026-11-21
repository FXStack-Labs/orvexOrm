// driver/src/mysql/query-result.ts
// Shape of a query result handed to the pool and the bridge (plan §2.4, without the timings
// the pool adds).

import { changedRows } from "./ok-packet";
import type { Response } from "./result-set";
import type { Row } from "./values";

export type MysqlQueryResult = {
  rows: Row[];
  /** Column names in order, on request (Studio). */
  columns?: string[];
  /** Rows found, on MySQL and MariaDB alike (CLIENT_FOUND_ROWS). */
  affectedRows: number;
  changedRows: number;
  /** Only when the statement generated one (> 0); above 2^53 - 1 as a string. */
  insertId: number | string | null;
  warnings: number;
};

export function toQueryResult(sql: string, response: Response, withColumns: boolean): MysqlQueryResult {
  if (response.kind === "ok") {
    const { ok } = response;
    const insertId = ok.insertId === 0 ? null : ok.insertId;
    return {
      rows: [],
      affectedRows: ok.affectedRows,
      changedRows: changedRows(sql, ok),
      insertId,
      warnings: ok.warnings,
    };
  }
  const result: MysqlQueryResult = {
    rows: response.rows,
    affectedRows: 0,
    changedRows: 0,
    insertId: null,
    warnings: response.end.warnings,
  };
  if (withColumns) result.columns = response.columns.map((column) => column.name);
  return result;
}
