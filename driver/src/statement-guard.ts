// driver/src/statement-guard.ts
// Pooled connections are shared by every resource (ADR 0006): a statement must not leave
// a transaction or a table lock open for the next caller. Transaction control is refused
// (a batch is the transaction; an interactive session ends with its commit or rollback
// exports, and refuses these statements too). Statements that change
// the session (variables, user variables, current database, temporary tables, named or advisory locks,
// LISTEN, cursors WITH HOLD) are allowed, but the connection is dropped after use instead of
// going back to the pool. The lists cover MySQL / MariaDB and PostgreSQL spellings.
// The guard does not know the dialect, so it reads the leading comments both ways and acts
// on either reading: MySQL (flat /* */, # comments, /*! */ executable comments, -- ends at
// \n) and PostgreSQL (nested /* */, -- ends at \r or \n).

import { DriverError } from "./protocol/envelope";
import { blockCommentEnd } from "./protocol/placeholders";
import { codeReadings, EXECUTABLE_COMMENT } from "./statement-code";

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
  // PostgreSQL spellings of COMMIT and ROLLBACK.
  "end",
  "abort",
]);

/** Statements whose effect outlives them on the connection. */
const SESSION_STATEMENTS: ReadonlySet<string> = new Set([
  "set",
  "use",
  "prepare",
  "handler",
  // PostgreSQL: session settings, LISTEN, cursors that outlive their transaction.
  "reset",
  "discard",
  "listen",
  "declare",
  // Procedural code can change anything (EXECUTE 'SET …', SET inside a procedure).
  "do",
  "call",
]);
const TEMPORARY_TABLE = /^create\s+(?:or\s+replace\s+)?(?:(?:global|local)\s+)?temp(?:orary)?\b/i;
/** Session-level locks and settings set through a function (MySQL and PostgreSQL). */
const NAMED_LOCK = /\b(?:get_lock|pg_(?:try_)?advisory_lock(?:_shared)?|set_config)\s*\(/i;
/** SELECT … INTO TEMP t creates a session temporary table (PostgreSQL). */
const SELECT_INTO_TEMPORARY = /\binto\s+(?:(?:local|global)\s+)?temp(?:orary)?\b/i;
/** PREPARE TRANSACTION (two-phase commit) hands the transaction to the server. */
const PREPARE_TRANSACTION = /^prepare\s+transaction\b/i;
/** FLUSH TABLES … WITH READ LOCK / FOR EXPORT keep a lock on the connection after it. */
const FLUSH_LOCK = /\bwith\s+read\s+lock\b|\bfor\s+export\b/i;
/** MariaDB BACKUP STAGE / BACKUP LOCK hold a server-wide or table lock until released. */
const BACKUP = "backup";
/** A MySQL user variable assigned by a statement other than SET: @v := …, … INTO @v. */
const USER_VARIABLE_ASSIGNMENT = /@(?:[A-Za-z0-9_$.]+|`[^`]*`|'[^']*'|"[^"]*")\s*:=|\binto\s+@/i;

const POOL_UNSAFE =
  "transaction control and table locks (START TRANSACTION, BEGIN, COMMIT, ROLLBACK, SAVEPOINT, LOCK TABLES, " +
  "FLUSH TABLES WITH READ LOCK, BACKUP) " +
  "are not supported on the shared pool: send the statements together through batch, which runs them in one transaction";

type Reading = "mysql" | "postgres";
const READINGS: readonly Reading[] = ["mysql", "postgres"];

function lineCommentEnd(sql: string, from: number, reading: Reading): number {
  const terminator = reading === "postgres" ? /[\r\n]/g : /\n/g;
  terminator.lastIndex = from;
  const found = terminator.exec(sql);
  return found === null ? sql.length : found.index + 1;
}

function flatCommentEnd(sql: string, from: number): number {
  const end = sql.indexOf("*/", from + 2);
  return end === -1 ? sql.length : end + 2;
}

/** Index after the comment at `index`, or -1 when no comment starts there. */
function commentEnd(sql: string, index: number, reading: Reading): number {
  if (sql.startsWith("--", index) || (reading === "mysql" && sql[index] === "#")) {
    return lineCommentEnd(sql, index, reading);
  }
  if (!sql.startsWith("/*", index)) return -1;
  if (reading === "postgres") return blockCommentEnd(sql, index);
  const executable = EXECUTABLE_COMMENT.exec(sql.slice(index, index + 16));
  return executable === null ? flatCommentEnd(sql, index) : index + executable[0].length;
}

/** Index of the first character after leading spaces and comments; only ever moves forward. */
function firstTokenIndex(sql: string, reading: Reading): number {
  let index = 0;
  while (index < sql.length) {
    if ((sql[index] as string).trim() === "") {
      index += 1;
      continue;
    }
    const end = commentEnd(sql, index, reading);
    if (end === -1) return index;
    index = end;
  }
  return index;
}

function keywordAt(sql: string, start: number): string {
  let end = start;
  while (end < sql.length && WORD_CHAR.test(sql[end] as string)) end += 1;
  return sql.slice(start, end).toLowerCase();
}

/** The first keyword of the statement as MySQL reads it, lowercased ("" when there is none). */
export function leadingKeyword(sql: string): string {
  return keywordAt(sql, firstTokenIndex(sql, "mysql"));
}

/** The statement from its first keyword, once per reading. */
function statementStarts(sql: string): string[] {
  return READINGS.map((reading) => sql.slice(firstTokenIndex(sql, reading)));
}

function holdsLock(statement: string): boolean {
  const keyword = keywordAt(statement, 0);
  if (TRANSACTION_CONTROL.has(keyword) || keyword === BACKUP) return true;
  return PREPARE_TRANSACTION.test(statement) || (keyword === "flush" && FLUSH_LOCK.test(statement));
}

/** Refuses a statement that would leave a transaction or a lock on a pooled connection. */
export function assertPoolSafe(sql: string): void {
  const unsafe = statementStarts(sql).some(holdsLock);
  if (unsafe) throw new DriverError("STATEMENT_UNSUPPORTED", POOL_UNSAFE);
}

function startsSessionStatement(statement: string): boolean {
  const keyword = keywordAt(statement, 0);
  return SESSION_STATEMENTS.has(keyword) || (keyword === "create" && TEMPORARY_TABLE.test(statement));
}

/**
 * `sql` with each closed block comment replaced by a space, as /\/\*[\s\S]*?\*\//g would,
 * but linear: the regex rescans to the end from every unclosed opener ("x/*" repeated),
 * while here a missing close stops the search, since no later opener can close either.
 */
function withoutBlockComments(sql: string): string {
  const pieces: string[] = [];
  let from = 0;
  for (;;) {
    const open = sql.indexOf("/*", from);
    if (open === -1) break;
    const close = sql.indexOf("*/", open + 2);
    if (close === -1) break;
    pieces.push(sql.slice(from, open), " ");
    from = close + 2;
  }
  pieces.push(sql.slice(from));
  return pieces.join("");
}

const LINE_COMMENT = /(?:--|#)[^\r\n]*/g;
const IDENTIFIER_QUOTE = /["`]/g;

/** Each function-call pattern needs one of these words; a U&"…" name may encode any of them. */
const SESSION_CALL_HINT = /lock|set_config|temp|u&/;

/**
 * False only when no code reading can match: they blank literals and comments (never joining
 * the text around them) and drop identifier quotes, so a name they read is in the lowercased
 * text once its quotes are gone, unless a U&"…" escape spells it. Spares a long INSERT the
 * lexing, most of the guard's time.
 */
export function mayCallSessionFunction(sql: string): boolean {
  return SESSION_CALL_HINT.test(sql.toLowerCase().replace(IDENTIFIER_QUOTE, ""));
}

/**
 * The text the function-call patterns read (A-15 and its G2 review). The quick readings work
 * on the raw text: as written, then without block comments (GET_LOCK followed by an empty
 * comment), without identifier quotes ("pg_advisory_lock"(1)) and without line comments. They
 * miss a comment opener inside a string literal ('/*' swallows the name up to the next close),
 * PostgreSQL nested comments, executable comments (/*!GET_LOCK*\/) and U&"…" names: the
 * code readings (statement-code.ts) cover those by lexing literals and comments the way each
 * server does, when mayCallSessionFunction says they could match. Each reading only adds true
 * answers; a false positive only drops the connection after use.
 */
function lockReadings(sql: string): string[] {
  const withoutBlocks = withoutBlockComments(sql);
  const unquoted = withoutBlocks.replace(IDENTIFIER_QUOTE, "");
  const quick = [sql, withoutBlocks, unquoted, unquoted.replace(LINE_COMMENT, " ")];
  return mayCallSessionFunction(sql) ? [...quick, ...codeReadings(sql)] : quick;
}

/** True when the statement leaves state on the session: the connection must not be reused. */
export function altersSession(sql: string): boolean {
  if (statementStarts(sql).some(startsSessionStatement)) return true;
  if (USER_VARIABLE_ASSIGNMENT.test(sql)) return true;
  return lockReadings(sql).some((text) => NAMED_LOCK.test(text) || SELECT_INTO_TEMPORARY.test(text));
}
