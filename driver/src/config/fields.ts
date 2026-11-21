// driver/src/config/fields.ts
// Shared pieces of the two connection string formats: types, errors and field checks.
// Every message names a position (1-based) and a key, never a value (ADR 0004).

import { isIPv6 } from "node:net";
import { DriverError } from "../protocol/envelope";
import { describeKey } from "./option-keys";

export type Dialect = "mysql" | "postgres";

export type Scheme = "mysql" | "mariadb" | "postgres" | "postgresql" | "keyvalue";

export type Endpoint =
  | { readonly kind: "tcp"; readonly host: string; readonly port: number }
  | { readonly kind: "socket"; readonly path: string; readonly port: number };

export type RawOption = {
  /** The key as written. */
  readonly key: string;
  readonly value: string;
  /** 1-based position of the key in the connection string. */
  readonly position: number;
};

/** What a format parser extracts; turned into a ParsedConnection by parseConnectionString. */
export type ConnectionParts = {
  readonly scheme: Scheme;
  readonly host: string | null;
  readonly port: number | null;
  readonly socketPath: string | null;
  readonly user: string;
  readonly password: string;
  readonly database: string | null;
  readonly options: ReadonlyMap<string, RawOption>;
};

/** Keeps the option map immutable to callers while a parser fills it. */
export type OptionMap = Map<string, RawOption>;

const MAX_PORT = 65535;
const PORT_PATTERN = /^[0-9]{1,5}$/;
const HOSTNAME_PATTERN = /^[A-Za-z0-9._-]+$/;

// ─── Errors ───

export function invalid(detail: string): DriverError {
  return new DriverError("CONFIG_INVALID", `invalid connection string: ${detail}`);
}

// ─── Field checks ───

export function parsePort(text: string, position: number): number {
  const port = PORT_PATTERN.test(text) ? Number(text) : Number.NaN;
  if (!(port >= 1 && port <= MAX_PORT)) {
    throw invalid(`port at position ${position} must be an integer in 1..${MAX_PORT}`);
  }
  return port;
}

/** Accepts a host name, an IPv4 literal, a bracketed IPv6 literal, or (allowBareIPv6) a bare one. */
export function checkHost(host: string, position: number, allowBareIPv6: boolean): string {
  if (host.includes(",")) throw invalid(`host at position ${position} lists several hosts, which is not supported`);
  if (host.startsWith("[")) {
    const inner = host.endsWith("]") ? host.slice(1, -1) : "";
    if (!isIPv6(inner) || inner.includes("%")) {
      throw invalid(`host at position ${position} is not a valid IPv6 address in brackets`);
    }
    return host;
  }
  if (allowBareIPv6 && isIPv6(host) && !host.includes("%")) return host;
  if (!HOSTNAME_PATTERN.test(host)) throw invalid(`host at position ${position} has invalid characters`);
  return host;
}

export function checkSocketPath(path: string, keyName: string, position: number): string {
  if (!path.startsWith("/")) {
    throw invalid(`key "${keyName}" at position ${position} must be an absolute path to a local socket`);
  }
  return path;
}

export function requireUser(user: string, hint: string): string {
  if (user.length === 0) throw invalid(`user is missing (${hint})`);
  return user;
}

export function decodePercent(text: string, field: string, position: number): string {
  try {
    return decodeURIComponent(text);
  } catch {
    throw invalid(`${field} at position ${position} has invalid percent-encoding`);
  }
}

export function addOption(options: OptionMap, option: RawOption): void {
  const lowerKey = option.key.toLowerCase();
  if (options.has(lowerKey)) {
    throw invalid(`duplicate ${describeKey(option.key)} at position ${option.position}`);
  }
  options.set(lowerKey, option);
}
