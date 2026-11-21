// driver/src/config/local-host.ts
// "Local host" for the TLS policy (ADR 0003): decided from the written host only, never
// from DNS, then confirmed by the address the socket really connected to.

import type { LookupAddress, LookupOptions } from "node:dns";
import { isIPv4, isIPv6 } from "node:net";
import { DriverError } from "../protocol/envelope";

/** The only host spellings treated as local, after normalizeHost. */
const LOCAL_HOSTS: ReadonlySet<string> = new Set(["localhost", "127.0.0.1", "::1"]);

const IPV4_MAPPED_PREFIX = "::ffff:";
const LOOPBACK_V4_FIRST_OCTET = "127";

const NOT_LOOPBACK_MESSAGE =
  "the local host did not connect through the loopback; TLS is required for any other address";

// ─── Normalization ───

function stripBrackets(host: string): string {
  return host.startsWith("[") && host.endsWith("]") ? host.slice(1, -1) : host;
}

/** Canonical IPv6 text (compressed, lower case); a zone id or a non-IPv6 host is kept as is. */
function canonicalIPv6(host: string): string {
  if (!isIPv6(host) || host.includes("%")) return host;
  try {
    return stripBrackets(new URL(`http://[${host}]`).hostname);
  } catch {
    return host;
  }
}

/** Lower case, without brackets, IPv6 literals in canonical form. A trailing dot is kept. */
export function normalizeHost(host: string): string {
  return canonicalIPv6(stripBrackets(host.trim().toLowerCase()));
}

/** True only for localhost, 127.0.0.1 and ::1. `localhost.`, `127.1`, `0.0.0.0`, private IPs and names are remote. */
export function isLocalHost(host: string): boolean {
  return LOCAL_HOSTS.has(normalizeHost(host));
}

// ─── Connected peer ───

function isLoopbackV4(address: string): boolean {
  return isIPv4(address) && address.split(".")[0] === LOOPBACK_V4_FIRST_OCTET;
}

/** Loopback peer address: 127.0.0.0/8, ::1, or 127.0.0.0/8 mapped into IPv6 (dual-stack sockets). */
export function isLoopbackAddress(address: string | undefined): boolean {
  if (address === undefined) return false;
  const normalized = address.toLowerCase();
  if (normalized.startsWith(IPV4_MAPPED_PREFIX)) return isLoopbackV4(normalized.slice(IPV4_MAPPED_PREFIX.length));
  return isLoopbackV4(normalized) || canonicalIPv6(normalized) === "::1";
}

/** Called after connect and before any credential is sent, for every connection without TLS. */
export function assertLoopbackPeer(remoteAddress: string | undefined): void {
  if (!isLoopbackAddress(remoteAddress)) throw new DriverError("TLS_REQUIRED", NOT_LOOPBACK_MESSAGE);
}

// ─── DNS lookup limited to the loopback ───

export type LookupCallback = (
  error: NodeJS.ErrnoException | null,
  address: string | LookupAddress[],
  family?: number,
) => void;

export type AllLookup = (
  hostname: string,
  options: LookupOptions & { all: true },
  callback: (error: NodeJS.ErrnoException | null, addresses: LookupAddress[]) => void,
) => void;

/**
 * Wraps a resolver (dns.lookup) for `localhost`: only loopback answers are kept, so a
 * hosts file or resolver pointing localhost elsewhere cannot receive the credentials.
 * The result has the signature of the `lookup` option of net.connect.
 */
export function createLoopbackLookup(
  base: AllLookup,
): (hostname: string, options: LookupOptions, callback: LookupCallback) => void {
  return (hostname, options, callback) => {
    base(hostname, { ...options, all: true }, (error, addresses) => {
      if (error) return callback(error, []);
      const loopback = addresses.filter((entry) => isLoopbackAddress(entry.address));
      const first = loopback[0];
      if (first === undefined) return callback(new DriverError("TLS_REQUIRED", NOT_LOOPBACK_MESSAGE), []);
      if (options.all) return callback(null, loopback);
      return callback(null, first.address, first.family);
    });
  };
}
