// driver/src/protocol/envelope.ts
// Bridge envelope: every export resolves to { ok, value } or { ok: false, error } (ADR 0010).

// ─── Error codes ───

export const ERROR_CODES = [
  "CONFIG_MISSING",
  "CONFIG_INVALID",
  "CONNECT_FAILED",
  "CONNECT_TIMEOUT",
  "TLS_REQUIRED",
  "TLS_UNAVAILABLE",
  "TLS_CERT_INVALID",
  "AUTH_FAILED",
  "AUTH_UNSUPPORTED",
  "RUNTIME_UNSUPPORTED",
  "POOL_TIMEOUT",
  "POOL_BUSY",
  "POOL_CLOSED",
  "CONNECTION_LOST",
  "QUERY_TIMEOUT",
  "RESULT_TOO_LARGE",
  "PROTOCOL_ERROR",
  "PARAMS_INVALID",
  "STATEMENT_UNSUPPORTED",
  "SESSION_NOT_FOUND",
  "SESSION_EXPIRED",
  "SESSION_BUSY",
  "SESSION_FOREIGN",
  "TX_ABORTED",
  "COMMIT_UNKNOWN",
  "UNIQUE_VIOLATION",
  "FOREIGN_KEY_VIOLATION",
  "NOT_NULL_VIOLATION",
  "CHECK_VIOLATION",
  "DATA_TOO_LONG",
  "OUT_OF_RANGE",
  "INVALID_VALUE",
  "DEADLOCK",
  "SERIALIZATION_FAILURE",
  "LOCK_TIMEOUT",
  "SYNTAX_ERROR",
  "UNDEFINED_TABLE",
  "UNDEFINED_COLUMN",
  "DUPLICATE_OBJECT",
  "PERMISSION_DENIED",
  "DB_ERROR",
  // Unexpected failure inside the driver (a bug, not a database error); the message is generic.
  "INTERNAL_ERROR",
] as const;

export type ErrorCode = (typeof ERROR_CODES)[number];

const ERROR_CODE_SET: ReadonlySet<string> = new Set(ERROR_CODES);

export function isErrorCode(value: string): value is ErrorCode {
  return ERROR_CODE_SET.has(value);
}

// ─── Envelope ───

export type WireError = {
  code: ErrorCode;
  /** Never contains a value; the raw server text goes to dbMessage. */
  message: string;
  dbMessage?: string;
  retryable: boolean;
  sqlState?: string;
  dbCode?: number;
  constraint?: string;
  index?: number;
};

export type ErrorDetails = Partial<Omit<WireError, "code" | "message">>;

export type Success<T> = { ok: true; value: T };
export type Failure = { ok: false; error: WireError };
export type Envelope<T> = Success<T> | Failure;

export function ok<T>(value: T): Success<T> {
  return { ok: true, value };
}

export function fail(code: ErrorCode, message: string, details: ErrorDetails = {}): Failure {
  return { ok: false, error: { code, message, retryable: false, ...details } };
}

// ─── Typed error thrown inside the driver ───

export class DriverError extends Error {
  readonly code: ErrorCode;
  readonly details: ErrorDetails;

  /**
   * `cause`: the exception an INTERNAL_ERROR replaces, for the console line of the bridge only
   * (fivem/bridge.ts); never in the envelope (Error.cause is not enumerable).
   */
  constructor(code: ErrorCode, message: string, details: ErrorDetails = {}, cause?: unknown) {
    super(message, cause === undefined ? undefined : { cause });
    this.name = "DriverError";
    this.code = code;
    this.details = details;
  }

  toEnvelope(): Failure {
    return fail(this.code, this.message, this.details);
  }
}
