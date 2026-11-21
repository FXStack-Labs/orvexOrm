// driver/src/config/option-keys.ts
// Option names of the connection string. Error messages name a key only when it is one
// of these: anything else could be a misplaced secret (a password split on ';' or '&').

/** Option field of DriverOptions → accepted spellings (compared in lower case). */
export const OPTION_ALIASES = {
  poolSize: ["poolsize", "connectionlimit"],
  connectTimeoutMs: ["connecttimeout", "connect_timeout"],
  acquireTimeoutMs: ["acquiretimeout"],
  maxWaiting: ["maxwaiting"],
  maxRows: ["maxrows"],
  maxResultBytes: ["maxresultbytes"],
  timezone: ["timezone"],
  allowCleartextPassword: ["allowcleartextpassword"],
  sslmode: ["sslmode", "ssl-mode", "ssl_mode", "ssl"],
  rootCert: ["sslrootcert"],
} as const;

export type OptionField = keyof typeof OPTION_ALIASES;

/** mysql2 / oxmysql options that have no effect in OrvexORM 2.0: ignored with a warning. */
export const IGNORED_KEYS: ReadonlySet<string> = new Set([
  "multiplestatements",
  "charset",
  "namedplaceholders",
  "supportbignumbers",
  "bignumberstrings",
  "datestrings",
  "flags",
  "debug",
  "trace",
  "compress",
  "localinfile",
  "insecureauth",
  "typecast",
  "waitforconnections",
  "queuelimit",
  "idletimeout",
  "maxidle",
  "enablekeepalive",
  "keepaliveinitialdelay",
  "application_name",
]);

export type ConnectionField = "host" | "port" | "user" | "password" | "database" | "socketPath";

/**
 * Key=value spellings of the connection fields, in lower case with inner spaces collapsed
 * (the aliases oxmysql accepts, plus a few ADO.NET ones).
 */
export const CONNECTION_FIELD_ALIASES: ReadonlyMap<string, ConnectionField> = new Map([
  ["host", "host"],
  ["hostname", "host"],
  ["ip", "host"],
  ["server", "host"],
  ["data source", "host"],
  ["datasource", "host"],
  ["addr", "host"],
  ["address", "host"],
  ["port", "port"],
  ["user", "user"],
  ["userid", "user"],
  ["user id", "user"],
  ["uid", "user"],
  ["username", "user"],
  ["user name", "user"],
  ["password", "password"],
  ["pwd", "password"],
  ["pass", "password"],
  ["database", "database"],
  ["db", "database"],
  ["dbname", "database"],
  ["initial catalog", "database"],
  ["socketpath", "socketPath"],
  ["socket", "socketPath"],
]);

/** Keys that select the endpoint or the credentials, never options. */
export const CONNECTION_KEYS: ReadonlySet<string> = new Set(CONNECTION_FIELD_ALIASES.keys());

const OPTION_KEYS: ReadonlySet<string> = new Set(Object.values(OPTION_ALIASES).flat());

export function isOptionKey(lowerKey: string): boolean {
  return OPTION_KEYS.has(lowerKey);
}

export function isKnownKey(lowerKey: string): boolean {
  return OPTION_KEYS.has(lowerKey) || IGNORED_KEYS.has(lowerKey) || CONNECTION_KEYS.has(lowerKey);
}

/** `key "poolSize"` for a known key, plain `key` otherwise, so an unknown text is never echoed. */
export function describeKey(key: string): string {
  return isKnownKey(key.toLowerCase().replace(/\s+/g, " ")) ? `key "${key}"` : "key";
}
