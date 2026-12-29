// driver/src/batch.ts
// Atomic batch (plan §2.4, `batch` export): every query on one connection inside one
// transaction. On a failure the transaction is rolled back and the error carries the
// 1-based index of the failing query; a connection that is not idle any more (timed-out
// query being cancelled) is destroyed instead, which makes the server roll back.
// Losing the connection during COMMIT is COMMIT_UNKNOWN: nobody can tell what was written,
// and so is a query that ended the transaction itself (implicit commit of a DDL statement).
// A query that fails is checked too on MySQL / MariaDB: a DDL statement commits before it
// runs, so one that then fails has written the queries before it (endedByFailure).
// Bounds of a whole batch: the result limits apply to the sum of its results, and its
// queries share BATCH_TIMEOUT_FACTOR x the query timeout (START TRANSACTION and COMMIT keep
// their own query timeout each).

import type { QueryOptions } from "./mysql/connection";
import type { ResultLimits } from "./mysql/result-set";
import { DriverError } from "./protocol/envelope";
import type { DbQueryResult } from "./protocol/query-result";
import type { BatchQuery } from "./request";
import { abort, begin, commit, endedByFailure, type TxConnection, type TxDialect, typed } from "./transaction-steps";

export type BatchConnection = TxConnection;

export type TimedResult = DbQueryResult & { durationMs: number };

/** The queries of a batch share this many times the query timeout. */
export const BATCH_TIMEOUT_FACTOR = 2;

type Used = { readonly rows: number; readonly bytes: number };

function withIndex(error: unknown, index: number): DriverError {
  const failure = typed(error);
  return new DriverError(failure.code, failure.message, { ...failure.details, index }, failure.cause);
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
  dialect: TxDialect,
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
      if (await endedByFailure(connection, query.sql, typed(error), dialect, options)) throw implicitCommit(index);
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
  dialect: TxDialect,
): Promise<TimedResult[]> {
  const statementOptions: QueryOptions = { ...options, limits: undefined };
  await begin(connection, statementOptions);
  const results = await runQueries(connection, queries, options, dialect);
  await commit(connection, statementOptions);
  return results;
}
