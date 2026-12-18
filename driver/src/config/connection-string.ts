// driver/src/config/connection-string.ts
// Parses the connection string convar (ADR 0004): URL (mysql://, mariadb://, postgres://,
// postgresql://) or the oxmysql key=value form. The scheme picks the dialect.
// The password lives only in a closure: it is not a property, so it cannot be logged,
// serialized or attached to an error by accident.

import { DriverError } from "../protocol/envelope";
import type { ConnectionParts, Dialect, Endpoint, RawOption, Scheme } from "./fields";
import { invalid } from "./fields";
import { parseKeyValue } from "./keyvalue-format";
import { isLocalHost, normalizeHost } from "./local-host";
import { CONTROL_CHARACTER } from "./option-values";
import { looksLikeUrl, parseUrl, QUESTION_MARK_HINT } from "./url-format";

export type { Dialect, Endpoint, RawOption, Scheme } from "./fields";

export type ParsedConnection = {
  readonly dialect: Dialect;
  readonly scheme: Scheme;
  readonly endpoint: Endpoint;
  readonly user: string;
  readonly database: string | null;
  /** Returns the password; never stored as a plain property. */
  readonly password: () => string;
  /** Options keyed by their lower-case name. */
  readonly options: ReadonlyMap<string, RawOption>;
  /** Parse warnings, naming keys only. */
  readonly warnings: readonly string[];
};

const DEFAULT_HOST = "localhost";
const DEFAULT_PORTS: Readonly<Record<Dialect, number>> = { mysql: 3306, postgres: 5432 };
const DIALECTS: Readonly<Record<Scheme, Dialect>> = {
  mysql: "mysql",
  mariadb: "mysql",
  keyvalue: "mysql",
  postgres: "postgres",
  postgresql: "postgres",
};

function toEndpoint(parts: ConnectionParts, dialect: Dialect): Endpoint {
  const port = parts.port ?? DEFAULT_PORTS[dialect];
  if (parts.socketPath !== null) return { kind: "socket", path: parts.socketPath, port };
  return { kind: "tcp", host: normalizeHost(parts.host ?? DEFAULT_HOST), port };
}

const IGNORED_HOST_WARNING =
  "the host is ignored because socketPath is also given; remove one of them to make the target explicit";

const CUT_PASSWORD_WARNING = `an unknown option holds an '@': ${QUESTION_MARK_HINT}`;

/**
 * A remote host, or a host socket path, next to socketPath: socketPath wins, which the admin may
 * not expect. An unknown URL option holding an '@': the password was probably cut at a '?'.
 */
function partsWarnings(parts: ConnectionParts): string[] {
  const warnings: string[] = [];
  const ignoresRemoteHost = parts.socketPath !== null && parts.host !== null && !isLocalHost(parts.host);
  if (ignoresRemoteHost || parts.socketHostIgnored === true) warnings.push(IGNORED_HOST_WARNING);
  if (parts.passwordCutSuspected === true) warnings.push(CUT_PASSWORD_WARNING);
  return warnings;
}

/**
 * The StartupMessage and the handshake end each text at a NUL: a NUL (or, for the names, any
 * control character) would smuggle extra startup parameters or cut the password short.
 */
function checkCredentials(parts: ConnectionParts): void {
  if (CONTROL_CHARACTER.test(parts.user)) throw invalid("user must not contain control characters");
  if (parts.database !== null && CONTROL_CHARACTER.test(parts.database)) {
    throw invalid("database must not contain control characters");
  }
  if (parts.password.includes("\0")) throw invalid("password must not contain a NUL character");
}

function toConnection(parts: ConnectionParts): ParsedConnection {
  checkCredentials(parts);
  const dialect = DIALECTS[parts.scheme];
  const secret = parts.password;
  return {
    dialect,
    scheme: parts.scheme,
    endpoint: toEndpoint(parts, dialect),
    user: parts.user,
    database: parts.database,
    password: () => secret,
    options: parts.options,
    warnings: partsWarnings(parts),
  };
}

export function parseConnectionString(raw: string): ParsedConnection {
  const text = raw.trim();
  if (text === "") throw new DriverError("CONFIG_MISSING", "connection string is empty");
  const base = raw.length - raw.trimStart().length;
  if (looksLikeUrl(text)) return toConnection(parseUrl(text, base));
  if (text.includes("=")) return toConnection(parseKeyValue(text, base));
  throw invalid("expected a URL (mysql://, mariadb://, postgres://) or key=value pairs separated by ';'");
}
