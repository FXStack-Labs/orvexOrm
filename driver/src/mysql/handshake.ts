// driver/src/mysql/handshake.ts
// Initial handshake: the server greeting (HandshakeV10), the client capability mask,
// SSLRequest and HandshakeResponse41. No connection attributes are sent.

import { DriverError } from "../protocol/envelope";
import { PacketReader, protocolError } from "../transport/packet-reader";
import { PacketWriter } from "../transport/packet-writer";
import {
  CAPABILITIES as C,
  CHARSET_UTF8MB4,
  CLIENT_MAX_PACKET_SIZE,
  HANDSHAKE_FILLER_BYTES,
  MARIADB_VERSION_PREFIX,
  NONCE_BYTES,
  PACKET,
  PROTOCOL_VERSION,
} from "./constants";
import { connectError, parseErrPacket, untrustedGreetingError } from "./err-packet";

export type Flavor = "mysql" | "mariadb";

export type ServerGreeting = {
  readonly serverVersion: string;
  readonly flavor: Flavor;
  readonly connectionId: number;
  readonly capabilities: number;
  /** 20-byte scramble used by the auth plugins, without its trailing NUL. */
  readonly nonce: Buffer;
  readonly authPlugin: string;
};

const NONCE_PART1_BYTES = 8;
const MIN_NONCE_PART2_BYTES = 13;
const RESERVED_BYTES = 10;
const DEFAULT_AUTH_PLUGIN = "mysql_native_password";

/** The server must offer these; the client always announces them (plan §3.2). */
const REQUIRED_SERVER = C.PROTOCOL_41 | C.SECURE_CONNECTION | C.PLUGIN_AUTH | C.DEPRECATE_EOF;
const ALWAYS = REQUIRED_SERVER | C.PLUGIN_AUTH_LENENC_DATA | C.TRANSACTIONS | C.FOUND_ROWS;

// ─── Greeting ───

function stripTrailingNul(bytes: Buffer): Buffer {
  return bytes.length > 0 && bytes[bytes.length - 1] === 0 ? bytes.subarray(0, -1) : bytes;
}

function versionAndFlavor(raw: string): { serverVersion: string; flavor: Flavor } {
  const flavor: Flavor = raw.includes("MariaDB") ? "mariadb" : "mysql";
  const prefixed = flavor === "mariadb" && raw.startsWith(MARIADB_VERSION_PREFIX);
  return { serverVersion: prefixed ? raw.slice(MARIADB_VERSION_PREFIX.length) : raw, flavor };
}

export type GreetingOptions = {
  /**
   * The connection will be upgraded to TLS: the greeting was read in clear text from a peer
   * not yet authenticated, so the text of an ERR greeting is not trusted (an on-path attacker
   * could inject it).
   */
  readonly encrypted: boolean;
};

function greetingError(payload: Buffer, options: GreetingOptions): DriverError {
  const error = parseErrPacket(payload);
  return options.encrypted ? untrustedGreetingError(error) : connectError(error);
}

export function parseGreeting(payload: Buffer, options: GreetingOptions = { encrypted: false }): ServerGreeting {
  if (payload[0] === PACKET.ERR) throw greetingError(payload, options);
  const reader = new PacketReader(payload);
  if (reader.u8() !== PROTOCOL_VERSION) throw protocolError("unsupported handshake protocol version");
  const { serverVersion, flavor } = versionAndFlavor(reader.nulString());
  const connectionId = reader.u32();
  const part1 = reader.bytes(NONCE_PART1_BYTES);
  reader.skip(1);
  const capsLow = reader.u16();
  reader.skip(1 + 2);
  const capabilities = (capsLow | (reader.u16() << 16)) >>> 0;
  const nonceLength = reader.u8();
  reader.skip(RESERVED_BYTES);
  const part2 = reader.bytes(Math.max(MIN_NONCE_PART2_BYTES, nonceLength - NONCE_PART1_BYTES));
  const plugin = reader.atEnd() ? DEFAULT_AUTH_PLUGIN : reader.nulBytesOrRest().toString("utf8");
  const nonce = Buffer.concat([part1, stripTrailingNul(part2)]);
  if (nonce.length !== NONCE_BYTES) throw protocolError("the server scramble is not 20 bytes long");
  return { serverVersion, flavor, connectionId, capabilities, nonce, authPlugin: plugin };
}

// ─── Minimum server versions ───

/** MySQL 5.7 does not know utf8mb4_0900_ai_ci (255) and silently falls back to latin1. */
const MINIMUM_VERSION: Readonly<Record<Flavor, readonly [number, number]>> = { mysql: [8, 0], mariadb: [10, 4] };

const UNSUPPORTED_SERVER = "this database server version is not supported: OrvexORM needs MySQL 8.0 or MariaDB 10.4";

function majorMinor(serverVersion: string): readonly [number, number] | null {
  const match = /^(\d{1,4})\.(\d{1,4})\./.exec(serverVersion);
  return match ? [Number(match[1]), Number(match[2])] : null;
}

/** Refuses old servers right after the greeting, before any credential is sent. */
export function assertSupportedServer(greeting: Pick<ServerGreeting, "serverVersion" | "flavor">): void {
  const version = majorMinor(greeting.serverVersion);
  const [minMajor, minMinor] = MINIMUM_VERSION[greeting.flavor];
  const supported = version !== null && (version[0] > minMajor || (version[0] === minMajor && version[1] >= minMinor));
  if (!supported) {
    throw new DriverError("CONNECT_FAILED", `${UNSUPPORTED_SERVER} or later`, { retryable: false });
  }
}

// ─── Client capabilities ───

export type CapabilityNeeds = { readonly tls: boolean; readonly database: boolean };

export function clientCapabilities(serverCaps: number, needs: CapabilityNeeds): number {
  if ((serverCaps & REQUIRED_SERVER) !== REQUIRED_SERVER) {
    throw protocolError("the server lacks a required capability (MySQL 8.0 or MariaDB 10.4 or later is needed)");
  }
  let caps = ALWAYS;
  if (needs.database) caps |= C.CONNECT_WITH_DB;
  if (needs.tls) caps |= C.SSL;
  return caps >>> 0;
}

export function charsetFor(flavor: Flavor): number {
  return CHARSET_UTF8MB4[flavor];
}

// ─── Client packets ───

function fixedHead(capabilities: number, charset: number): PacketWriter {
  return new PacketWriter().u32(capabilities).u32(CLIENT_MAX_PACKET_SIZE).u8(charset).zeros(HANDSHAKE_FILLER_BYTES);
}

export function buildSslRequest(capabilities: number, charset: number): Buffer {
  return fixedHead(capabilities, charset).toBuffer();
}

export type HandshakeResponse = {
  readonly capabilities: number;
  readonly charset: number;
  readonly user: string;
  readonly authResponse: Buffer;
  readonly database: string | null;
  readonly authPlugin: string;
};

export function buildHandshakeResponse(response: HandshakeResponse): Buffer {
  const writer = fixedHead(response.capabilities, response.charset)
    .nulString(response.user)
    .lenencBytes(response.authResponse);
  if (response.capabilities & C.CONNECT_WITH_DB) writer.nulString(response.database ?? "");
  return writer.nulString(response.authPlugin).toBuffer();
}
