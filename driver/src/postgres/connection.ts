// driver/src/postgres/connection.ts
// One authenticated PostgreSQL connection: ping, queries through the extended protocol,
// query timeout with CancelRequest, closing. One command at a time; the pool hands a
// connection to one caller at a time. "?" placeholders are numbered here (ADR 0009).

import type { Socket } from "node:net";
import { DEFAULT_OPTIONS } from "../config/options";
import type { BindValue } from "../fivem/params";
import type { QueryOptions } from "../mysql/connection";
import type { ResultLimits } from "../mysql/result-set";
import { CommandCycle, type ConnectionState, DEFAULT_CANCEL_GRACE_MS } from "../protocol/command-cycle";
import type { DriverError } from "../protocol/envelope";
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

/** One scan cache for the whole driver: every connection sees the same SQL texts. */
const SHARED_REWRITER = new PlaceholderRewriter();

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
  private readonly cycle: CommandCycle;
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
    this.target = { processId: established.processId, secretKey: established.secretKey, peer: established.peer };
    const { maxRows, maxResultBytes } = params.results ?? DEFAULT_OPTIONS;
    this.limits = { maxRows, maxResultBytes };
    this.cycle = new CommandCycle(
      {
        healthy: () => this.channel.isOpen && this.session.broken === null,
        teardown: () => this.socket.destroy(),
      },
      params.cancelGraceMs ?? DEFAULT_CANCEL_GRACE_MS,
    );
  }

  get state(): ConnectionState {
    return this.cycle.state;
  }

  get isOpen(): boolean {
    return this.cycle.state !== "closed" && this.channel.isOpen && this.session.broken === null;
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
    return this.cycle.idle();
  }

  /** Ends the wait of the running query now with `error`, then cancels it as a timeout does. */
  interrupt(error: DriverError): boolean {
    return this.cycle.interrupt(error);
  }

  /** A command the server does not answer in time closes the connection (its state is unknown). */
  private withDeadline<T>(command: Promise<T>): Promise<T> {
    const timeoutMs = this.params.commandTimeoutMs ?? this.params.connectTimeoutMs;
    return this.cycle.withDeadline(command, timeoutMs, (error) => this.channel.abort(error));
  }

  /** Sync: resolves once the backend answers ReadyForQuery, within the command timeout. */
  async ping(): Promise<void> {
    this.cycle.claim();
    try {
      this.status = await this.withDeadline(runSync(this.channel));
    } finally {
      this.cycle.release();
    }
  }

  /**
   * Runs one statement. "?" placeholders become $n (n checked before anything is sent);
   * values are always bound, never written into the SQL. `canceller` is ignored: PostgreSQL
   * cancels through the connection's own CancelRequest.
   */
  async query(sql: string, params: readonly BindValue[] = [], options: QueryOptions = {}): Promise<DbQueryResult> {
    const text = SHARED_REWRITER.rewrite(sql, params.length);
    this.cycle.claim();
    const work = this.run(text, params, options);
    const timeoutMs = options.timeoutMs ?? 0;
    if (timeoutMs <= 0) return this.cycle.untimed(work);
    // The interrupted command ends with 57014 then ReadyForQuery; until then (and until the
    // cancel request is done) the connection stays out of use.
    return this.cycle.timed(work, timeoutMs, { requestCancel: () => sendCancel(this.params, this.target) });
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

  /** Terminate without waiting for the server, then the socket is ended. */
  close(): void {
    if (this.cycle.state !== "closed") this.channel.writeAndForget(terminate());
    this.cycle.markClosedPolitely();
    this.socket.end();
  }

  /** Immediate, synchronous teardown (resource stop). */
  destroy(): void {
    this.cycle.markClosed();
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
