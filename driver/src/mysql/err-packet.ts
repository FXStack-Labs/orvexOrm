// driver/src/mysql/err-packet.ts
// ERR packet: 0xff, errno, optional '#' + SQL state, message. The message is server text
// (it may hold values or host names): it only ever goes to dbMessage.

import { DriverError, type ErrorCode } from "../protocol/envelope";
import { PacketReader } from "../transport/packet-reader";

export type ServerError = { readonly errno: number; readonly sqlState: string | null; readonly message: string };

const SQL_STATE_MARKER = 0x23; // '#'
const SQL_STATE_BYTES = 5;

export function parseErrPacket(payload: Buffer): ServerError {
  const reader = new PacketReader(payload);
  reader.u8();
  const errno = reader.u16();
  let sqlState: string | null = null;
  if (reader.remaining > SQL_STATE_BYTES && payload[3] === SQL_STATE_MARKER) {
    reader.u8();
    sqlState = reader.bytes(SQL_STATE_BYTES).toString("ascii");
  }
  return { errno, sqlState, message: reader.rest().toString("utf8") };
}

type ConnectMapping = { readonly code: ErrorCode; readonly message: string; readonly retryable?: boolean };

const AUTH_FAILED: ConnectMapping = {
  code: "AUTH_FAILED",
  message: "authentication failed: check the user and password of the connection string",
};

/** Errors the server can answer while a connection opens (greeting or authentication). */
const CONNECT_ERRORS: ReadonlyMap<number, ConnectMapping> = new Map([
  [1045, AUTH_FAILED],
  [1698, AUTH_FAILED],
  [1820, { code: "AUTH_FAILED", message: "the database password of this user has expired" }],
  [1862, { code: "AUTH_FAILED", message: "the database password of this user has expired" }],
  [
    1251,
    { code: "AUTH_UNSUPPORTED", message: "the server asks for an authentication method the driver does not support" },
  ],
  [1044, { code: "PERMISSION_DENIED", message: "the user may not access the database named in the connection string" }],
  [3159, { code: "TLS_REQUIRED", message: "the server requires TLS for this user: enable TLS (sslmode)" }],
  [1040, { code: "CONNECT_FAILED", message: "the database server has too many connections", retryable: true }],
]);

const DEFAULT_CONNECT_ERROR: ConnectMapping = {
  code: "CONNECT_FAILED",
  message: "the database server refused the connection",
};

export function connectError(error: ServerError): DriverError {
  const mapping = CONNECT_ERRORS.get(error.errno) ?? DEFAULT_CONNECT_ERROR;
  return new DriverError(mapping.code, `${mapping.message} (server error ${error.errno})`, {
    dbCode: error.errno,
    dbMessage: error.message,
    retryable: mapping.retryable ?? false,
    ...(error.sqlState === null ? {} : { sqlState: error.sqlState }),
  });
}

/**
 * ERR greeting read in clear text before a TLS upgrade: an on-path attacker can forge it, so
 * neither its text nor its error class is trusted. Only the errno is kept, for diagnostics.
 */
export function untrustedGreetingError(error: ServerError): DriverError {
  return new DriverError(
    "CONNECT_FAILED",
    `the database server refused the connection before TLS was set up (server error ${error.errno})`,
    { dbCode: error.errno, retryable: true },
  );
}
