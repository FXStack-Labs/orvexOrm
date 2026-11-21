// driver/src/mysql/connection.ts
// One authenticated MySQL / MariaDB connection: ping, queries (text or prepared), query
// timeout with server-side cancellation, closing. One command at a time; the pool (J4)
// hands a connection to one caller at a time.

import type { Socket } from "node:net";
import { DEFAULT_OPTIONS } from "../config/options";
import type { BindValue } from "../fivem/params";
import { DriverError } from "../protocol/envelope";
import type { PacketChannel } from "./channel";
import { type CommandContext, runText } from "./commands";
import { type Established, establish, type MysqlConnectParams, type ResultSettings } from "./connect";
import { COMMAND, PACKET, SERVER_STATUS } from "./constants";
import { parseErrPacket } from "./err-packet";
import type { Flavor } from "./handshake";
import { parseOkPacket } from "./ok-packet";
import { type MysqlQueryResult, toQueryResult } from "./query-result";
import type { Response, ResultLimits } from "./result-set";
import { StatementCache } from "./statements";

export type { MysqlConnectParams, ResultSettings } from "./connect";
export type { MysqlQueryResult } from "./query-result";

const UNEXPECTED_MESSAGE = "unexpected error while opening the database connection";

function commandTimeoutError(timeoutMs: number): DriverError {
  return new DriverError("CONNECTION_LOST", `the database server did not answer within ${timeoutMs} ms`, {
    retryable: true,
  });
}

export type ConnectionState = "idle" | "busy" | "cancelling" | "closed";

/** Asks the server to stop the running query of a connection (KILL QUERY); null when it cannot. */
export type QueryCanceller = { cancel(connectionId: number): Promise<void> | null };

export type QueryOptions = {
  /** 0 or absent: no limit. */
  readonly timeoutMs?: number | undefined;
  /** Also return the column names in order. */
  readonly columns?: boolean | undefined;
  /** Without one, a timed-out query closes the connection. */
  readonly canceller?: QueryCanceller | undefined;
  /** Result limits of this call instead of the configured ones (the remaining budget of a batch). */
  readonly limits?: ResultLimits | undefined;
};

const DEFAULT_CANCEL_GRACE_MS = 5000;
const CONNECTION_ID_SQL = "SELECT CONNECTION_ID()";
const CONNECTION_ID_COLUMN = "CONNECTION_ID()";
const BUSY_MESSAGE = "the connection is already running a command";

function defaultResults(): ResultSettings {
  const { timezone, maxRows, maxResultBytes } = DEFAULT_OPTIONS;
  return { timezone, maxRows, maxResultBytes };
}

function queryTimeoutError(timeoutMs: number): DriverError {
  return new DriverError("QUERY_TIMEOUT", `query timed out after ${timeoutMs} ms`, { retryable: true });
}

function delay<T>(ms: number, value: T): { promise: Promise<T>; cancel: () => void } {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const promise = new Promise<T>((resolve) => {
    timer = setTimeout(() => resolve(value), ms);
  });
  return { promise, cancel: () => clearTimeout(timer) };
}

export class MysqlConnection {
  private readonly socket: Socket;
  private readonly channel: PacketChannel;
  private readonly context: CommandContext;
  private readonly statements: StatementCache;
  private readonly cancelGraceMs: number;
  private current: ConnectionState = "idle";
  private idleWaiters: Array<(reusable: boolean) => void> = [];
  /** Server status flags of the last OK or end-of-rows packet; autocommit on at connect. */
  private status: number = SERVER_STATUS.AUTOCOMMIT;
  private resultBytes = 0;
  readonly serverVersion: string;
  readonly flavor: Flavor;
  /** Server thread id, the target of KILL QUERY; null when it cannot be bound exactly. */
  private threadId: number | null;
  readonly tls: boolean;
  readonly authMethod: string;

  constructor(
    established: Established,
    private readonly commandTimeoutMs: number,
    options: Pick<MysqlConnectParams, "results" | "statementCacheSize" | "cancelGraceMs"> = {},
  ) {
    this.socket = established.socket;
    this.channel = established.channel;
    this.serverVersion = established.greeting.serverVersion;
    this.flavor = established.greeting.flavor;
    this.threadId = established.greeting.connectionId;
    this.tls = established.tls;
    this.authMethod = established.authMethod;
    const results = options.results ?? defaultResults();
    this.context = { channel: this.channel, settings: { timezone: results.timezone }, limits: results };
    this.statements = new StatementCache(options.statementCacheSize);
    this.cancelGraceMs = options.cancelGraceMs ?? DEFAULT_CANCEL_GRACE_MS;
  }

  get state(): ConnectionState {
    return this.current;
  }

  /** No socket or protocol failure so far: the pool drops a connection the server closed while idle. */
  get isOpen(): boolean {
    return this.current !== "closed" && this.channel.isOpen;
  }

  /** Inside a transaction or with autocommit off, as the server last reported. */
  get holdsTransaction(): boolean {
    const inTransaction = (this.status & SERVER_STATUS.IN_TRANSACTION) !== 0;
    return inTransaction || (this.status & SERVER_STATUS.AUTOCOMMIT) === 0;
  }

  /** Size of the last result set read (0 for an OK answer). */
  get lastResultBytes(): number {
    return this.resultBytes;
  }

  /** The thread id (0 when it is unknown: such a connection is closed on timeout, never killed). */
  get connectionId(): number {
    return this.threadId ?? 0;
  }

  /**
   * MariaDB thread ids are 64-bit while the greeting carries 32: KILL QUERY with a truncated
   * id could stop another client's query, so the real id is read once after connecting.
   */
  async readThreadId(): Promise<void> {
    const { rows } = await this.query(CONNECTION_ID_SQL);
    const id = rows[0]?.[CONNECTION_ID_COLUMN];
    this.threadId = typeof id === "number" ? id : null;
  }

  /** Resolves once no command runs: true if the connection can be used again, false if closed. */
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

  /** End of a command: idle again unless the channel failed meanwhile. */
  private release(): void {
    if (this.current === "closed") return;
    if (!this.channel.isOpen) {
      this.markClosed();
      return;
    }
    this.current = "idle";
    this.settle(true);
  }

  private markClosed(): void {
    this.current = "closed";
    this.statements.clear();
    this.socket.destroy();
    this.settle(false);
  }

  /**
   * Bounds one command: when the server does not answer in time, the connection is closed
   * (its state is unknown) and the command fails with a retryable CONNECTION_LOST.
   */
  private async withDeadline<T>(command: Promise<T>): Promise<T> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const deadline = new Promise<never>((_resolve, reject) => {
      timer = setTimeout(() => {
        const error = commandTimeoutError(this.commandTimeoutMs);
        this.channel.abort(error);
        reject(error);
      }, this.commandTimeoutMs);
    });
    try {
      return await Promise.race([command, deadline]);
    } finally {
      clearTimeout(timer);
    }
  }

  private async exchange(payload: Buffer): Promise<Buffer> {
    await this.channel.write(payload);
    return this.channel.read();
  }

  /** COM_PING: resolves once the server answers OK, within the command timeout. */
  async ping(): Promise<void> {
    this.claim();
    try {
      this.channel.beginCommand();
      const reply = await this.withDeadline(this.exchange(Buffer.from([COMMAND.PING])));
      this.channel.endCommand();
      if (reply[0] === PACKET.ERR) {
        const error = parseErrPacket(reply);
        throw new DriverError("DB_ERROR", `ping failed (server error ${error.errno})`, {
          dbCode: error.errno,
          dbMessage: error.message,
        });
      }
      this.status = parseOkPacket(reply).statusFlags;
    } finally {
      this.release();
    }
  }

  /**
   * Runs one statement: the text protocol without params, a cached prepared statement
   * otherwise. Values are always bound, never written into the SQL.
   */
  async query(sql: string, params: readonly BindValue[] = [], options: QueryOptions = {}): Promise<MysqlQueryResult> {
    this.claim();
    const stop = new AbortController();
    const work = this.run(sql, params, options, stop.signal);
    const timeoutMs = options.timeoutMs ?? 0;
    if (timeoutMs <= 0) {
      try {
        return await work;
      } finally {
        this.release();
      }
    }
    return this.withQueryTimeout(work, timeoutMs, stop, options.canceller);
  }

  private async run(
    sql: string,
    params: readonly BindValue[],
    options: QueryOptions,
    signal: AbortSignal,
  ): Promise<MysqlQueryResult> {
    const context = options.limits === undefined ? this.context : { ...this.context, limits: options.limits };
    const response =
      params.length === 0 ? await runText(context, sql) : await this.statements.run(context, sql, params, signal);
    this.remember(response);
    return toQueryResult(sql, response, options.columns === true);
  }

  private remember(response: Response): void {
    const end = response.kind === "ok" ? response.ok : response.end;
    this.status = end.statusFlags;
    this.resultBytes = response.kind === "ok" ? 0 : response.bytes;
  }

  /** On expiry the signal stops the remaining commands of the query (no EXECUTE after a late PREPARE). */
  private async withQueryTimeout(
    work: Promise<MysqlQueryResult>,
    timeoutMs: number,
    stop: AbortController,
    canceller: QueryCanceller | undefined,
  ): Promise<MysqlQueryResult> {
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
    const error = queryTimeoutError(timeoutMs);
    stop.abort(error);
    this.current = "cancelling";
    void this.cancel(settled, canceller);
    throw error;
  }

  /**
   * After a timeout the connection stays out of use until the interrupted command has ended
   * and the KILL has run (a late KILL would hit the next query), for cancelGraceMs at most.
   */
  private async cancel(settled: Promise<boolean>, canceller: QueryCanceller | undefined): Promise<void> {
    const killing = this.threadId === null ? null : (canceller?.cancel(this.threadId) ?? null);
    if (killing === null) {
      this.markClosed();
      return;
    }
    const finished = Promise.all([settled, killing.catch(() => undefined)]).then(() => true);
    const grace = delay(this.cancelGraceMs, false);
    const stopped = await Promise.race([finished, grace.promise]);
    grace.cancel();
    if (stopped) this.release();
    else this.markClosed();
  }

  /** COM_QUIT without waiting for the server, then the socket is ended. */
  close(): void {
    this.current = "closed";
    this.statements.clear();
    this.channel.resetSequence();
    this.channel.write(Buffer.from([COMMAND.QUIT])).catch(() => undefined);
    this.socket.end();
    this.settle(false);
  }

  /** Immediate, synchronous teardown (resource stop). */
  destroy(): void {
    this.markClosed();
  }
}

function asConnectError(error: unknown): DriverError {
  if (!(error instanceof DriverError)) return new DriverError("INTERNAL_ERROR", UNEXPECTED_MESSAGE);
  if (error.code !== "CONNECTION_LOST") return error;
  return new DriverError("CONNECT_FAILED", "the database server closed the connection while it was opening", {
    retryable: true,
  });
}

function timeoutError(timeoutMs: number): DriverError {
  return new DriverError("CONNECT_TIMEOUT", `the database connection did not open within ${timeoutMs} ms`, {
    retryable: true,
  });
}

/**
 * Sockets of one opening attempt. Once the attempt is over (timeout or error), a socket
 * created later (a slow DNS answer) is destroyed at once, before it can authenticate.
 */
function socketGroup(): { track: <T extends Socket>(socket: T) => T; destroyAll: () => void } {
  const sockets: Socket[] = [];
  let closed = false;
  return {
    track(socket) {
      if (closed) socket.destroy();
      else sockets.push(socket);
      return socket;
    },
    destroyAll() {
      closed = true;
      for (const socket of sockets) socket.destroy();
    },
  };
}

async function open(params: MysqlConnectParams, track: <T extends Socket>(socket: T) => T): Promise<MysqlConnection> {
  const established = await establish(params, track);
  const connection = new MysqlConnection(established, params.commandTimeoutMs ?? params.connectTimeoutMs, params);
  if (connection.flavor === "mariadb") await connection.readThreadId();
  return connection;
}

function abortError(signal: AbortSignal): DriverError {
  return signal.reason instanceof DriverError
    ? signal.reason
    : new DriverError("POOL_CLOSED", "the orvexorm driver is stopping");
}

/**
 * Opens and authenticates a connection, bounded by connectTimeoutMs as a whole. Aborting
 * the signal (resource stop) destroys every socket of the attempt synchronously.
 */
export async function connectMysql(params: MysqlConnectParams, signal?: AbortSignal): Promise<MysqlConnection> {
  if (signal?.aborted) throw abortError(signal);
  const group = socketGroup();
  let timer: ReturnType<typeof setTimeout> | undefined;
  let onAbort: (() => void) | undefined;
  const deadline = new Promise<never>((_resolve, reject) => {
    timer = setTimeout(() => {
      group.destroyAll();
      reject(timeoutError(params.connectTimeoutMs));
    }, params.connectTimeoutMs);
    onAbort = () => {
      group.destroyAll();
      reject(abortError(signal as AbortSignal));
    };
    signal?.addEventListener("abort", onAbort, { once: true });
  });
  try {
    const connection = await Promise.race([open(params, group.track), deadline]);
    if (signal?.aborted) connection.destroy();
    return connection;
  } catch (error) {
    group.destroyAll();
    throw asConnectError(error);
  } finally {
    clearTimeout(timer);
    if (onAbort !== undefined) signal?.removeEventListener("abort", onAbort);
  }
}
