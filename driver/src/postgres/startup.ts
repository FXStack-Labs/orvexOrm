// driver/src/postgres/startup.ts
// Opening sequence (plan §3.3): socket, loopback peer check, optional SSLRequest and TLS
// upgrade, StartupMessage with the session parameters, authentication, then the server
// parameters until ReadyForQuery. Nothing that carries a credential is sent before the peer
// check and the TLS upgrade (ADR 0003). The session must keep standard_conforming_strings
// on, UTF8 and DateStyle ISO (the placeholder lexer and the date decoder depend on them,
// ADR 0009), and the TimeZone it opened with: a server parameter saying otherwise, at
// startup or later (a function body can change them), makes the session unusable.

import type { Socket } from "node:net";
import { join } from "node:path";
import type { Endpoint } from "../config/fields";
import { type AllLookup, assertLoopbackPeer } from "../config/local-host";
import type { Timezone } from "../config/option-values";
import type { IsolationLevel } from "../config/settings";
import type { TlsPolicy } from "../config/tls-policy";
import type { ResultSettings } from "../mysql/connect";
import { DriverError } from "../protocol/envelope";
import { protocolError } from "../transport/packet-reader";
import { openSocket, type SocketTracker } from "../transport/socket";
import { authenticate } from "./auth";
import type { ScramCache } from "./auth/scram-sha-256";
import { PgChannel } from "./channel";
import { readTxStatus, type TxStatus } from "./constants";
import { connectError, parseNotice } from "./errors";
import { DEFAULT_MAX_MESSAGE_BYTES, PgFramer, STARTUP_MAX_MESSAGE_BYTES } from "./framing";
import { startupMessage } from "./messages";
import { MessageReader } from "./reader";
import { negotiateTls } from "./ssl";

/** Server-side limits sent with -c in the startup options (0 disables one). */
export type PgSessionSettings = {
  readonly statementTimeoutMs: number;
  readonly lockTimeoutMs: number;
  readonly idleInTransactionTimeoutMs: number;
  readonly isolationLevel: IsolationLevel;
};

export type PgConnectParams = {
  readonly endpoint: Endpoint;
  readonly user: string;
  /** Read only while building an authentication response. */
  readonly password: () => string;
  readonly database: string | null;
  readonly tls: TlsPolicy;
  /** Content of the sslrootcert file, when the policy names one. */
  readonly ca?: Buffer | undefined;
  readonly connectTimeoutMs: number;
  /** Deadline of one command once connected (ping); connectTimeoutMs by default. */
  readonly commandTimeoutMs?: number | undefined;
  readonly maxMessageBytes?: number | undefined;
  /** Base resolver for the local host name (tests). */
  readonly lookup?: AllLookup | undefined;
  readonly results?: ResultSettings | undefined;
  readonly session?: PgSessionSettings | undefined;
  /** PostgreSQL cleartext password, only over verified TLS (checked again here). */
  readonly allowCleartextPassword?: boolean | undefined;
  readonly scramCache?: ScramCache | undefined;
  /** How long a timed-out query may take to stop after CancelRequest before the socket is destroyed. */
  readonly cancelGraceMs?: number | undefined;
  /** Told when a CancelRequest could not be sent (a reason naming no SQL or value). */
  readonly onCancelFailure?: ((reason: string) => void) | undefined;
};

/** Mutable state the channel hooks update for the whole life of the connection. */
export type SessionState = {
  readonly parameters: Map<string, string>;
  /** Set once a server parameter breaks what the driver relies on. */
  broken: DriverError | null;
  /** WARNING notices received during the current command. */
  warnings: number;
  /** TimeZone as reported when the session opened (null until then). */
  timeZone: string | null;
};

export type PgEstablished = {
  readonly socket: Socket;
  readonly channel: PgChannel;
  readonly state: SessionState;
  readonly tls: boolean;
  readonly authMethod: string;
  readonly serverVersion: string;
  readonly processId: number;
  readonly secretKey: Buffer;
  readonly txStatus: TxStatus;
  /** The address the TCP connection reached (null on a Unix socket): CancelRequest goes there. */
  readonly peer: Endpoint | null;
};

export const MIN_SERVER_MAJOR = 14;
const SOCKET_FILE_PREFIX = ".s.PGSQL.";
const SECRET_KEY_BYTES = 4;
const TIMEZONE_NAME = /^[A-Za-z0-9_+\-/]{1,64}$/;
const ISOLATION_VALUES: Readonly<Record<IsolationLevel, string>> = {
  "READ UNCOMMITTED": "read\\ uncommitted",
  "READ COMMITTED": "read\\ committed",
  "REPEATABLE READ": "repeatable\\ read",
  SERIALIZABLE: "serializable",
};

// ─── Session parameters ───

/** The server time zone matching the driver's reading of dates (ADR 0007). */
export function serverTimeZone(timezone: Timezone): string | null {
  if (timezone === "utc") return "UTC";
  if (timezone === "local") {
    const name = Intl.DateTimeFormat().resolvedOptions().timeZone;
    return typeof name === "string" && TIMEZONE_NAME.test(name) ? name : null;
  }
  // POSIX zones count west of Greenwich as positive: "+02:00" is "<+0200>-02:00".
  const inverted = timezone.startsWith("+") ? "-" : "+";
  return `<${timezone.replace(":", "")}>${inverted}${timezone.slice(1)}`;
}

function sessionOptions(session: PgSessionSettings): string {
  return [
    `-c statement_timeout=${session.statementTimeoutMs}`,
    `-c lock_timeout=${session.lockTimeoutMs}`,
    `-c idle_in_transaction_session_timeout=${session.idleInTransactionTimeoutMs}`,
    `-c default_transaction_isolation=${ISOLATION_VALUES[session.isolationLevel]}`,
  ].join(" ");
}

/** StartupMessage parameters of plan §3.3. */
export function startupParameters(params: PgConnectParams): Array<[string, string]> {
  const list: Array<[string, string]> = [["user", params.user]];
  if (params.database !== null) list.push(["database", params.database]);
  list.push(
    ["client_encoding", "UTF8"],
    ["DateStyle", "ISO"],
    ["application_name", "orvexorm"],
    ["extra_float_digits", "3"],
    ["standard_conforming_strings", "on"],
  );
  const timeZone = serverTimeZone(params.results?.timezone ?? "local");
  if (timeZone !== null) list.push(["TimeZone", timeZone]);
  if (params.session !== undefined) list.push(["options", sessionOptions(params.session)]);
  return list;
}

// ─── Server parameters ───

/** Reported at startup and kept for the whole session: the lexer and the decoder rely on them. */
const REQUIRED_PARAMETERS: ReadonlyMap<
  string,
  { readonly expected: string; readonly accepts: (value: string) => boolean }
> = new Map([
  ["standard_conforming_strings", { expected: "on", accepts: (value: string) => value.toLowerCase() === "on" }],
  ["client_encoding", { expected: "UTF8", accepts: (value: string) => value.toUpperCase() === "UTF8" }],
  // "ISO, MDY" or "ISO, DMY": the field order does not matter to ISO output.
  ["DateStyle", { expected: "ISO", accepts: (value: string) => /^iso\b/i.test(value.trim()) }],
]);

/** Parameters the driver reads; any other ParameterStatus is dropped (a server cannot grow the map). */
const KEPT_PARAMETERS: ReadonlySet<string> = new Set([
  ...REQUIRED_PARAMETERS.keys(),
  "server_version",
  "server_encoding",
  "TimeZone",
  "integer_datetimes",
  "IntervalStyle",
  "application_name",
  "is_superuser",
  "session_authorization",
  "in_hot_standby",
  "default_transaction_read_only",
]);
const MAX_PARAMETER_CHARS = 256;

function unsupportedSetting(name: string, expected: string): DriverError {
  return new DriverError(
    "STATEMENT_UNSUPPORTED",
    `the session parameter ${name} must stay ${expected}: the driver reads placeholders, text and dates with it`,
  );
}

/** The error a server parameter value causes, or null when the driver can live with it. */
export function parameterError(name: string, value: string): DriverError | null {
  const required = REQUIRED_PARAMETERS.get(name);
  if (required === undefined || required.accepts(value)) return null;
  return unsupportedSetting(name, required.expected);
}

/**
 * Records a ParameterStatus. After startup, TimeZone must keep the value the server
 * reported then: dates and timestamps are read in the zone the driver chose (ADR 0007).
 */
export function recordParameter(state: SessionState, name: string, value: string): void {
  state.broken ??= parameterError(name, value);
  if (name === "TimeZone" && state.timeZone !== null && value !== state.timeZone) {
    state.broken ??= unsupportedSetting(name, state.timeZone);
  }
  if (KEPT_PARAMETERS.has(name)) state.parameters.set(name, value.slice(0, MAX_PARAMETER_CHARS));
}

function newSessionState(): SessionState {
  return { parameters: new Map(), broken: null, warnings: 0, timeZone: null };
}

function serverMajor(version: string): number {
  const major = Number.parseInt(version, 10);
  return Number.isNaN(major) ? 0 : major;
}

function checkServer(state: SessionState): string {
  if (state.broken !== null) {
    throw new DriverError(
      "CONNECT_FAILED",
      `the database server refused a required session setting: ${state.broken.message}`,
    );
  }
  for (const name of REQUIRED_PARAMETERS.keys()) {
    if (!state.parameters.has(name)) throw protocolError(`the server did not report ${name}`);
  }
  const version = state.parameters.get("server_version") ?? "";
  if (serverMajor(version) < MIN_SERVER_MAJOR) {
    throw new DriverError("CONNECT_FAILED", `PostgreSQL ${MIN_SERVER_MAJOR} or later is required`);
  }
  return version;
}

// ─── Opening ───

/** libpq convention: a socket path names the directory holding .s.PGSQL.<port>. */
export function socketEndpoint(endpoint: Endpoint): Endpoint {
  if (endpoint.kind !== "socket" || endpoint.path.split("/").at(-1)?.startsWith(SOCKET_FILE_PREFIX)) return endpoint;
  return { ...endpoint, path: join(endpoint.path, `${SOCKET_FILE_PREFIX}${endpoint.port}`) };
}

/** The address a TCP socket reached, read before any TLS layer; null on a Unix socket. */
function reachedPeer(endpoint: Endpoint, socket: Socket): Endpoint | null {
  const { remoteAddress, remotePort } = socket;
  if (endpoint.kind !== "tcp" || remoteAddress === undefined || remotePort === undefined) return null;
  return { kind: "tcp", host: remoteAddress, port: remotePort };
}

type Transport = { readonly socket: Socket; readonly peer: Endpoint | null };

async function openTransport(params: PgConnectParams, track: SocketTracker): Promise<Transport> {
  const endpoint = socketEndpoint(params.endpoint);
  const socket = await openSocket({
    endpoint,
    loopbackOnly: params.tls.peerCheck === "loopback",
    lookup: params.lookup,
    track,
  });
  if (params.tls.peerCheck === "loopback") assertLoopbackPeer(socket.remoteAddress);
  const peer = reachedPeer(endpoint, socket);
  if (params.tls.mode === "none") return { socket, peer };
  return { socket: await negotiateTls(socket, endpoint, params.tls, params.ca, track), peer };
}

type Ready = { processId: number; secretKey: Buffer; txStatus: TxStatus };

/** Protocol 3.0 (the version asked for): a 4-byte key; a longer one would be cut without notice. */
function readBackendKey(reader: MessageReader): { processId: number; secretKey: Buffer } {
  const processId = reader.i32();
  const secretKey = Buffer.from(reader.bytes(SECRET_KEY_BYTES));
  if (!reader.atEnd()) throw protocolError("BackendKeyData with a secret key longer than protocol 3.0 allows");
  return { processId, secretKey };
}

async function readUntilReady(channel: PgChannel): Promise<Ready> {
  let key: { processId: number; secretKey: Buffer } | null = null;
  for (;;) {
    const message = await channel.read();
    const reader = new MessageReader(message.payload);
    if (message.type === "K") key = readBackendKey(reader);
    else if (message.type === "E") throw connectError(parseNotice(message.payload));
    else if (message.type !== "Z") throw protocolError("unexpected message after authentication");
    else return { ...(key ?? { processId: 0, secretKey: Buffer.alloc(0) }), txStatus: readTxStatus(message.payload) };
  }
}

export async function establishPostgres(params: PgConnectParams, track: SocketTracker): Promise<PgEstablished> {
  const { socket, peer } = await openTransport(params, track);
  const state = newSessionState();
  const framer = new PgFramer(STARTUP_MAX_MESSAGE_BYTES);
  const channel = new PgChannel(framer, {
    onParameter(name, value) {
      recordParameter(state, name, value);
    },
    onNotice(notice) {
      if (notice.severity === "WARNING") state.warnings += 1;
    },
  });
  channel.attach(socket);
  await channel.write(startupMessage(startupParameters(params)));
  const authMethod = await authenticate(channel, {
    user: params.user,
    password: params.password,
    cleartextAllowed: params.allowCleartextPassword === true && params.tls.mode !== "none" && params.tls.verified,
    scramCache: params.scramCache,
  });
  const ready = await readUntilReady(channel);
  const serverVersion = checkServer(state);
  state.timeZone = state.parameters.get("TimeZone") ?? null;
  channel.setMaxMessageBytes(params.maxMessageBytes ?? DEFAULT_MAX_MESSAGE_BYTES);
  channel.endCommand();
  return { socket, channel, state, tls: params.tls.mode !== "none", authMethod, serverVersion, peer, ...ready };
}
