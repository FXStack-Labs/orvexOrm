// driver/src/statement-guard.ts
// Pooled connections are shared by every resource (ADR 0006): a statement must not leave
// a transaction or a table lock open for the next caller. Transaction control is refused
// (a batch is the transaction; interactive sessions come with J10). Statements that change
// the session (variables, current database, temporary tables, named locks) are allowed, but
// the connection is dropped after use instead of going back to the pool.

import { DriverError } from "./protocol/envelope";

const WORD_CHAR = /[A-Za-z0-9_$]/;

/** Statements that open, end or hold a transaction or a table lock. */
const TRANSACTION_CONTROL: ReadonlySet<string> = new Set([
  "start",
  "begin",
  "commit",
  "rollback",
  "savepoint",
  "release",
  "xa",
  "lock",
  "unlock",
]);

/** Statements whose effect outlives them on the connection. */
const SESSION_STATEMENTS: ReadonlySet<string> = new Set(["set", "use", "prepare", "handler"]);
const TEMPORARY_TABLE = /^create\s+(?:or\s+replace\s+)?temporary\b/i;
const NAMED_LOCK = /\bget_lock\s*\(/i;

const POOL_UNSAFE =
  "transaction control and table locks (START TRANSACTION, BEGIN, COMMIT, ROLLBACK, SAVEPOINT, LOCK TABLES) " +
  "are not supported on the shared pool: send the statements together through batch, which runs them in one transaction";

function skipLineComment(sql: string, from: number): number {
  const end = sql.indexOf("\n", from);
  return end === -1 ? sql.length : end + 1;
}

function skipBlockComment(sql: string, from: number): number {
  const end = sql.indexOf("*/", from + 2);
  return end === -1 ? sql.length : end + 2;
}

/** Index of the first character after leading spaces and comments; only ever moves forward. */
function firstTokenIndex(sql: string): number {
  let index = 0;
  while (index < sql.length) {
    const char = sql[index] as string;
    if (char.trim() === "") index += 1;
    else if (char === "#" || sql.startsWith("--", index)) index = skipLineComment(sql, index);
    else if (sql.startsWith("/*", index)) index = skipBlockComment(sql, index);
    else return index;
  }
  return index;
}

/** The first keyword of the statement, lowercased ("" when there is none). */
export function leadingKeyword(sql: string): string {
  const start = firstTokenIndex(sql);
  let end = start;
  while (end < sql.length && WORD_CHAR.test(sql[end] as string)) end += 1;
  return sql.slice(start, end).toLowerCase();
}

/** Refuses a statement that would leave a transaction or a lock on a pooled connection. */
export function assertPoolSafe(sql: string): void {
  if (TRANSACTION_CONTROL.has(leadingKeyword(sql))) throw new DriverError("STATEMENT_UNSUPPORTED", POOL_UNSAFE);
}

/** True when the statement leaves state on the session: the connection must not be reused. */
export function altersSession(sql: string): boolean {
  const keyword = leadingKeyword(sql);
  if (SESSION_STATEMENTS.has(keyword)) return true;
  if (keyword === "create" && TEMPORARY_TABLE.test(sql.slice(firstTokenIndex(sql)))) return true;
  return NAMED_LOCK.test(sql);
}
