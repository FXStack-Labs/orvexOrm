// driver/src/driver.ts
// What the exports call (plan §2.4): query, batch, ping, info, stats, the Studio query log
// (query-log.ts), and the synchronous shutdown. Validates the bridge input first, then borrows a pooled connection, runs the
// work, gives the connection back and adds the timings. A configuration error is answered
// by every call that needs the database (ADR 0004).

import { type BatchConnection, runBatch } from "./batch";
import { CancelFailures } from "./cancel-failures";
import type { ConfigResult, DriverConfig } from "./config/load";
import { POOL_RESERVE } from "./config/options";
import { LARGE_RESULT_CONVAR } from "./config/settings";
import { batchOptions, type QueryResult, queryResult } from "./driver-results";
import type { Logger } from "./fivem/log";
import { readParams } from "./fivem/params";
import type { QueryCanceller } from "./mysql/connection";
import { KillSwitch } from "./mysql/kill-switch";
import { mysqlOpeners } from "./mysql/pool-connector";
import type { ResultLimits } from "./mysql/result-set";
import { type StatementCacheStats, StatementCounters } from "./mysql/statements";
import { type Counters, type LatencyByKind, Observer, type ResourceLatency } from "./observe";
import { Breaker, DEFAULT_BREAKER_SETTINGS } from "./pool/breaker";
import { POOL_TIMINGS, Pool } from "./pool/pool";
import type { Connector, Lease, PoolConnection, PoolStats } from "./pool/types";
import { PoolPressure } from "./pool-pressure";
import { postgresOpener } from "./postgres/pool-connector";
import { DriverError, type ErrorCode } from "./protocol/envelope";
import { QUERY_LOG_CAPACITY, QueryLog, type QueryLogEntry } from "./query-log";
import { type BatchQuery, readBatch, readQueryOptions, readSql } from "./request";
import { readSessionId } from "./session/begin-options";
import {
  NOTHING_HELD,
  type OwnerStopMark,
  type SessionConnection,
  SessionRegistry,
  type SessionStats,
} from "./session/sessions";
import { altersSession, assertPoolSafe, leadingKeyword } from "./statement-guard";
import type { TxDialect } from "./transaction-steps";
import { DRIVER_VERSION } from "./version";

export type { QueryResult } from "./driver-results";

export type DriverConnection = PoolConnection &
  BatchConnection &
  SessionConnection & {
    readonly flavor: "mysql" | "mariadb" | "postgres";
    readonly serverVersion: string;
    readonly tls: boolean;
  };

export type Canceller = QueryCanceller & { close(): void };

export type DriverDeps = {
  readonly logger: Logger;
  /** Opens one pooled connection; the connector of the configured dialect by default. */
  readonly connector?: Connector<DriverConnection>;
  readonly canceller?: Canceller;
  /** Folder sslrootcert is relative to: the orvexorm resource. */
  readonly resourceDir?: string;
  /** Monotonic clock in ms (performance.now by default); tests drive it. */
  readonly now?: () => number;
  /** Game of the server, from the convar gamename ("gta5" for FiveM, "rdr3" for RedM); "gta5" by default. */
  readonly game?: string;
  /** Resource that runs the driver, the only one allowed to use the query log; "orvexorm" by default. */
  readonly resource?: string;
};

export type PingResult = { latencyMs: number };

/** Effective bounds, so the Lua watchdog waits as long as the driver may take. */
export type DriverLimits = { acquireTimeoutMs: number; queryTimeoutMs: number; transactionTimeoutMs: number };

export type DriverInfo = {
  version: string;
  dialect: "mysql" | "postgres" | null;
  flavor: "mysql" | "mariadb" | "postgres" | null;
  serverVersion: string | null;
  ready: boolean;
  tls: boolean | null;
  limits: DriverLimits | null;
  /** "gta5" (FiveM) or "rdr3" (RedM): the convar gamename, read at load. */
  game: string;
};

export type DriverStats = {
  pool: PoolStats | null;
  sessions: SessionStats;
  /** cancelFailures: timed-out queries whose server-side cancellation could not run. */
  counters: Counters & { readonly cancelFailures: number };
  errors: Record<string, number>;
  resources: Record<string, number>;
  /** Database time per resource since the start, its last stop or the last reset. */
  resourceLatency: Record<string, ResourceLatency>;
  /** Per call kind; commit and rollback are not timed. */
  latency: LatencyByKind;
  /** Prepared statement cache of the MySQL / MariaDB connections; null on PostgreSQL (unnamed statements). */
  statements: StatementCacheStats | null;
  /** Results (or batches) above orvex_large_result_rows (10 000 by default), by resource (A-18). */
  largeResults: Record<string, number>;
};

/** What the queryLog export answers: whether the log runs, how many entries it keeps, newest first. */
export type QueryLogState = { active: boolean; capacity: number; entries: QueryLogEntry[] };

/** Commands of the queryLog export. */
const QUERY_LOG_COMMANDS: ReadonlySet<string> = new Set(["start", "stop", "read"]);

const DEFAULT_RESOURCE = "orvexorm";

function errorCodeOf(error: unknown): ErrorCode {
  return error instanceof DriverError ? error.code : "INTERNAL_ERROR";
}

/** What the Studio query log keeps of a result: its row counts. */
type LoggedResult = { readonly rows: readonly unknown[]; readonly affectedRows: number };

/** One query log line of a call that answered. */
type LoggedStatement = { readonly sql: unknown; readonly durationMs: number; readonly result: LoggedResult };

/**
 * What a call leaves in the Studio query log: its lines when it answers (given its whole
 * duration), and the SQL of its line when it fails (a non-string SQL leaves no line).
 */
type LogPlan<T> = {
  readonly answered: (answer: T, durationMs: number) => readonly LoggedStatement[];
  readonly failed: (error: unknown) => unknown;
};

/** One statement: one line, its SQL as received. */
function statementPlan<T extends LoggedResult>(rawSql: unknown): LogPlan<T> {
  return {
    answered: (result, durationMs) => [{ sql: rawSql, durationMs, result }],
    failed: () => rawSql,
  };
}

/**
 * A batch: one line per query, each with its query's own time, the first one also with the
 * pool wait, so a batch held up by a full pool reads as slow as a query would. A failure is
 * one line covering the whole batch up to it (pool wait included). A list that is not one
 * leaves no line, as a non-string SQL does for a query.
 */
function batchPlan(rawQueries: unknown): LogPlan<{ results: QueryResult[] }> {
  const queries: readonly unknown[] = Array.isArray(rawQueries) ? rawQueries : [];
  return {
    answered: (answer) =>
      answer.results.map((result, position) => ({
        sql: sqlOf(queries[position]),
        durationMs: position === 0 ? result.durationMs + result.waitMs : result.durationMs,
        result,
      })),
    failed: (error) => (Array.isArray(rawQueries) ? failedBatchSql(queries, error) : undefined),
  };
}

function sqlOf(query: unknown): unknown {
  return typeof query === "object" && query !== null ? (query as { sql?: unknown }).sql : undefined;
}

/**
 * What the query log shows for a failed batch: the SQL of its failing query when the error
 * names one (details.index, 1-based), otherwise one line for the whole batch (pool, breaker,
 * connection, options or COMMIT): blaming its first query would point at the wrong statement.
 */
function failedBatchSql(queries: readonly unknown[], error: unknown): string {
  const index = error instanceof DriverError ? error.details.index : undefined;
  if (index !== undefined && Number.isInteger(index) && index >= 1 && index <= queries.length) {
    const sql = sqlOf(queries[index - 1]);
    if (typeof sql === "string") return sql;
  }
  return `batch of ${queries.length} statement${queries.length === 1 ? "" : "s"}`;
}

/** What FXServer assumes when the convar gamename is not set. */
const DEFAULT_GAME = "gta5";

type ServerFacts = Pick<DriverConnection, "flavor" | "serverVersion" | "tls">;

/** At most one large-result warning per resource in this period; the others are counted (A-18). */
const LARGE_RESULT_WARN_INTERVAL_MS = 60_000;

/** Large-result warnings of one resource: when the last one was logged, and how many since. */
type LargeResultWarnings = { readonly warnedAt: number; readonly unreported: number };

type Openers = { readonly open: Connector<DriverConnection>; readonly canceller: Canceller | null };

/**
 * MySQL cancels a timed-out query through KILL QUERY on a side connection; PostgreSQL
 * connections send their own CancelRequest, so they need no canceller.
 */
function openersFor(
  config: DriverConfig,
  resourceDir: string,
  counters: StatementCounters,
  cancelFailures: CancelFailures,
): Openers {
  const report = (reason: string) => cancelFailures.report(reason);
  if (config.connection.dialect === "postgres") {
    return { open: postgresOpener(config, resourceDir, report) as Connector<DriverConnection>, canceller: null };
  }
  const mysql = mysqlOpeners(config, resourceDir, counters);
  return {
    open: mysql.pooled as Connector<DriverConnection>,
    canceller: new KillSwitch(mysql.plain, undefined, report),
  };
}

function leftOpen(): DriverError {
  return new DriverError(
    "STATEMENT_UNSUPPORTED",
    "the statement left a transaction open (a procedure that starts one without COMMIT): its writes were rolled back",
  );
}

export class Driver {
  private readonly pool: Pool<DriverConnection> | null = null;
  private readonly canceller: Canceller | null = null;
  private readonly sessions: SessionRegistry<DriverConnection> | null = null;
  private readonly failure: DriverError | null = null;
  private readonly observer: Observer;
  private readonly now: () => number;
  private readonly statementCounters = new StatementCounters();
  private readonly cancelFailures: CancelFailures;
  /** Updated in place on the call path, never handed out (same policy as observe.ts). */
  private readonly largeWarnings = new Map<string, LargeResultWarnings>();
  /** Studio query log: empty and off unless a Studio session started it. */
  private readonly queryLogStore: QueryLog;
  private server: ServerFacts | null = null;
  private stopped = false;

  constructor(
    private readonly config: ConfigResult,
    private readonly deps: DriverDeps,
  ) {
    this.now = deps.now ?? (() => performance.now());
    const pressure = new PoolPressure(deps.logger, config.ok ? config.config.options.poolSize : 0, this.now);
    this.observer = new Observer(this.now, (code) => pressure.report(code));
    this.cancelFailures = new CancelFailures(deps.logger);
    this.queryLogStore = new QueryLog(this.now);
    if (!config.ok) {
      this.failure = config.error;
      return;
    }
    const openers =
      deps.connector === undefined
        ? openersFor(config.config, deps.resourceDir ?? ".", this.statementCounters, this.cancelFailures)
        : null;
    const open = deps.connector ?? (openers?.open as Connector<DriverConnection>);
    this.canceller = deps.canceller ?? openers?.canceller ?? null;
    this.pool = this.createPool(config.config, open);
    this.sessions = this.createSessions(config.config, this.pool);
  }

  private createSessions(config: DriverConfig, pool: Pool<DriverConnection>): SessionRegistry<DriverConnection> {
    const { options, settings } = config;
    return new SessionRegistry<DriverConnection>({
      dialect: config.connection.dialect,
      logger: this.deps.logger,
      canceller: this.canceller ?? undefined,
      limits: {
        total: options.poolSize - POOL_RESERVE,
        perResource: settings.sessionsPerResource,
        acquireTimeoutMs: options.acquireTimeoutMs,
        maxWaiting: options.maxWaiting,
        transactionTimeoutMs: settings.transactionTimeoutMs,
        queryTimeoutMs: settings.queryTimeoutMs,
      },
      acquire: () => pool.acquire(),
      release: (connection) => pool.release(connection),
    });
  }

  private createPool(config: DriverConfig, open: Connector<DriverConnection>): Pool<DriverConnection> {
    const { options, settings } = config;
    const remember = async (signal: AbortSignal): Promise<DriverConnection> => {
      const connection = await open(signal);
      this.server = { flavor: connection.flavor, serverVersion: connection.serverVersion, tls: connection.tls };
      return connection;
    };
    return new Pool(
      remember,
      {
        size: options.poolSize,
        acquireTimeoutMs: options.acquireTimeoutMs,
        maxWaiting: options.maxWaiting,
        bootWaitMs: settings.bootWaitMs,
        ...POOL_TIMINGS,
      },
      new Breaker(DEFAULT_BREAKER_SETTINGS, this.deps.logger),
      this.deps.logger,
    );
  }

  /** Warm-up connection; requests made before it succeeds wait (boot wait). */
  start(): void {
    this.pool?.start();
  }

  // ─── Exports ───

  query(
    owner: string,
    rawSql: unknown,
    rawParams: unknown,
    rawCount: unknown,
    rawOptions: unknown,
  ): Promise<QueryResult> {
    return this.observer.track("queries", owner, () =>
      this.logged(owner, statementPlan(rawSql), () => this.runQuery(owner, rawSql, rawParams, rawCount, rawOptions)),
    );
  }

  private async runQuery(
    owner: string,
    rawSql: unknown,
    rawParams: unknown,
    rawCount: unknown,
    rawOptions: unknown,
  ): Promise<QueryResult> {
    const pool = this.requirePool();
    const sql = readSql(rawSql);
    assertPoolSafe(sql);
    const params = readParams(rawParams, typeof rawCount === "number" ? rawCount : Number.NaN);
    const options = readQueryOptions(rawOptions, this.queryTimeoutMs());
    return this.withConnection(
      pool,
      async (connection, waitMs) => {
        const startedAt = performance.now();
        const result = await connection.query(sql, params, {
          timeoutMs: options.timeoutMs,
          columns: options.columns,
          insertIdColumn: options.insertIdColumn,
          canceller: this.canceller ?? undefined,
        });
        // Destroying the connection rolls these writes back: never a success. A SET (autocommit
        // = 0) wrote nothing and only drops its connection.
        if (connection.holdsTransaction && leadingKeyword(sql) !== "set") throw leftOpen();
        this.warnLargeResult(owner, result.rows.length);
        return queryResult(result, performance.now() - startedAt, waitMs);
      },
      altersSession(sql),
    );
  }

  batch(owner: string, rawQueries: unknown, rawOptions: unknown): Promise<{ results: QueryResult[] }> {
    return this.observer.track("batches", owner, () =>
      this.logged(owner, batchPlan(rawQueries), async () => {
        const pool = this.requirePool();
        return this.runBatchOn(pool, owner, readBatch(rawQueries), rawOptions);
      }),
    );
  }

  private async runBatchOn(
    pool: Pool<DriverConnection>,
    owner: string,
    queries: readonly BatchQuery[],
    rawOptions: unknown,
  ): Promise<{ results: QueryResult[] }> {
    const options = readQueryOptions(rawOptions, this.queryTimeoutMs());
    if (queries.length === 0) return { results: [] };
    const discard = queries.some((query) => altersSession(query.sql));
    return this.withConnection(
      pool,
      async (connection, waitMs) => {
        const results = await runBatch(
          connection,
          queries,
          batchOptions(options, this.canceller, this.resultLimits()),
          this.dialect(),
        );
        this.warnLargeResult(
          owner,
          results.reduce((total, result) => total + result.rows.length, 0),
        );
        return { results: results.map((result) => queryResult(result, result.durationMs, waitMs)) };
      },
      discard,
    );
  }

  // ─── Interactive sessions (ADR 0006) ───

  begin(owner: string, rawOptions: unknown): Promise<{ sessionId: string }> {
    return this.observer.track("sessions", owner, async () => this.requireSessions().begin(owner, rawOptions));
  }

  sessionQuery(
    owner: string,
    rawId: unknown,
    rawSql: unknown,
    rawParams: unknown,
    rawCount: unknown,
    rawOptions: unknown,
  ): Promise<QueryResult> {
    return this.observer.track("queries", owner, () =>
      this.logged(owner, statementPlan(rawSql), async () => {
        const sessions = this.requireSessions();
        const id = readSessionId(rawId);
        const startedAt = performance.now();
        const result = await sessions.query(owner, id, rawSql, rawParams, rawCount, rawOptions);
        this.warnLargeResult(owner, result.rows.length);
        return queryResult(result, performance.now() - startedAt, 0);
      }),
    );
  }

  commit(owner: string, rawId: unknown): Promise<Record<string, never>> {
    return this.observer.track(null, owner, async () => this.requireSessions().commit(owner, readSessionId(rawId)));
  }

  rollback(owner: string, rawId: unknown): Promise<{ alreadyClosed: boolean }> {
    return this.observer.track(null, owner, async () => this.requireSessions().rollback(owner, readSessionId(rawId)));
  }

  /** A consumer resource stopped: ROLLBACK of its sessions, started synchronously; its time by resource goes. */
  releaseOwner(owner: string): void {
    this.sessions?.releaseOwner(owner);
    this.observer.forgetResource(owner);
  }

  /** A consumer stop raised by a script, not confirmed yet (driver/src/fivem/resource-stop.ts). */
  markOwnerStop(owner: string): OwnerStopMark {
    return this.sessions?.markOwnerStop(owner) ?? { owner, generation: NOTHING_HELD };
  }

  /** That stop is confirmed: the sessions the stopped instance held are rolled back. */
  releaseMarked(mark: OwnerStopMark): void {
    this.sessions?.releaseMarked(mark);
    this.observer.forgetResource(mark.owner);
  }

  ping(): Promise<PingResult> {
    return this.observer.track("pings", null, async () => {
      const pool = this.requirePool();
      return this.withConnection(pool, async (connection) => {
        const startedAt = performance.now();
        await connection.ping();
        return { latencyMs: performance.now() - startedAt };
      });
    });
  }

  /** The dialect comes from the scheme; nothing about the host or the credentials. The game comes from the deps. */
  info(): DriverInfo {
    const dialect = this.config.ok ? this.config.config.connection.dialect : null;
    const server = this.server;
    return {
      version: DRIVER_VERSION,
      dialect,
      flavor: server?.flavor ?? null,
      serverVersion: server?.serverVersion ?? null,
      ready: !this.stopped && this.pool?.isBooted === true,
      tls: server?.tls ?? null,
      limits: this.config.ok
        ? {
            acquireTimeoutMs: this.config.config.options.acquireTimeoutMs,
            queryTimeoutMs: this.queryTimeoutMs(),
            transactionTimeoutMs: this.config.config.settings.transactionTimeoutMs,
          }
        : null,
      game: this.deps.game ?? DEFAULT_GAME,
    };
  }

  stats(): DriverStats {
    return {
      pool: this.pool?.stats() ?? null,
      sessions: this.sessions?.stats() ?? { open: 0, pinned: 0, waiting: 0, byResource: {} },
      counters: { ...this.observer.counters(), cancelFailures: this.cancelFailures.count },
      errors: this.observer.errorsByCode(),
      resources: this.observer.callsByResource(),
      resourceLatency: this.observer.latencyByResource(),
      latency: this.observer.latency(),
      statements: this.usesStatementCache() ? this.statementCounters.snapshot() : null,
      largeResults: this.observer.largeResultsByResource(),
    };
  }

  /**
   * Studio query log, for the resource that runs the driver only (the Studio is served by it):
   * `start` (with its lifetime in ms) begins a fresh log, `stop` forgets it, `read` returns it.
   * Answers without a database: it never touches the pool.
   */
  queryLog(owner: string, command: unknown, lifetimeMs: unknown): QueryLogState {
    if (owner !== (this.deps.resource ?? DEFAULT_RESOURCE)) {
      throw new DriverError("PERMISSION_DENIED", "only the resource that runs the driver can use the query log");
    }
    if (typeof command !== "string" || !QUERY_LOG_COMMANDS.has(command)) {
      throw new DriverError("PARAMS_INVALID", "the query log command must be start, stop or read");
    }
    if (command === "start") this.queryLogStore.start(lifetimeMs);
    if (command === "stop") this.queryLogStore.stop();
    return { active: this.queryLogStore.active, capacity: QUERY_LOG_CAPACITY, entries: this.queryLogStore.entries() };
  }

  /** Console `orvexorm reset`: the latency peaks, the recent window and the time by resource start over. */
  resetPeaks(): void {
    this.observer.resetPeaks();
  }

  private usesStatementCache(): boolean {
    return this.config.ok && this.config.config.connection.dialect === "mysql";
  }

  /** Resource stop: synchronous (an async onResourceStop never completes, spike S1). */
  shutdown(): void {
    this.stopped = true;
    this.sessions?.closeAll();
    this.pool?.close();
    this.canceller?.close();
  }

  // ─── Helpers ───

  /**
   * Runs one call and, while the Studio query log runs, keeps its lines there. The validation
   * runs inside `run`, so a call refused before reaching the database is logged like any other.
   */
  private async logged<T>(owner: string, plan: LogPlan<T>, run: () => Promise<T>): Promise<T> {
    if (!this.queryLogStore.active) return run();
    const startedAt = this.now();
    try {
      const answer = await run();
      for (const line of plan.answered(answer, this.now() - startedAt)) {
        this.logResult(owner, line.sql, line.durationMs, line.result);
      }
      return answer;
    } catch (error) {
      this.logFailure(owner, plan.failed(error), this.now() - startedAt, error);
      throw error;
    }
  }

  private logResult(owner: string, sql: unknown, durationMs: number, result: LoggedResult): void {
    if (typeof sql !== "string") return;
    this.queryLogStore.record({
      resource: owner,
      sql,
      durationMs,
      rows: result.rows.length,
      affectedRows: result.affectedRows,
    });
  }

  private logFailure(owner: string, sql: unknown, durationMs: number, error: unknown): void {
    if (typeof sql !== "string") return;
    this.queryLogStore.record({ resource: owner, sql, durationMs, error: errorCodeOf(error) });
  }

  private requirePool(): Pool<DriverConnection> {
    if (this.failure !== null) throw this.failure;
    if (this.pool === null) throw new DriverError("INTERNAL_ERROR", "the driver has no connection pool");
    return this.pool;
  }

  /** Only reached once requirePool passed: the configuration is valid. */
  private dialect(): TxDialect {
    if (!this.config.ok) throw new DriverError("INTERNAL_ERROR", "the driver has no configuration");
    return this.config.config.connection.dialect;
  }

  private requireSessions(): SessionRegistry<DriverConnection> {
    this.requirePool();
    if (this.sessions === null) throw new DriverError("INTERNAL_ERROR", "the driver has no session registry");
    return this.sessions;
  }

  private queryTimeoutMs(): number {
    return this.config.ok ? this.config.config.settings.queryTimeoutMs : 0;
  }

  private resultLimits(): ResultLimits | undefined {
    if (!this.config.ok) return undefined;
    const { maxRows, maxResultBytes } = this.config.config.options;
    return { maxRows, maxResultBytes };
  }

  /** `discard`: the work changed the session, so the connection is destroyed instead of reused. */
  private async withConnection<T>(
    pool: Pool<DriverConnection>,
    work: (connection: DriverConnection, waitMs: number) => Promise<T>,
    discard = false,
  ): Promise<T> {
    const lease: Lease<DriverConnection> = await pool.acquire();
    try {
      return await work(lease.connection, lease.waitMs);
    } finally {
      if (discard) lease.connection.destroy();
      pool.release(lease.connection);
    }
  }

  /**
   * Counts every large result in stats() and logs at most one line per resource a minute,
   * naming how many were not logged since (A-18). Never the SQL.
   */
  private warnLargeResult(owner: string, rows: number): void {
    // Plan §3.7: one result, or one batch with all its results together; 0 turns it off.
    const threshold = this.config.ok ? this.config.config.settings.largeResultRows : 0;
    if (threshold === 0 || rows <= threshold) return;
    this.observer.recordLargeResult(owner);
    const now = this.now();
    const previous = this.largeWarnings.get(owner);
    if (previous !== undefined && now - previous.warnedAt < LARGE_RESULT_WARN_INTERVAL_MS) {
      this.largeWarnings.set(owner, { ...previous, unreported: previous.unreported + 1 });
      return;
    }
    const since =
      previous === undefined || previous.unreported === 0 ? "" : `, ${previous.unreported} more since the last warning`;
    this.largeWarnings.set(owner, { warnedAt: now, unreported: 0 });
    this.deps.logger.warn(
      `resource ${owner} received ${rows} rows from one query or batch (${LARGE_RESULT_CONVAR}: ${threshold})${since}; ` +
        "paginate large reads (at most one warning a minute per resource, all counted in stats().largeResults)",
    );
  }
}
