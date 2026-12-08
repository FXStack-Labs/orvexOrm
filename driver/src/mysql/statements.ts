// driver/src/mysql/statements.ts
// Prepared statements of one connection: an LRU cache keyed by SQL text (64 by default),
// evicted statements closed on the server, one re-preparation on error 1615. A query that
// timed out sends no further command: the signal is checked before each one.

import type { BindValue } from "../fivem/params";
import { DriverError } from "../protocol/envelope";
import { LruCache } from "../protocol/lru";
import { type CommandContext, closeStatement, execute, type PreparedStatement, prepare } from "./commands";
import type { Response } from "./result-set";

export const DEFAULT_STATEMENT_CACHE_SIZE = 64;

/** ER_NEED_REPREPARE: the table changed in a way the server could not absorb itself. */
const NEED_REPREPARE = 1615;

function checkParamCount(statement: PreparedStatement, params: readonly BindValue[]): void {
  if (statement.paramCount !== params.length) {
    throw new DriverError(
      "PARAMS_INVALID",
      `the statement has ${statement.paramCount} placeholders but ${params.length} params were given`,
    );
  }
}

function needsReprepare(error: unknown): boolean {
  return error instanceof DriverError && error.details.dbCode === NEED_REPREPARE;
}

export type StatementCacheStats = { readonly hits: number; readonly misses: number };

/**
 * Lookups of the statement caches of every connection of a pool (stats().statements): the
 * driver owns one and hands it to each connection, so the totals outlive the connections.
 */
export class StatementCounters {
  private counts: StatementCacheStats = { hits: 0, misses: 0 };

  record(hit: boolean): void {
    this.counts = hit
      ? { ...this.counts, hits: this.counts.hits + 1 }
      : { ...this.counts, misses: this.counts.misses + 1 };
  }

  snapshot(): StatementCacheStats {
    return this.counts;
  }
}

export class StatementCache {
  private readonly cache: LruCache<string, PreparedStatement>;
  private toClose: readonly number[] = [];

  constructor(
    size = DEFAULT_STATEMENT_CACHE_SIZE,
    private readonly counters?: StatementCounters,
  ) {
    this.cache = new LruCache(size, (statement) => {
      this.toClose = [...this.toClose, statement.id];
    });
  }

  /** Closes evicted statements one by one; those left after a cancellation wait for the next query. */
  private async flushCloses(context: CommandContext, signal: AbortSignal): Promise<void> {
    for (;;) {
      const [id, ...rest] = this.toClose;
      if (id === undefined) return;
      signal.throwIfAborted();
      this.toClose = rest;
      await closeStatement(context, id);
    }
  }

  /**
   * A cached statement, or a new one. The least recently used entry is only evicted once the
   * prepare succeeded: a failing SQL text never pushes a healthy statement out (the server
   * briefly holds one statement more than the cache size).
   */
  private async statementFor(context: CommandContext, sql: string, signal: AbortSignal): Promise<PreparedStatement> {
    const cached = this.cache.get(sql);
    this.counters?.record(cached !== undefined);
    if (cached !== undefined) return cached;
    signal.throwIfAborted();
    const statement = await prepare(context, sql);
    this.cache.set(sql, statement);
    await this.flushCloses(context, signal);
    return statement;
  }

  private executeChecked(
    context: CommandContext,
    statement: PreparedStatement,
    params: readonly BindValue[],
    signal: AbortSignal,
  ): Promise<Response> {
    checkParamCount(statement, params);
    signal.throwIfAborted();
    return execute(context, statement, params);
  }

  async run(
    context: CommandContext,
    sql: string,
    params: readonly BindValue[],
    signal: AbortSignal,
  ): Promise<Response> {
    await this.flushCloses(context, signal);
    const statement = await this.statementFor(context, sql, signal);
    try {
      return await this.executeChecked(context, statement, params, signal);
    } catch (error) {
      if (!needsReprepare(error)) throw error;
      // Queued like an eviction: closed now, or at the start of the next query if this one
      // timed out meanwhile (no command is sent after the timeout).
      this.cache.delete(sql);
      this.toClose = [...this.toClose, statement.id];
      await this.flushCloses(context, signal);
      const fresh = await this.statementFor(context, sql, signal);
      return this.executeChecked(context, fresh, params, signal);
    }
  }

  /** The server freed every statement (reset or new connection). */
  clear(): void {
    this.cache.clear();
    this.toClose = [];
  }
}
