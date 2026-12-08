// driver/src/config/load.ts
// Reads the whole driver configuration once, at resource start (ADR 0004). Never throws:
// a configuration error is kept and answered to every call that needs the database.

import type { Logger } from "../fivem/log";
import { DriverError } from "../protocol/envelope";
import { type ParsedConnection, parseConnectionString } from "./connection-string";
import { type DriverOptions, type OptionsResult, resolveOptions } from "./options";
import { type DriverSettings, type ReadConvar, readSettings } from "./settings";
import { resolveTlsPolicy, type TlsPolicy, type TlsPolicyInput, type TlsPolicyResult } from "./tls-policy";

export const CONNECTION_CONVARS = ["orvex_connection_string", "mysql_connection_string"] as const;

export type ConnectionConvar = (typeof CONNECTION_CONVARS)[number];

/** The connection without its raw options: once resolved, their text is not kept. */
export type ConnectionTarget = Omit<ParsedConnection, "options" | "warnings">;

export type DriverConfig = {
  /** The convar the connection string was read from. */
  readonly source: ConnectionConvar;
  readonly connection: ConnectionTarget;
  readonly tls: TlsPolicy;
  readonly options: DriverOptions;
  readonly settings: DriverSettings;
};

export type ConfigResult =
  | { readonly ok: true; readonly config: DriverConfig; readonly warnings: readonly string[] }
  | { readonly ok: false; readonly error: DriverError; readonly warnings: readonly string[] };

const UNEXPECTED_MESSAGE = "unexpected error while reading the configuration";

// ─── Helpers ───

function findConnectionString(readConvar: ReadConvar): { source: ConnectionConvar; raw: string } {
  for (const source of CONNECTION_CONVARS) {
    const raw = readConvar(source);
    if (raw.trim() !== "") return { source, raw };
  }
  throw new DriverError(
    "CONFIG_MISSING",
    `no connection string: set orvex_connection_string (or mysql_connection_string) with "set" in server.cfg`,
  );
}

/** Prefixes config errors with the convar name; other codes (TLS_REQUIRED) keep their message. */
function inConvar(source: ConnectionConvar, error: unknown): unknown {
  if (!(error instanceof DriverError) || !error.code.startsWith("CONFIG_")) return error;
  return new DriverError(error.code, `${source}: ${error.message}`, error.details);
}

function parseSource(source: ConnectionConvar, raw: string): ParsedConnection {
  try {
    return parseConnectionString(raw);
  } catch (error) {
    throw inConvar(source, error);
  }
}

const CLEARTEXT_REFUSED =
  "option allowCleartextPassword needs verified TLS (sslmode=verify-full, or verify-ca with sslrootcert): " +
  "without it the password would reach whoever answers the connection";

/** Plan §3.3 and ADR 0003: a cleartext password is only ever sent over verified TLS. */
function checkCleartext(source: ConnectionConvar, options: DriverOptions, tls: TlsPolicy): void {
  if (options.allowCleartextPassword && !tls.verified) {
    throw new DriverError("CONFIG_INVALID", `${source}: ${CLEARTEXT_REFUSED}`);
  }
}

/** `warnings` is filled as each step succeeds, so a later error keeps the earlier ones. */
function build(readConvar: ReadConvar, warnings: string[]): DriverConfig {
  const { source, raw } = findConnectionString(readConvar);
  const { options: rawOptions, warnings: parseWarnings, ...connection } = parseSource(source, raw);
  warnings.push(...parseWarnings);
  const resolved = resolveOptionsIn(source, rawOptions);
  warnings.push(...resolved.warnings);
  const tls = resolveTlsIn(source, {
    endpoint: connection.endpoint,
    sslmode: resolved.options.sslmode,
    rootCert: resolved.options.rootCert,
  });
  warnings.push(...tls.warnings);
  checkCleartext(source, resolved.options, tls.policy);
  const settings = readSettings(readConvar);
  warnings.push(...settings.warnings);
  return { source, connection, tls: tls.policy, options: resolved.options, settings: settings.settings };
}

function resolveTlsIn(source: ConnectionConvar, input: TlsPolicyInput): TlsPolicyResult {
  try {
    return resolveTlsPolicy(input);
  } catch (error) {
    throw inConvar(source, error);
  }
}

function resolveOptionsIn(source: ConnectionConvar, rawOptions: ParsedConnection["options"]): OptionsResult {
  try {
    return resolveOptions(rawOptions);
  } catch (error) {
    throw inConvar(source, error);
  }
}

// ─── Public API ───

export function loadDriverConfig(readConvar: ReadConvar): ConfigResult {
  const warnings: string[] = [];
  try {
    return { ok: true, config: build(readConvar, warnings), warnings };
  } catch (error) {
    const typed =
      error instanceof DriverError ? error : new DriverError("INTERNAL_ERROR", UNEXPECTED_MESSAGE, {}, error);
    return { ok: false, error: typed, warnings };
  }
}

/** Logs every warning, then the error with its code: one line each, once, at start. */
export function reportConfig(result: ConfigResult, logger: Logger): void {
  for (const warning of result.warnings) logger.warn(warning);
  if (!result.ok) logger.error(`${result.error.code}: ${result.error.message}`);
}

/** The configuration, or its error thrown again: for every export that needs the database. */
export function requireConfig(result: ConfigResult): DriverConfig {
  if (!result.ok) throw result.error;
  return result.config;
}
