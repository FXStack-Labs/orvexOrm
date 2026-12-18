// driver/src/query-log.ts
// Query log of the Studio: the latest QUERY_LOG_CAPACITY statements, kept in memory only while
// a Studio session runs (started and stopped by the orvexorm resource through the queryLog
// export), then forgotten. An entry holds the calling resource, the SQL with its placeholders,
// flattened and cut, the duration, the row counts and, for a failure, the stable error code:
// never a param value, never the server's message (ADR 0010). Nothing is written to disk.
// The Studio masks the credential literals of the SQL before showing it, then cuts it again.
// Off by default: record() returns at once, so the call path pays nothing outside a session.

import { DriverError, type ErrorCode } from "./protocol/envelope";

/** Entries kept at once: the oldest goes when a new one comes. */
export const QUERY_LOG_CAPACITY = 500;
/** Characters of SQL kept per entry, whitespace runs collapsed (the Studio shows fewer). */
export const QUERY_LOG_SQL_CHARS = 2048;
/** Characters read from the SQL before collapsing its whitespace: a huge statement costs no more. */
const SQL_SCAN_CHARS = 4 * QUERY_LOG_SQL_CHARS;

export type QueryLogEntry = {
  /** Wall clock (ms since the epoch) when the call ended. */
  readonly at: number;
  readonly resource: string;
  readonly sql: string;
  /**
   * From the call to its answer, pool wait included, to 0.1 ms. In a batch: the query's own
   * time, plus the pool wait on the first; a failed batch shows the whole batch up to it.
   */
  readonly durationMs: number;
  /** Rows the statement returned; null for a failure. */
  readonly rows: number | null;
  /** Rows found by a write, when the database reported some. */
  readonly affectedRows: number | null;
  readonly error: ErrorCode | null;
};

export type QueryLogRecord = {
  readonly resource: string;
  readonly sql: string;
  readonly durationMs: number;
  readonly rows?: number;
  readonly affectedRows?: number;
  readonly error?: ErrorCode;
};

function flatten(sql: string): string {
  return sql.slice(0, SQL_SCAN_CHARS).replace(/\s+/g, " ").trim().slice(0, QUERY_LOG_SQL_CHARS);
}

export class QueryLog {
  /** Fixed array and write index: O(1) per entry (same mutation policy as observe.ts). */
  private slots: QueryLogEntry[] = [];
  private next = 0;
  /** Monotonic time when the log turns itself off; null while off. */
  private endsAt: number | null = null;

  constructor(
    private readonly now: () => number = () => performance.now(),
    private readonly wallClock: () => number = () => Date.now(),
  ) {}

  /** Whether entries are being kept; past its lifetime, the log turns off and forgets them. */
  get active(): boolean {
    if (this.endsAt === null) return false;
    if (this.now() < this.endsAt) return true;
    this.stop();
    return false;
  }

  /** Starts a fresh log that turns itself off after `lifetimeMs`, should nobody stop it. */
  start(lifetimeMs: unknown): void {
    if (typeof lifetimeMs !== "number" || !Number.isSafeInteger(lifetimeMs) || lifetimeMs <= 0) {
      throw new DriverError("PARAMS_INVALID", "the query log lifetime must be a positive integer (ms)");
    }
    this.clear();
    this.endsAt = this.now() + lifetimeMs;
  }

  stop(): void {
    this.clear();
    this.endsAt = null;
  }

  record(entry: QueryLogRecord): void {
    if (!this.active) return;
    const kept: QueryLogEntry = {
      at: this.wallClock(),
      resource: entry.resource,
      sql: flatten(entry.sql),
      durationMs: Math.round(entry.durationMs * 10) / 10,
      rows: entry.error === undefined ? (entry.rows ?? 0) : null,
      affectedRows: entry.affectedRows ?? null,
      error: entry.error ?? null,
    };
    if (this.slots.length < QUERY_LOG_CAPACITY) this.slots.push(kept);
    else this.slots[this.next] = kept;
    this.next = (this.next + 1) % QUERY_LOG_CAPACITY;
  }

  /** The entries, newest first (fresh array); none when the log is off. */
  entries(): QueryLogEntry[] {
    if (!this.active) return [];
    const oldestFirst =
      this.slots.length < QUERY_LOG_CAPACITY
        ? this.slots
        : [...this.slots.slice(this.next), ...this.slots.slice(0, this.next)];
    return [...oldestFirst].reverse();
  }

  private clear(): void {
    this.slots = [];
    this.next = 0;
  }
}
