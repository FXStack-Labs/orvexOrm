// driver/src/batch.ts
// Atomic batch (plan §2.4, `batch` export): every query on one connection inside one
// transaction. On a failure the transaction is rolled back and the error carries the
// 1-based index of the failing query; a connection that is not idle any more (timed-out
// query being cancelled) is destroyed instead, which makes the server roll back.
// Losing the connection during COMMIT is COMMIT_UNKNOWN: nobody can tell what was written,
// and so is a query that ended the transaction itself (implicit commit of a DDL statement).
// Bounds of a whole batch: the result limits apply to the sum of its results, and its
// queries share BATCH_TIMEOUT_FACTOR x the query timeout (START TRANSACTION and COMMIT keep
// their own query timeout each).

import type { BindValue } from "./fivem/params";
import type { ConnectionState, QueryOptions } from "./mysql/connection";
import type { ResultLimits } from "./mysql/result-set";
import { DriverError } from "./protocol/envelope";
import type { DbQueryResult } from "./protocol/query-result";
import type { BatchQuery } from "./request";

export type BatchConnection = {
  readonly state: ConnectionState;
  /** Still inside the transaction the batch opened. */
  readonly holdsTransaction: boolean;
  /** Size of the last result read, counted against the batch's maxResultBytes. */
  readonly lastResultBytes: number;
  query(sql: string, params?: readonly BindValue[], options?: QueryOptions): Promise<DbQueryResult>;
  destroy(): void;
};

export type TimedResult = DbQueryResult & { durationMs: number };

/** The queries of a batch share this many times the query timeout. */
export const BATCH_TIMEOUT_FACTOR = 2;

const UNEXPECTED_MESSAGE = "unexpected driver error while running the batch";
const COMMIT_UNKNOWN_MESSAGE =
  "the connection was lost during COMMIT: the batch may or may not have been written; check before retrying";

type Used = { readonly rows: number; readonly bytes: number };

function typed(error: unknown): DriverError {
  return error instanceof DriverError ? error : new DriverError("INTERNAL_ERROR", UNEXPECTED_MESSAGE);
}

function withIndex(error: unknown, index: number): DriverError {
  const failure = typed(error);
  return new DriverError(failure.code, failure.message, { ...failure.details, index });
}

function implicitCommit(index: number): DriverError {
  return new DriverError(
    "COMMIT_UNKNOWN",
    `query ${index} of the batch ended its transaction (implicit commit, as DDL or LOCK TABLES do): ` +
      `the queries before it were written, the next ones did not run; keep such statements out of a batch`,
    { retryable: false },
  );
}

function batchTooLarge(limits: ResultLimits, index: number): DriverError {
  return new DriverError(
    "RESULT_TOO_LARGE",
    `the batch results exceed ${limits.maxRows} rows or ${limits.maxResultBytes} bytes in total; ` +
      "split the batch or paginate its reads",
    { index },
  );
}

function batchTimeout(timeoutMs: number, index: number): DriverError {
  return new DriverError(
    "QUERY_TIMEOUT",
    `the batch did not finish within ${BATCH_TIMEOUT_FACTOR * timeoutMs} ms (${BATCH_TIMEOUT_FACTOR} x the query timeout)`,
    { retryable: true, index },
  );
}

/** The server answered (MySQL errno or PostgreSQL SQLSTATE), as opposed to a lost connection. */
function isServerAnswer(error: DriverError): boolean {
  if (error.code === "CONNECTION_LOST") return false;
  return error.details.dbCode !== undefined || error.details.sqlState !== undefined;
}

/** ROLLBACK on an idle connection; anything else is destroyed (the server then rolls back). */
async function abort(connection: BatchConnection, options: QueryOptions): Promise<void> {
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

async function begin(connection: BatchConnection, options: QueryOptions): Promise<void> {
  try {
    await connection.query("START TRANSACTION", [], options);
  } catch (error) {
    await abort(connection, options);
    throw typed(error);
  }
}

async function commit(connection: BatchConnection, options: QueryOptions): Promise<void> {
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

/** Options of one query: the time and the result budget the batch has left. */
function queryOptions(options: QueryOptions, deadline: number | null, used: Used, index: number): QueryOptions {
  const { limits } = options;
  const budget =
    limits === undefined
      ? undefined
      : { maxRows: limits.maxRows - used.rows, maxResultBytes: limits.maxResultBytes - used.bytes };
  if (deadline === null) return { ...options, limits: budget };
  const left = Math.floor(deadline - performance.now());
  if (left <= 0) throw batchTimeout(options.timeoutMs ?? 0, index);
  return { ...options, limits: budget, timeoutMs: Math.min(options.timeoutMs ?? left, left) };
}

function failureOf(error: unknown, options: QueryOptions, index: number): DriverError {
  const failure = withIndex(error, index);
  if (failure.code === "RESULT_TOO_LARGE" && options.limits !== undefined) return batchTooLarge(options.limits, index);
  return failure;
}

async function runQueries(
  connection: BatchConnection,
  queries: readonly BatchQuery[],
  options: QueryOptions,
): Promise<TimedResult[]> {
  const timeoutMs = options.timeoutMs ?? 0;
  const deadline = timeoutMs > 0 ? performance.now() + BATCH_TIMEOUT_FACTOR * timeoutMs : null;
  const results: TimedResult[] = [];
  let used: Used = { rows: 0, bytes: 0 };
  for (const [position, query] of queries.entries()) {
    const index = position + 1;
    const startedAt = performance.now();
    try {
      const queryOptionsAt = { ...queryOptions(options, deadline, used, index), insertIdColumn: query.insertIdColumn };
      const result = await connection.query(query.sql, query.params, queryOptionsAt);
      results.push({ ...result, durationMs: performance.now() - startedAt });
      used = { rows: used.rows + result.rows.length, bytes: used.bytes + connection.lastResultBytes };
    } catch (error) {
      await abort(connection, options);
      throw failureOf(error, options, index);
    }
    if (!connection.holdsTransaction) throw implicitCommit(index);
  }
  return results;
}

export async function runBatch(
  connection: BatchConnection,
  queries: readonly BatchQuery[],
  options: QueryOptions,
): Promise<TimedResult[]> {
  const statementOptions: QueryOptions = { ...options, limits: undefined };
  await begin(connection, statementOptions);
  const results = await runQueries(connection, queries, options);
  await commit(connection, statementOptions);
  return results;
}
