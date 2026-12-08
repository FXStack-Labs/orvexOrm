// driver/src/mysql/connection.ts
// One authenticated MySQL / MariaDB connection: ping, queries (text or prepared), query
// timeout with server-side cancellation, closing. One command at a time; the pool (J4)
// hands a connection to one caller at a time.

import type { Socket } from "node:net";
import type { Timezone } from "../config/option-values";
import { DEFAULT_OPTIONS } from "../config/options";
import type { BindValue } from "../fivem/params";
import { CommandCycle, type ConnectionState, DEFAULT_CANCEL_GRACE_MS } from "../protocol/command-cycle";
import { DriverError } from "../protocol/envelope";
import { attemptConnection } from "../transport/connect-attempt";
import { protocolError } from "../transport/packet-reader";
import type { SocketTracker } from "../transport/socket";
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

export type { ConnectionState } from "../protocol/command-cycle";
export type { MysqlConnectParams, ResultSettings } from "./connect";
export type { MysqlQueryResult } from "./query-result";

const UTC_OFFSET = "+00:00";
/**
 * The only zones written into SQL: the parsed option is "+HH:MM" or "-HH:MM" (checked
 * again here), never free text. A text query, so no statement cache slot is taken.
 */
const OFFSET_ZONE = /^[+-][0-9]{2}:[0-9]{2}$/;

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
  /** PostgreSQL: column read back as insertId (RETURNING); ignored by MySQL. */
  readonly insertIdColumn?: string | null | undefined;
};

const CONNECTION_ID_SQL = "SELECT CONNECTION_ID()";
const CONNECTION_ID_COLUMN = "CONNECTION_ID()";

function defaultResults(): ResultSettings {
  const { timezone, maxRows, maxResultBytes } = DEFAULT_OPTIONS;
  return { timezone, maxRows, maxResultBytes };
}

export class MysqlConnection {
  private readonly socket: Socket;
  private readonly channel: PacketChannel;
  private readonly context: CommandContext;
  private readonly statements: StatementCache;
  private readonly cycle: CommandCycle;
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
    options: Pick<MysqlConnectParams, "results" | "statementCacheSize" | "statementCounters" | "cancelGraceMs"> = {},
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
    this.statements = new StatementCache(options.statementCacheSize, options.statementCounters);
    this.cycle = new CommandCycle(
      {
        healthy: () => this.channel.isOpen,
        teardown: () => {
          this.statements.clear();
          this.socket.destroy();
        },
      },
      options.cancelGraceMs ?? DEFAULT_CANCEL_GRACE_MS,
    );
  }

  get state(): ConnectionState {
    return this.cycle.state;
  }

  /** No socket or protocol failure so far: the pool drops a connection the server closed while idle. */
  get isOpen(): boolean {
    return this.cycle.state !== "closed" && this.channel.isOpen;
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
   * The greeting id is read in clear before TLS starts (an on-path attacker can rewrite it)
   * and MariaDB thread ids are 64-bit while the greeting carries 32: KILL QUERY with such an
   * id could stop another client's query, so the real id is read once after authentication.
   */
  async readThreadId(): Promise<void> {
    const { rows } = await this.query(CONNECTION_ID_SQL);
    const id = rows[0]?.[CONNECTION_ID_COLUMN];
    this.threadId = typeof id === "number" ? id : null;
  }

  /** Resolves once no command runs: true if the connection can be used again, false if closed. */
  idle(): Promise<boolean> {
    return this.cycle.idle();
  }

  /** Ends the wait of the running query now with `error`, then cancels it as a timeout does. */
  interrupt(error: DriverError): boolean {
    return this.cycle.interrupt(error);
  }

  private withDeadline<T>(command: Promise<T>): Promise<T> {
    return this.cycle.withDeadline(command, this.commandTimeoutMs, (error) => this.channel.abort(error));
  }

  private async exchange(payload: Buffer): Promise<Buffer> {
    await this.channel.write(payload);
    return this.channel.read();
  }

  /** COM_PING: resolves once the server answers OK, within the command timeout. */
  async ping(): Promise<void> {
    this.cycle.claim();
    try {
      this.channel.beginCommand();
      const reply = await this.withDeadline(this.exchange(Buffer.from([COMMAND.PING])));
      this.channel.endCommand();
      const answer = this.readPingAnswer(reply);
      if (answer instanceof DriverError) throw answer;
      this.status = answer;
    } finally {
      this.cycle.release();
    }
  }

  /**
   * The status flags of an OK, or DB_ERROR for a well-formed ERR (the connection stays usable).
   * Any other answer leaves the stream unknown: the channel fails, as for any command.
   */
  private readPingAnswer(reply: Buffer): number | DriverError {
    try {
      if (reply[0] !== PACKET.ERR) return parseOkPacket(reply).statusFlags;
      const error = parseErrPacket(reply);
      return new DriverError("DB_ERROR", `ping failed (server error ${error.errno})`, {
        dbCode: error.errno,
        dbMessage: error.message,
      });
    } catch (error) {
      const failure = error instanceof DriverError ? error : protocolError("malformed ping answer");
      this.channel.abort(failure);
      throw failure;
    }
  }

  /**
   * Runs one statement: the text protocol without params, a cached prepared statement
   * otherwise. Values are always bound, never written into the SQL.
   */
  async query(sql: string, params: readonly BindValue[] = [], options: QueryOptions = {}): Promise<MysqlQueryResult> {
    this.cycle.claim();
    const stop = new AbortController();
    const work = this.run(sql, params, options, stop.signal);
    const timeoutMs = options.timeoutMs ?? 0;
    if (timeoutMs <= 0) return this.cycle.untimed(work);
    // On expiry the signal stops the remaining commands of the query (no EXECUTE after a late
    // PREPARE); the connection stays out of use until the KILL has run (a late KILL would hit
    // the next query). Without a thread id or a canceller, the connection is closed instead.
    return this.cycle.timed(work, timeoutMs, {
      onExpire: (error) => stop.abort(error),
      requestCancel: () => (this.threadId === null ? null : (options.canceller?.cancel(this.threadId) ?? null)),
    });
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

  /** COM_QUIT without waiting for the server, then the socket is ended. */
  close(): void {
    this.cycle.markClosedPolitely();
    this.statements.clear();
    this.channel.resetSequence();
    this.channel.write(Buffer.from([COMMAND.QUIT])).catch(() => undefined);
    this.socket.end();
  }

  /** Immediate, synchronous teardown (resource stop). */
  destroy(): void {
    this.cycle.markClosed();
  }
}

/**
 * The session time_zone matching the driver's reading of TIMESTAMP (ADR 0007, amended by
 * A-14): "+00:00" for utc, the offset itself for an offset; null for local, which keeps the
 * server's time_zone as oxmysql does.
 */
export function sessionTimeZone(timezone: Timezone): string | null {
  if (timezone === "local") return null;
  const zone = timezone === "utc" ? UTC_OFFSET : timezone;
  if (!OFFSET_ZONE.test(zone)) throw new DriverError("CONFIG_INVALID", "timezone must be local, utc or +HH:MM");
  return zone;
}

/** ER_UNKNOWN_TIME_ZONE: the server refuses the offset. */
const UNKNOWN_TIME_ZONE = 1298;
/** Offsets each flavor accepts for time_zone (MySQL 8.0.19 and later; MariaDB 10.4 and later). */
const ACCEPTED_OFFSETS: Readonly<Record<Flavor, string>> = {
  mysql: "-13:59..+14:00",
  mariadb: "-12:59..+13:00",
};

/**
 * The offset the server refused, as a configuration error: CONFIG_INVALID is permanent for the
 * breaker, so the pool stops at once with the reason instead of retrying a SET that cannot
 * succeed (G2 review of A-14).
 */
export function refusedTimeZone(error: DriverError, flavor: Flavor): DriverError {
  return new DriverError(
    "CONFIG_INVALID",
    `the database server refuses the timezone option of the connection string: ${flavor === "mariadb" ? "MariaDB" : "MySQL"} ` +
      `accepts an offset in ${ACCEPTED_OFFSETS[flavor]}; use timezone=local or an accepted offset`,
    {
      dbCode: UNKNOWN_TIME_ZONE,
      retryable: false,
      ...(error.details.sqlState === undefined ? {} : { sqlState: error.details.sqlState }),
    },
  );
}

/**
 * The zone goes in as a literal, not a bound param: the value is checked against a fixed
 * pattern first (sessionTimeZone), and the text protocol keeps it out of the statement cache
 * (ADR 0007, exception to the bound-param rule).
 */
async function setSessionTimeZone(connection: MysqlConnection, zone: string): Promise<void> {
  try {
    await connection.query(`SET time_zone = '${zone}'`);
  } catch (error) {
    if (error instanceof DriverError && error.details.dbCode === UNKNOWN_TIME_ZONE) {
      throw refusedTimeZone(error, connection.flavor);
    }
    throw error;
  }
}

async function setupSessionOrClose(connection: MysqlConnection, params: MysqlConnectParams): Promise<void> {
  try {
    // Over TLS the greeting (flavor included) is unauthenticated; in clear text an on-path
    // attacker controls everything anyway, so only MariaDB's 64-bit ids need the read there.
    if (connection.tls || connection.flavor === "mariadb") await connection.readThreadId();
    const zone = sessionTimeZone(params.results?.timezone ?? "local");
    if (zone !== null) await setSessionTimeZone(connection, zone);
    if (params.setupSql !== undefined) await connection.query(params.setupSql);
  } catch (error) {
    connection.destroy();
    throw error;
  }
}

async function open(params: MysqlConnectParams, track: SocketTracker): Promise<MysqlConnection> {
  const established = await establish(params, track);
  const connection = new MysqlConnection(established, params.commandTimeoutMs ?? params.connectTimeoutMs, params);
  await setupSessionOrClose(connection, params);
  return connection;
}

/**
 * Opens and authenticates a connection, bounded by connectTimeoutMs as a whole. Aborting
 * the signal (resource stop) destroys every socket of the attempt synchronously.
 */
export function connectMysql(params: MysqlConnectParams, signal?: AbortSignal): Promise<MysqlConnection> {
  return attemptConnection((track) => open(params, track), params.connectTimeoutMs, signal);
}
