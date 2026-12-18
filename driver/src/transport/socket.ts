// driver/src/transport/socket.ts
// Opens the TCP or Unix socket and upgrades it to TLS. Every socket gets its error
// listener before connecting; errors become typed DriverErrors that name no host or secret.

import { lookup as dnsLookup } from "node:dns";
import { isIP, Socket } from "node:net";
import { type ConnectionOptions, checkServerIdentity, type TLSSocket, connect as tlsConnect } from "node:tls";
import type { Endpoint } from "../config/fields";
import { type AllLookup, createLoopbackLookup } from "../config/local-host";
import { DriverError } from "../protocol/envelope";

/**
 * TCP keepalive delay (plan §3.5): detects half-open connections that no timeout bounds.
 * libuv then probes every second, 10 times (TCP_KEEPINTVL / TCP_KEEPCNT, Node 22 on Linux
 * and Windows): a mute peer ends in CONNECTION_LOST after about 40 s (measured: 39.6 s).
 */
export const KEEPALIVE_DELAY_MS = 30_000;

export type SocketTracker = <T extends Socket>(socket: T) => T;

export type OpenSocketOptions = {
  readonly endpoint: Endpoint;
  /** Resolve the host through the loopback-only lookup (local host by name, ADR 0003). */
  readonly loopbackOnly: boolean;
  /** Base resolver; dns.lookup by default (tests inject their own). */
  readonly lookup?: AllLookup | undefined;
  readonly track: SocketTracker;
};

/** X509 verification codes of Node's TLS: the certificate was rejected, the server does speak TLS. */
const CERTIFICATE_ERRORS: ReadonlySet<string> = new Set([
  "DEPTH_ZERO_SELF_SIGNED_CERT",
  "SELF_SIGNED_CERT_IN_CHAIN",
  "UNABLE_TO_VERIFY_LEAF_SIGNATURE",
  "UNABLE_TO_GET_ISSUER_CERT",
  "UNABLE_TO_GET_ISSUER_CERT_LOCALLY",
  "CERT_HAS_EXPIRED",
  "CERT_NOT_YET_VALID",
  "CERT_SIGNATURE_FAILURE",
  "CERT_UNTRUSTED",
  "CERT_REJECTED",
  "CERT_REVOKED",
  "CERT_CHAIN_TOO_LONG",
  "INVALID_CA",
  "INVALID_PURPOSE",
  "HOSTNAME_MISMATCH",
  "ERR_TLS_CERT_ALTNAME_INVALID",
  "PATH_LENGTH_EXCEEDED",
  "UNSPECIFIED",
  "UNABLE_TO_DECRYPT_CERT_SIGNATURE",
  "UNABLE_TO_DECODE_ISSUER_PUBLIC_KEY",
  "ERROR_IN_CERT_NOT_BEFORE_FIELD",
  "ERROR_IN_CERT_NOT_AFTER_FIELD",
]);

const NETWORK_LOSS: ReadonlySet<string> = new Set(["ECONNRESET", "EPIPE", "ECONNABORTED"]);

function errorCode(error: unknown): string {
  const code = (error as { code?: unknown } | null)?.code;
  return typeof code === "string" && /^[A-Z0-9_]{1,64}$/.test(code) ? code : "unknown";
}

/** Plain cause of the common connection errors, naming no host, port or path. */
const SOCKET_HINTS: Readonly<Record<string, string>> = {
  ENOTFOUND: "the host name does not resolve; check the host in the connection string",
  EAI_AGAIN: "the DNS lookup of the host failed; check the host and the DNS of this machine",
  ECONNREFUSED: "nothing listens on that port; check that the database runs and that the port is right",
  ETIMEDOUT: "the host does not answer; check the host and that no firewall blocks the port",
  EHOSTUNREACH: "the host cannot be reached from this network; check the host and the network",
  ENETUNREACH: "the host cannot be reached from this network; check the host and the network",
  ENOENT: "no socket file at that path; check socketPath and that the database runs",
};

export function mapSocketError(error: unknown): DriverError {
  if (error instanceof DriverError) return error;
  const code = errorCode(error);
  const hint = Object.hasOwn(SOCKET_HINTS, code) ? `: ${SOCKET_HINTS[code]}` : "";
  return new DriverError("CONNECT_FAILED", `could not reach the database server (${code})${hint}`, {
    retryable: true,
  });
}

/** A socket failure once connected (reset, keepalive timeout): the connection is lost. */
export function mapConnectionLoss(error: unknown): DriverError {
  if (error instanceof DriverError) return error;
  return new DriverError("CONNECTION_LOST", `the connection to the database server was lost (${errorCode(error)})`, {
    retryable: true,
  });
}

export function mapTlsError(error: unknown): DriverError {
  if (error instanceof DriverError) return error;
  const code = errorCode(error);
  if (CERTIFICATE_ERRORS.has(code)) {
    return new DriverError(
      "TLS_CERT_INVALID",
      `the database server certificate was rejected (${code}); for a self-signed certificate use ` +
        "sslmode=verify-ca with sslrootcert=<CA file>",
    );
  }
  if (NETWORK_LOSS.has(code)) return mapSocketError(error);
  return new DriverError("TLS_UNAVAILABLE", `TLS negotiation with the database server failed (${code})`);
}

function ignoreError(): void {
  // Errors are reported by the listener of the current phase; this one only prevents a crash.
}

type Target = { readonly path: string } | { readonly host: string; readonly port: number };

/** Loopback addresses of the local host name, IPv4 first (servers often listen on 127.0.0.1 only). */
function resolveLoopback(host: string, base: AllLookup | undefined): Promise<string[]> {
  const lookup = createLoopbackLookup(base ?? (dnsLookup as unknown as AllLookup));
  return new Promise((resolve, reject) => {
    lookup(host, { all: true }, (error, addresses) => {
      if (error) return reject(error);
      const list = Array.isArray(addresses) ? addresses : [];
      const ordered = [...list].sort((left, right) => left.family - right.family);
      resolve(ordered.map((entry) => entry.address));
    });
  });
}

async function targets(options: OpenSocketOptions): Promise<Target[]> {
  const { endpoint } = options;
  if (endpoint.kind === "socket") return [{ path: endpoint.path }];
  if (!options.loopbackOnly || isIP(endpoint.host) !== 0) return [{ host: endpoint.host, port: endpoint.port }];
  const addresses = await resolveLoopback(endpoint.host, options.lookup);
  return addresses.map((host) => ({ host, port: endpoint.port }));
}

function connectOne(target: Target, track: SocketTracker): Promise<Socket> {
  const socket = track(new Socket());
  socket.on("error", ignoreError);
  // The attempt ended while this target was being resolved: never connect.
  if (socket.destroyed) return Promise.reject(new DriverError("CONNECT_FAILED", "connection attempt abandoned"));
  return new Promise((resolve, reject) => {
    const onError = (error: Error) => reject(mapSocketError(error));
    socket.once("error", onError);
    socket.connect(target, () => {
      socket.off("error", onError);
      socket.setNoDelay(true);
      socket.setKeepAlive(true, KEEPALIVE_DELAY_MS);
      resolve(socket);
    });
  });
}

/** Connects to the first target that accepts; the last error is reported otherwise. */
export async function openSocket(options: OpenSocketOptions): Promise<Socket> {
  const list = await targets(options).catch((error: unknown) => {
    throw mapSocketError(error);
  });
  let lastError: DriverError = mapSocketError(new Error("no address"));
  for (const target of list) {
    try {
      return await connectOne(target, options.track);
    } catch (error) {
      lastError = mapSocketError(error);
    }
  }
  throw lastError;
}

/**
 * Checks the certificate against the host after the handshake. Node already does it, but Bun
 * skips the check on a socket upgraded from an existing one: verify-full must not depend on
 * the runtime. Returns the error to report, or null.
 */
function identityError(secure: TLSSocket, identityHost: string | null): DriverError | null {
  if (identityHost === null) return null;
  const mismatch = checkServerIdentity(identityHost, secure.getPeerCertificate());
  return mismatch === undefined ? null : mapTlsError(mismatch);
}

/** `identityHost`: host name or IP the certificate must name (verify-full), or null. */
export function upgradeToTls(
  socket: Socket,
  options: ConnectionOptions,
  track: SocketTracker,
  identityHost: string | null,
): Promise<TLSSocket> {
  return new Promise((resolve, reject) => {
    const secure = track(tlsConnect({ ...options, socket }));
    secure.on("error", ignoreError);
    const onError = (error: Error) => reject(mapTlsError(error));
    const onClose = () =>
      reject(
        new DriverError("CONNECT_FAILED", "the database server closed the connection during TLS", { retryable: true }),
      );
    secure.once("error", onError);
    secure.once("close", onClose);
    secure.once("secureConnect", () => {
      secure.off("error", onError);
      secure.off("close", onClose);
      const error = identityError(secure, identityHost);
      if (error === null) return resolve(secure);
      secure.destroy();
      reject(error);
    });
  });
}
