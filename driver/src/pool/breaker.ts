// driver/src/pool/breaker.ts
// Circuit breaker of the pool (plan §3.5): after `threshold` consecutive failed connection
// attempts, or at once for a failure that retrying cannot fix (credentials, TLS,
// configuration), requests fail fast until the next attempt is due. The delay doubles with
// each failure, with jitter, up to maxDelayMs; permanent failures wait longDelayMs. A failure
// of those codes marked retryable (it depends on the server state: caching_sha2_password full
// authentication refused while the server cache is empty, A-07) doubles too, but up to
// serverStateDelayMs: each such attempt drops the connection during authentication, which a
// MySQL server with its host cache on may count toward max_connect_errors (G2 review), so it
// retries less often than an unreachable server. One log line per change of state.

import type { Logger } from "../fivem/log";
import { DriverError, type ErrorCode } from "../protocol/envelope";

export type BreakerSettings = {
  readonly threshold: number;
  readonly baseDelayMs: number;
  readonly maxDelayMs: number;
  readonly longDelayMs: number;
  /** Cap of a retryable failure of a permanent code; maxDelayMs when absent. */
  readonly serverStateDelayMs?: number;
  /** Uniform in [0, 1); Math.random by default. */
  readonly random?: () => number;
};

export const DEFAULT_BREAKER_SETTINGS: BreakerSettings = {
  threshold: 3,
  baseDelayMs: 1000,
  maxDelayMs: 30_000,
  longDelayMs: 300_000,
  serverStateDelayMs: 120_000,
};

export type BreakerState = "closed" | "open";

const MS_PER_SECOND = 1000;

/** Retrying cannot fix these: the configuration, the credentials or the TLS setup must change. */
const PERMANENT_CODES: ReadonlySet<ErrorCode> = new Set([
  "CONFIG_MISSING",
  "CONFIG_INVALID",
  "AUTH_FAILED",
  "AUTH_UNSUPPORTED",
  "TLS_REQUIRED",
  "TLS_UNAVAILABLE",
  "TLS_CERT_INVALID",
  "RUNTIME_UNSUPPORTED",
]);

/**
 * A failure retrying cannot fix. A code of the list marked retryable depends on the server
 * state instead (caching_sha2_password full authentication refused while the server cache is
 * empty): it follows the transient backoff (A-07).
 */
export function isPermanentFailure(error: DriverError): boolean {
  return PERMANENT_CODES.has(error.code) && error.details.retryable !== true;
}

function seconds(ms: number): number {
  return Math.max(0, Math.ceil(ms / MS_PER_SECOND));
}

export class Breaker {
  private current: BreakerState = "closed";
  private count = 0;
  private retryAt = 0;
  private last: DriverError | null = null;
  private readonly random: () => number;

  constructor(
    private readonly settings: BreakerSettings,
    private readonly logger: Logger,
  ) {
    this.random = settings.random ?? Math.random;
  }

  get state(): BreakerState {
    return this.current;
  }

  /** Consecutive failed attempts since the last success. */
  get failures(): number {
    return this.count;
  }

  /** The last failure cannot be fixed by retrying. */
  get permanent(): boolean {
    return this.last !== null && isPermanentFailure(this.last);
  }

  get lastError(): DriverError | null {
    return this.last;
  }

  /** Time of the next attempt allowed while open. */
  get nextAttemptAt(): number {
    return this.retryAt;
  }

  /** Records a failed attempt; returns the delay before the next one. */
  recordFailure(error: DriverError, now: number): number {
    this.count += 1;
    this.last = error;
    const delay = this.delayFor(error);
    this.retryAt = now + delay;
    if (this.current === "closed" && (this.count >= this.settings.threshold || isPermanentFailure(error))) {
      this.current = "open";
      this.logger.warn(
        `database connection failed (${error.code}: ${error.message}); next attempt in ${seconds(delay)} s`,
      );
    }
    return delay;
  }

  recordSuccess(): void {
    const wasOpen = this.current === "open";
    this.current = "closed";
    this.count = 0;
    this.last = null;
    this.retryAt = 0;
    if (wasOpen) this.logger.warn("database connection restored");
  }

  /** Open and the next attempt is not due yet. */
  blocked(now: number): boolean {
    return this.current === "open" && now < this.retryAt;
  }

  /**
   * The fail-fast error: the last code and the wait, never a value or the server text. After
   * a permanent failure it keeps that failure's code and explanation (not retryable), so a
   * caller waiting for the database (ORM.ready) stops at once and says what to fix.
   */
  error(now: number): DriverError {
    const wait = `next attempt in ${seconds(this.retryAt - now)} s`;
    if (this.last !== null && isPermanentFailure(this.last)) {
      const { code, message } = this.last;
      return new DriverError(code, `${message} (${wait})`, { retryable: false });
    }
    const lastCode = this.last?.code ?? "CONNECT_FAILED";
    return new DriverError(
      "CONNECT_FAILED",
      `the database is unreachable after ${this.count} failed attempt(s) (last: ${lastCode}); ${wait}`,
      { retryable: true },
    );
  }

  private delayFor(error: DriverError): number {
    const { baseDelayMs, maxDelayMs, longDelayMs } = this.settings;
    if (isPermanentFailure(error)) return longDelayMs;
    const cap = PERMANENT_CODES.has(error.code) ? (this.settings.serverStateDelayMs ?? maxDelayMs) : maxDelayMs;
    const full = Math.min(cap, baseDelayMs * 2 ** (this.count - 1));
    return Math.round(full * (0.5 + this.random() * 0.5));
  }
}
