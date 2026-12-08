// driver/src/postgres/errors.ts
// ErrorResponse / NoticeResponse → stable codes (plan §2.4): SQLSTATE first, its class
// next, DB_ERROR otherwise. The server text (it may hold values) only goes to dbMessage;
// the detail field (D), which quotes the offending values, is never kept.

import { DriverError, type ErrorCode } from "../protocol/envelope";

export type PgNotice = {
  /** Non-localized severity (V) when the server sends it, the localized one (S) otherwise. */
  readonly severity: string;
  readonly code: string;
  readonly message: string;
  readonly constraint?: string;
};

type Mapping = { readonly code: ErrorCode; readonly text: string };

const BY_SQLSTATE: ReadonlyMap<string, Mapping> = new Map([
  ["23505", { code: "UNIQUE_VIOLATION", text: "duplicate value" }],
  ["23503", { code: "FOREIGN_KEY_VIOLATION", text: "foreign key violation" }],
  ["23502", { code: "NOT_NULL_VIOLATION", text: "missing value for a NOT NULL column" }],
  ["23514", { code: "CHECK_VIOLATION", text: "check constraint violated" }],
  ["22001", { code: "DATA_TOO_LONG", text: "value too long for its column" }],
  ["22003", { code: "OUT_OF_RANGE", text: "value out of range for its column" }],
  ["40P01", { code: "DEADLOCK", text: "deadlock: the transaction was rolled back" }],
  ["40001", { code: "SERIALIZATION_FAILURE", text: "the row changed since it was read" }],
  ["55P03", { code: "LOCK_TIMEOUT", text: "lock not acquired in time" }],
  ["57014", { code: "QUERY_TIMEOUT", text: "the server canceled the query" }],
  ["42601", { code: "SYNTAX_ERROR", text: "SQL syntax error" }],
  [
    "42P18",
    { code: "SYNTAX_ERROR", text: "the type of a parameter cannot be inferred; give it one with CAST(? AS <type>)" },
  ],
  ["42883", { code: "SYNTAX_ERROR", text: "no function or operator matches the argument types" }],
  ["42804", { code: "SYNTAX_ERROR", text: "datatype mismatch" }],
  ["42725", { code: "SYNTAX_ERROR", text: "ambiguous function" }],
  ["42702", { code: "SYNTAX_ERROR", text: "ambiguous column" }],
  ["42P01", { code: "UNDEFINED_TABLE", text: "unknown table" }],
  ["42703", { code: "UNDEFINED_COLUMN", text: "unknown column" }],
  ["42P07", { code: "DUPLICATE_OBJECT", text: "object already exists" }],
  ["42710", { code: "DUPLICATE_OBJECT", text: "object already exists" }],
  ["42701", { code: "DUPLICATE_OBJECT", text: "object already exists" }],
  ["42P06", { code: "DUPLICATE_OBJECT", text: "object already exists" }],
  ["42P04", { code: "DUPLICATE_OBJECT", text: "object already exists" }],
  ["42723", { code: "DUPLICATE_OBJECT", text: "object already exists" }],
  ["42501", { code: "PERMISSION_DENIED", text: "permission denied" }],
  ["25P02", { code: "TX_ABORTED", text: "the transaction is aborted after an error; only ROLLBACK is accepted" }],
  ["0A000", { code: "STATEMENT_UNSUPPORTED", text: "feature not supported" }],
]);

const BY_CLASS: ReadonlyMap<string, Mapping> = new Map([
  ["22", { code: "INVALID_VALUE", text: "invalid value for its type" }],
  ["08", { code: "CONNECTION_LOST", text: "the connection to the database server was lost" }],
  ["57", { code: "CONNECTION_LOST", text: "the database server ended the connection" }],
]);

const RETRYABLE: ReadonlySet<ErrorCode> = new Set([
  "DEADLOCK",
  "LOCK_TIMEOUT",
  "SERIALIZATION_FAILURE",
  "QUERY_TIMEOUT",
  "CONNECTION_LOST",
]);

/** The connection does not survive these severities. */
const FATAL_SEVERITIES: ReadonlySet<string> = new Set(["FATAL", "PANIC"]);

export function parseNotice(payload: Buffer): PgNotice {
  const fields = new Map<string, string>();
  let offset = 0;
  while (offset < payload.length && payload[offset] !== 0) {
    const key = String.fromCharCode(payload[offset] as number);
    const end = payload.indexOf(0, offset + 1);
    if (end < 0) break;
    fields.set(key, payload.toString("utf8", offset + 1, end));
    offset = end + 1;
  }
  const constraint = fields.get("n");
  return {
    severity: fields.get("V") ?? fields.get("S") ?? "ERROR",
    code: fields.get("C") ?? "XX000",
    message: fields.get("M") ?? "",
    ...(constraint === undefined ? {} : { constraint }),
  };
}

function mappingFor(notice: PgNotice): Mapping {
  const exact = BY_SQLSTATE.get(notice.code);
  if (exact !== undefined) return exact;
  const byClass = BY_CLASS.get(notice.code.slice(0, 2));
  if (byClass !== undefined) return byClass;
  if (FATAL_SEVERITIES.has(notice.severity))
    return { code: "CONNECTION_LOST", text: "the database server ended the connection" };
  return { code: "DB_ERROR", text: "database error" };
}

function build(code: ErrorCode, text: string, notice: PgNotice, retryable: boolean): DriverError {
  const { constraint } = notice;
  const onConstraint = constraint === undefined ? "" : ` on constraint ${constraint}`;
  return new DriverError(code, `${text}${onConstraint} (SQLSTATE ${notice.code})`, {
    sqlState: notice.code,
    dbMessage: notice.message,
    retryable,
    ...(constraint === undefined ? {} : { constraint }),
  });
}

/** Error answering a query (or a FATAL one ending the connection). */
export function serverError(notice: PgNotice): DriverError {
  const mapping = mappingFor(notice);
  return build(mapping.code, mapping.text, notice, RETRYABLE.has(mapping.code));
}

/** FATAL or PANIC: the server closes the session right after this message. */
export function endsSession(notice: PgNotice): boolean {
  return FATAL_SEVERITIES.has(notice.severity);
}

/** The server ended the session: CONNECTION_LOST, keeping its SQLSTATE and text in the details. */
export function sessionEnded(notice: PgNotice): DriverError {
  return new DriverError("CONNECTION_LOST", "the database server ended the session", {
    ...serverError(notice).details,
    retryable: true,
  });
}

const CONNECT_MAPPINGS: ReadonlyMap<string, readonly [ErrorCode, string, boolean]> = new Map([
  ["28P01", ["AUTH_FAILED", "the database server refused the user name or password", false]],
  [
    "28000",
    ["AUTH_FAILED", "the database server refused the login (no matching pg_hba.conf entry or unknown role)", false],
  ],
  ["3D000", ["CONNECT_FAILED", "the database named in the connection string does not exist", false]],
  ["53300", ["CONNECT_FAILED", "the database server has too many connections", true]],
  ["57P03", ["CONNECT_FAILED", "the database server is starting up or shutting down", true]],
]);

/** Error received while the connection opens; the server text stays in dbMessage. */
export function connectError(notice: PgNotice): DriverError {
  const mapping = CONNECT_MAPPINGS.get(notice.code);
  if (mapping === undefined) return build("CONNECT_FAILED", "the database server refused the connection", notice, true);
  const [code, text, retryable] = mapping;
  return build(code, text, notice, retryable);
}
