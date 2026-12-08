// driver/src/config/tls-policy.ts
// TLS policy (ADR 0003): none by default for a local host, required for any other host,
// never a fallback to clear text. Certificates are verified by default (verify-full);
// sslmode=require is the explicit opt-out.

import { isIP } from "node:net";
import { join } from "node:path";
import type { ConnectionOptions } from "node:tls";
import { DriverError } from "../protocol/envelope";
import { type Endpoint, invalid } from "./fields";
import { isLocalHost } from "./local-host";

export type SslMode = "disable" | "allow" | "prefer" | "require" | "verify-ca" | "verify-full";

export type EncryptedMode = "require" | "verify-ca" | "verify-full";

/**
 * CA used to verify the server: "system" = the public authorities Node knows (its bundled
 * Mozilla list, plus NODE_EXTRA_CA_CERTS), not the operating system's store; or a file
 * relative to the resource.
 */
export type RootCert = { readonly kind: "system" } | { readonly kind: "file"; readonly path: string };

/**
 * Peer check the transport must run before sending any credential (ADR 0003):
 * "loopback" = loopback-only lookup, then socket.remoteAddress must be a loopback address.
 */
export type PeerCheck = "loopback" | "unix-socket" | "none";

export type ClearPolicy = {
  readonly mode: "none";
  readonly local: true;
  readonly verified: false;
  readonly peerCheck: "loopback" | "unix-socket";
};

export type EncryptedPolicy = {
  readonly mode: EncryptedMode;
  readonly local: boolean;
  /** True when the certificate chain is verified (verify-ca, verify-full): "TLS vérifié". */
  readonly verified: boolean;
  readonly peerCheck: "loopback" | "none";
  readonly rootCert: RootCert | null;
};

export type TlsPolicy = ClearPolicy | EncryptedPolicy;

export type TlsPolicyInput = {
  readonly endpoint: Endpoint;
  readonly sslmode: SslMode | undefined;
  readonly rootCert: RootCert | null;
};

export type TlsPolicyResult = { readonly policy: TlsPolicy; readonly warnings: readonly string[] };

const MIN_TLS_VERSION = "TLSv1.2";
const CLEAR_MODES: ReadonlySet<SslMode> = new Set(["disable", "allow", "prefer"]);
const LOOPBACK_CLEAR: ClearPolicy = { mode: "none", local: true, verified: false, peerCheck: "loopback" };
const SOCKET_CLEAR: ClearPolicy = { mode: "none", local: true, verified: false, peerCheck: "unix-socket" };

const NO_VERIFY_WARNING =
  "sslmode=require encrypts without verifying the server certificate: a server in the middle could also " +
  "downgrade authentication (md5, or none on PostgreSQL); prefer sslmode=verify-ca with sslrootcert";
const SOCKET_WARNING = "TLS settings are ignored on a local socket, which is never encrypted";
const UNUSED_ROOT_CERT_WARNING =
  "sslrootcert is ignored because the connection is not encrypted; add sslmode=verify-ca or verify-full to use it";

function clearTextRefused(sslmode: SslMode): DriverError {
  return new DriverError(
    "TLS_REQUIRED",
    `TLS is required for a remote database host, but sslmode=${sslmode} allows clear text; ` +
      "enable TLS on the server, or use sslmode=verify-ca with sslrootcert for a self-signed certificate",
  );
}

/** libpq rule: require with a root certificate file verifies the chain (verify-ca). */
function encryptedMode(sslmode: SslMode | undefined, rootCert: RootCert | null): EncryptedMode {
  if (sslmode === undefined || CLEAR_MODES.has(sslmode)) return "verify-full";
  if (sslmode === "require" && rootCert?.kind === "file") return "verify-ca";
  return sslmode as EncryptedMode;
}

/**
 * libpq rules: verify-ca needs a root certificate file (the public store would accept any
 * publicly trusted certificate without a host name check), and sslrootcert=system is only
 * allowed with verify-full.
 */
function checkRootCert(mode: EncryptedMode, rootCert: RootCert | null): void {
  if (mode === "verify-ca" && rootCert?.kind !== "file") {
    throw invalid("sslmode=verify-ca needs sslrootcert=<a CA file relative to the orvexorm resource>");
  }
  if (rootCert?.kind === "system" && mode !== "verify-full") {
    throw invalid("sslrootcert=system is only allowed with sslmode=verify-full");
  }
}

function encrypted(local: boolean, input: TlsPolicyInput): TlsPolicyResult {
  const mode = encryptedMode(input.sslmode, input.rootCert);
  checkRootCert(mode, input.rootCert);
  const policy: EncryptedPolicy = {
    mode,
    local,
    verified: mode !== "require",
    peerCheck: local ? "loopback" : "none",
    rootCert: input.rootCert,
  };
  return { policy, warnings: mode === "require" ? [NO_VERIFY_WARNING] : [] };
}

function clear(policy: ClearPolicy, input: TlsPolicyInput, asksTls: boolean): TlsPolicyResult {
  if (policy.peerCheck === "unix-socket" && asksTls) return { policy, warnings: [SOCKET_WARNING] };
  return { policy, warnings: input.rootCert === null ? [] : [UNUSED_ROOT_CERT_WARNING] };
}

export function resolveTlsPolicy(input: TlsPolicyInput): TlsPolicyResult {
  const { endpoint, sslmode } = input;
  const asksTls = sslmode !== undefined && !CLEAR_MODES.has(sslmode);
  if (endpoint.kind === "socket") return clear(SOCKET_CLEAR, input, asksTls);
  if (isLocalHost(endpoint.host)) return asksTls ? encrypted(true, input) : clear(LOOPBACK_CLEAR, input, false);
  if (sslmode !== undefined && CLEAR_MODES.has(sslmode)) throw clearTextRefused(sslmode);
  return encrypted(false, input);
}

// ─── Node TLS options (used by the transport in J2) ───

function skipHostnameCheck(): undefined {
  return undefined;
}

function missingCa(): DriverError {
  return new DriverError("INTERNAL_ERROR", "the root certificate content is missing for a verifying TLS policy");
}

/** `ca` is the content of the sslrootcert file; it is required whenever the policy names one. */
export function tlsConnectOptions(policy: EncryptedPolicy, host: string, ca?: Buffer): ConnectionOptions {
  if (policy.rootCert?.kind === "file" && ca === undefined) throw missingCa();
  if (policy.mode === "verify-ca" && ca === undefined) throw missingCa();
  // host is always set: on an upgraded socket, Node checks the certificate against it.
  const options: ConnectionOptions = {
    host,
    minVersion: MIN_TLS_VERSION,
    rejectUnauthorized: policy.mode !== "require",
  };
  if (isIP(host) === 0) options.servername = host;
  if (ca !== undefined) options.ca = ca;
  if (policy.mode === "verify-ca") options.checkServerIdentity = skipHostnameCheck;
  return options;
}

/** Absolute path of the root certificate file, or null for the system store. */
export function rootCertFile(resourceDir: string, rootCert: RootCert): string | null {
  return rootCert.kind === "file" ? join(resourceDir, rootCert.path) : null;
}
