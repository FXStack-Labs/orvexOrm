// driver/src/protocol/query-result.ts
// Result of one statement, whatever the database (plan §2.4, without the timings the pool adds).

import type { Row } from "../mysql/values";

export type DbQueryResult = {
  rows: Row[];
  /** Column names in order, on request (Studio). */
  columns?: string[];
  /** Rows found, on every database. */
  affectedRows: number;
  /** MySQL / MariaDB only; null on PostgreSQL. */
  changedRows: number | null;
  /** MySQL: the generated id (> 0). PostgreSQL: rows[0][insertIdColumn] (RETURNING). */
  insertId: number | string | null;
  warnings: number;
};
