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
  /** Key=value only: host=/path was given next to socketPath, which wins. */
  readonly socketHostIgnored?: boolean;
  /** URL only: an unknown option holds an '@', as when an unencoded '?' cut the password. */
  readonly passwordCutSuspected?: boolean;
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

/** The only UNC-looking socket path that names the local machine (a Windows named pipe). */
const LOCAL_PIPE_PREFIX = "//./pipe/";

/** Decoding rounds tried on a pipe name; a name still changing after them is refused. */
const MAX_PIPE_NAME_DECODES = 4;

/** Win32 drops trailing dots and spaces, so a name made only of them walks out of \\.\pipe\. */
const DOTS_AND_SPACES_ONLY = /^[. ]*$/;

/** The name decoded until stable, or null when it is malformed or keeps changing. */
function decodePipeName(name: string): string | null {
  let current = name;
  for (let round = 0; round < MAX_PIPE_NAME_DECODES; round += 1) {
    let decoded: string;
    try {
      decoded = decodeURIComponent(current);
    } catch {
      return null;
    }
    if (decoded === current) return current;
    current = decoded;
  }
  return null;
}

/**
 * Win32 normalises \\.\pipe\..\UNC\host\x into a remote SMB pipe, so after //./pipe/
 * exactly one name segment is allowed: no separator (even percent-encoded), not "." or "..".
 */
function isSinglePipeName(name: string): boolean {
  const decoded = decodePipeName(name);
  if (decoded === null) return false;
  return !DOTS_AND_SPACES_ONLY.test(decoded) && !/[/\\]/.test(decoded);
}

/**
 * A socket endpoint skips TLS (ADR 0003: local only). On Windows a path starting with two
 * separators is a UNC path, so //host/pipe/x reaches a remote named pipe over SMB: only
 * //./pipe/name (this machine, one name segment) is accepted, and backslashes are refused.
 */
export function checkSocketPath(path: string, keyName: string, position: number): string {
  if (!path.startsWith("/") || path.includes("\\")) {
    throw invalid(`key "${keyName}" at position ${position} must be an absolute path to a local socket`);
  }
  if (!path.startsWith("//")) return path;
  if (!path.startsWith(LOCAL_PIPE_PREFIX)) {
    throw invalid(
      `key "${keyName}" at position ${position} names a remote machine (a UNC path): ` +
        `a socket must be local, use ${LOCAL_PIPE_PREFIX}<name> for a named pipe on this machine`,
    );
  }
  if (!isSinglePipeName(path.slice(LOCAL_PIPE_PREFIX.length))) {
    throw invalid(
      `key "${keyName}" at position ${position} must name a single local named pipe: ` +
        `${LOCAL_PIPE_PREFIX}<name>, with no "/", "\\", "." or ".." in the name, even percent-encoded`,
    );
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
