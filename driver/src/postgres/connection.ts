// driver/src/postgres/connection.ts
// One authenticated PostgreSQL connection: ping, queries through the extended protocol,
// query timeout with CancelRequest, closing. One command at a time; the pool hands a
// connection to one caller at a time. "?" placeholders are numbered here (ADR 0009).

import type { Socket } from "node:net";
import { DEFAULT_OPTIONS } from "../config/options";
import type { BindValue } from "../fivem/params";
import type { ConnectionState, QueryOptions } from "../mysql/connection";
import type { ResultLimits } from "../mysql/result-set";
import { DriverError } from "../protocol/envelope";
import { PlaceholderRewriter } from "../protocol/placeholders";
import type { DbQueryResult } from "../protocol/query-result";
import { attemptConnection } from "../transport/connect-attempt";
import type { SocketTracker } from "../transport/socket";
import { type CancelTarget, sendCancel } from "./cancel";
import type { PgChannel } from "./channel";
import type { TxStatus } from "./constants";
import { type PgOutcome, runExtended, runSync } from "./extended-query";
import { terminate } from "./messages";
import { toPgQueryResult } from "./query-result";
import { establishPostgres, type PgConnectParams, type PgEstablished, type SessionState } from "./startup";

export type { PgConnectParams } from "./startup";

const DEFAULT_CANCEL_GRACE_MS = 5000;
const BUSY_MESSAGE = "the connection is already running a command";

/** One scan cache for the whole driver: every connection sees the same SQL texts. */
const SHARED_REWRITER = new PlaceholderRewriter();

function queryTimeoutError(timeoutMs: number): DriverError {
  return new DriverError("QUERY_TIMEOUT", `query timed out after ${timeoutMs} ms`, { retryable: true });
}

function commandTimeoutError(timeoutMs: number): DriverError {
  return new DriverError("CONNECTION_LOST", `the database server did not answer within ${timeoutMs} ms`, {
    retryable: true,
  });
}

function delay<T>(ms: number, value: T): { promise: Promise<T>; cancel: () => void } {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const promise = new Promise<T>((resolve) => {
    timer = setTimeout(() => resolve(value), ms);
  });
  return { promise, cancel: () => clearTimeout(timer) };
}

export class PostgresConnection {
  readonly flavor = "postgres" as const;
  readonly serverVersion: string;
  readonly tls: boolean;
  readonly authMethod: string;
  private readonly socket: Socket;
  private readonly channel: PgChannel;
  private readonly session: SessionState;
  private readonly target: CancelTarget;
  private readonly limits: ResultLimits;
  private readonly cancelGraceMs: number;
  private current: ConnectionState = "idle";
  private idleWaiters: Array<(reusable: boolean) => void> = [];
  private status: TxStatus;
  private resultBytes = 0;

  constructor(
    established: PgEstablished,
    private readonly params: PgConnectParams,
  ) {
    this.socket = established.socket;
    this.channel = established.channel;
    this.session = established.state;
    this.serverVersion = established.serverVersion;
    this.tls = established.tls;
    this.authMethod = established.authMethod;
    this.status = established.txStatus;
    this.target = { processId: established.processId, secretKey: established.secretKey };
    const { maxRows, maxResultBytes } = params.results ?? DEFAULT_OPTIONS;
    this.limits = { maxRows, maxResultBytes };
    this.cancelGraceMs = params.cancelGraceMs ?? DEFAULT_CANCEL_GRACE_MS;
  }

  get state(): ConnectionState {
    return this.current;
  }

  get isOpen(): boolean {
    return this.current !== "closed" && this.channel.isOpen && this.session.broken === null;
  }

  /** Inside a transaction block ("T") or a failed one ("E"), as the last ReadyForQuery said. */
  get holdsTransaction(): boolean {
    return this.status !== "I";
  }

  get txStatus(): TxStatus {
    return this.status;
  }

  get lastResultBytes(): number {
    return this.resultBytes;
  }

  /** Backend process id (the target of CancelRequest). */
  get processId(): number {
    return this.target.processId;
  }

  /** A server parameter value, as last reported (ParameterStatus). */
  parameter(name: string): string | undefined {
    return this.session.parameters.get(name);
  }

  idle(): Promise<boolean> {
    if (this.current === "idle") return Promise.resolve(true);
    if (this.current === "closed") return Promise.resolve(false);
    return new Promise((resolve) => this.idleWaiters.push(resolve));
  }

  private settle(reusable: boolean): void {
    const waiters = this.idleWaiters;
    this.idleWaiters = [];
    for (const resolve of waiters) resolve(reusable);
  }

  private claim(): void {
    if (this.current === "closed") {
      throw new DriverError("CONNECTION_LOST", "the database connection is closed", { retryable: true });
    }
    if (this.current !== "idle") throw new DriverError("INTERNAL_ERROR", BUSY_MESSAGE);
    this.current = "busy";
  }

  private release(): void {
    if (this.current === "closed") return;
    if (!this.channel.isOpen || this.session.broken !== null) {
      this.markClosed();
      return;
    }
    this.current = "idle";
    this.settle(true);
  }

  private markClosed(): void {
    this.current = "closed";
    this.socket.destroy();
    this.settle(false);
  }

  /** A command the server does not answer in time closes the connection (its state is unknown). */
  private async withDeadline<T>(command: Promise<T>): Promise<T> {
    const timeoutMs = this.params.commandTimeoutMs ?? this.params.connectTimeoutMs;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const deadline = new Promise<never>((_resolve, reject) => {
      timer = setTimeout(() => {
        const error = commandTimeoutError(timeoutMs);
        this.channel.abort(error);
        reject(error);
      }, timeoutMs);
    });
    try {
      return await Promise.race([command, deadline]);
    } finally {
      clearTimeout(timer);
    }
  }

  /** Sync: resolves once the backend answers ReadyForQuery, within the command timeout. */
  async ping(): Promise<void> {
    this.claim();
    try {
      this.status = await this.withDeadline(runSync(this.channel));
    } finally {
      this.release();
    }
  }

  /**
   * Runs one statement. "?" placeholders become $n (n checked before anything is sent);
   * values are always bound, never written into the SQL. `canceller` is ignored: PostgreSQL
   * cancels through the connection's own CancelRequest.
   */
  async query(sql: string, params: readonly BindValue[] = [], options: QueryOptions = {}): Promise<DbQueryResult> {
    const text = SHARED_REWRITER.rewrite(sql, params.length);
    this.claim();
    const work = this.run(text, params, options);
    const timeoutMs = options.timeoutMs ?? 0;
    if (timeoutMs <= 0) {
      try {
        return await work;
      } finally {
        this.release();
      }
    }
    return this.withQueryTimeout(work, timeoutMs);
  }

  private async run(sql: string, params: readonly BindValue[], options: QueryOptions): Promise<DbQueryResult> {
    this.session.warnings = 0;
    const limits = options.limits ?? this.limits;
    const settings = { timezone: this.params.results?.timezone ?? DEFAULT_OPTIONS.timezone };
    let answer: PgOutcome;
    try {
      answer = await runExtended(this.channel, sql, params, limits, settings);
    } catch (error) {
      // A session parameter changed mid-answer explains a value that no longer decodes.
      throw this.session.broken ?? error;
    }
    const { outcome, txStatus } = answer;
    this.status = txStatus;
    this.resultBytes = outcome.ok ? outcome.value.bytes : 0;
    if (this.session.broken !== null) throw this.session.broken;
    if (!outcome.ok) throw outcome.error;
    return toPgQueryResult(outcome.value, this.session.warnings, options);
  }

  private async withQueryTimeout(work: Promise<DbQueryResult>, timeoutMs: number): Promise<DbQueryResult> {
    const settled = work.then(
      () => true,
      () => true,
    );
    const expiry = delay(timeoutMs, false);
    const inTime = await Promise.race([settled, expiry.promise]);
    expiry.cancel();
    if (inTime) {
      this.release();
      return work;
    }
    this.current = "cancelling";
    void this.cancel(settled);
    throw queryTimeoutError(timeoutMs);
  }

  /**
   * After a timeout the connection stays out of use until the interrupted command has ended
   * (the server answers 57014 then ReadyForQuery) and the cancel request is done, so a late
   * cancel cannot hit the next query; for cancelGraceMs at most, then the socket is destroyed.
   */
  private async cancel(settled: Promise<boolean>): Promise<void> {
    const cancelling = sendCancel(this.params, this.target);
    const finished = Promise.all([settled, cancelling]).then(() => true);
    const grace = delay(this.cancelGraceMs, false);
    const stopped = await Promise.race([finished, grace.promise]);
    grace.cancel();
    if (stopped) this.release();
    else this.markClosed();
  }

  /** Terminate without waiting for the server, then the socket is ended. */
  close(): void {
    if (this.current !== "closed") this.channel.writeAndForget(terminate());
    this.current = "closed";
    this.socket.end();
    this.settle(false);
  }

  /** Immediate, synchronous teardown (resource stop). */
  destroy(): void {
    this.markClosed();
  }
}

async function open(params: PgConnectParams, track: SocketTracker): Promise<PostgresConnection> {
  return new PostgresConnection(await establishPostgres(params, track), params);
}

/**
 * Opens and authenticates a connection, bounded by connectTimeoutMs as a whole. Aborting
 * the signal (resource stop) destroys every socket of the attempt synchronously.
 */
export function connectPostgres(params: PgConnectParams, signal?: AbortSignal): Promise<PostgresConnection> {
  return attemptConnection((track) => open(params, track), params.connectTimeoutMs, signal);
}
