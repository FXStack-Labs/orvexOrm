// driver/src/transaction-steps.ts
// Opening, committing and abandoning a transaction on one connection, shared by the atomic
// batch and the interactive sessions (ADR 0006). A server error that answers COMMIT means
// nothing was written; losing the connection (or the time limit) during COMMIT is
// COMMIT_UNKNOWN: nobody can tell what was written. Abandoning sends ROLLBACK on an idle
// connection and destroys any other one, which makes the server roll back.
// MySQL and MariaDB commit before running a DDL statement, even one that then fails: after a
// server error, endedByFailure reads the transaction state again (an ERR packet has none). A
// DDL statement without an answer (time limit, lost connection) counts as committed.

import type { IsolationLevel } from "./config/settings";
import type { BindValue } from "./fivem/params";
import type { ConnectionState, QueryOptions } from "./mysql/connection";
import { DriverError, type ErrorCode } from "./protocol/envelope";
import type { DbQueryResult } from "./protocol/query-result";
import { leadingKeyword } from "./statement-guard";

export type TxConnection = {
  readonly state: ConnectionState;
  /** Still inside the transaction it opened. */
  readonly holdsTransaction: boolean;
  /** Size of the last result read, counted against the batch's maxResultBytes. */
  readonly lastResultBytes: number;
  query(sql: string, params?: readonly BindValue[], options?: QueryOptions): Promise<DbQueryResult>;
  destroy(): void;
};

export type TxDialect = "mysql" | "postgres";

export type StartOptions = {
  /** null: the level of the connection (orvex_transaction_isolation_level). */
  readonly isolation: IsolationLevel | null;
  readonly readOnly: boolean;
};

export const DEFAULT_START: StartOptions = { isolation: null, readOnly: false };

const UNEXPECTED_MESSAGE = "unexpected driver error while running the transaction";
/** A no-op statement: its OK answer carries the transaction state the ERR before it lacked. */
const STATE_PROBE = "DO 0";
/** Errors that roll the transaction back by themselves: their own code says what happened. */
const ROLLED_BACK_BY_SERVER: ReadonlySet<ErrorCode> = new Set(["DEADLOCK", "LOCK_TIMEOUT", "SERIALIZATION_FAILURE"]);
/** DDL statements MySQL and MariaDB commit before running: a lock wait or a time limit comes after. */
const DDL_KEYWORDS: ReadonlySet<string> = new Set(["alter", "create", "drop", "rename", "truncate"]);
/** No answer from the server: nobody can tell how far the statement went. */
const UNANSWERED: ReadonlySet<ErrorCode> = new Set(["QUERY_TIMEOUT", "CONNECTION_LOST"]);
const COMMIT_UNKNOWN_MESSAGE =
  "the connection was lost during COMMIT: the transaction may or may not have been written; check before retrying";

export function typed(error: unknown): DriverError {
  return error instanceof DriverError ? error : new DriverError("INTERNAL_ERROR", UNEXPECTED_MESSAGE, {}, error);
}

/** The server answered (MySQL errno or PostgreSQL SQLSTATE), as opposed to a lost connection. */
export function isServerAnswer(error: DriverError): boolean {
  if (error.code === "CONNECTION_LOST") return false;
  return error.details.dbCode !== undefined || error.details.sqlState !== undefined;
}

/**
 * Statements that open the transaction. Closed lists: the level is written into the SQL, so
 * it never comes from free text. MySQL sets the level of the next transaction only
 * (SET TRANSACTION without SESSION); PostgreSQL takes every mode in START TRANSACTION.
 */
export function startStatements(dialect: TxDialect, options: StartOptions = DEFAULT_START): string[] {
  if (dialect === "postgres") {
    const modes = [
      ...(options.isolation === null ? [] : [`ISOLATION LEVEL ${options.isolation}`]),
      ...(options.readOnly ? ["READ ONLY"] : []),
    ];
    return [modes.length === 0 ? "START TRANSACTION" : `START TRANSACTION ${modes.join(", ")}`];
  }
  const level = options.isolation === null ? [] : [`SET TRANSACTION ISOLATION LEVEL ${options.isolation}`];
  return [...level, options.readOnly ? "START TRANSACTION READ ONLY" : "START TRANSACTION"];
}

/**
 * MySQL / MariaDB: true when a statement answered by a server error had already ended the
 * transaction (implicit commit of a DDL statement that then failed). Only a server answer on
 * an idle connection is probed, with one DO 0; a probe that fails proves nothing (false). A DDL
 * statement sent without getting an answer is taken as committed: retrying would write twice.
 * PostgreSQL never commits implicitly: it is never probed.
 */
export async function endedByFailure(
  connection: TxConnection,
  sql: string,
  error: DriverError,
  dialect: TxDialect,
  options: QueryOptions,
): Promise<boolean> {
  if (dialect !== "mysql") return false;
  const ddl = DDL_KEYWORDS.has(leadingKeyword(sql));
  if (connection.state !== "idle") return ddl && UNANSWERED.has(error.code);
  if (!isServerAnswer(error) || (!ddl && ROLLED_BACK_BY_SERVER.has(error.code))) return false;
  try {
    await connection.query(STATE_PROBE, [], options);
  } catch {
    return false;
  }
  return !connection.holdsTransaction;
}

/** ROLLBACK on an idle connection; anything else is destroyed (the server then rolls back). */
export async function abort(connection: TxConnection, options: QueryOptions): Promise<void> {
  if (connection.state !== "idle") {
    connection.destroy();
    return;
  }
  try {
    await connection.query("ROLLBACK", [], options);
  } catch {
    connection.destroy();
  }
}

export async function begin(
  connection: TxConnection,
  options: QueryOptions,
  statements: readonly string[] = ["START TRANSACTION"],
): Promise<void> {
  try {
    for (const statement of statements) await connection.query(statement, [], options);
  } catch (error) {
    await abort(connection, options);
    throw typed(error);
  }
}

export async function commit(connection: TxConnection, options: QueryOptions): Promise<void> {
  try {
    await connection.query("COMMIT", [], options);
  } catch (error) {
    const failure = typed(error);
    // A server error answers the COMMIT: the transaction was not written.
    if (isServerAnswer(failure)) {
      await abort(connection, options);
      throw failure;
    }
    connection.destroy();
    throw new DriverError("COMMIT_UNKNOWN", COMMIT_UNKNOWN_MESSAGE, { retryable: false });
  }
}
