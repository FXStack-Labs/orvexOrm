// driver/src/observe.ts
// Counters behind the stats export: calls, failures by code, calls by resource, and the
// time the calls took per kind (pool wait included). Never any SQL text, param or server message.

import { DriverError, type ErrorCode } from "./protocol/envelope";

export type Counters = {
  readonly queries: number;
  readonly batches: number;
  readonly pings: number;
  /** Interactive sessions opened (begin). */
  readonly sessions: number;
  readonly failures: number;
};

/** Calls of one kind, failed or not, each from its start to its answer (pool wait included). */
export type Latency = {
  readonly count: number;
  readonly totalMs: number;
  /** Slowest call since the driver started (never reset). */
  readonly maxMs: number;
};

export type CallKind = "queries" | "batches" | "pings" | "sessions";

/**
 * Latency per call kind: `queries` (statements, interactive sessions included), `batches`,
 * `pings`, `sessions` (begin, which waits for a lease). Commit and rollback are not timed.
 */
export type LatencyByKind = Readonly<Record<CallKind, Latency>>;

const NO_CALL: Latency = { count: 0, totalMs: 0, maxMs: 0 };

export class Observer {
  private counts = { queries: 0, batches: 0, pings: 0, sessions: 0, failures: 0 };
  private readonly errors = new Map<ErrorCode, number>();
  private readonly resources = new Map<string, number>();
  private timing: LatencyByKind = { queries: NO_CALL, batches: NO_CALL, pings: NO_CALL, sessions: NO_CALL };

  constructor(private readonly now: () => number = () => performance.now()) {}

  /** Counts one call (kind null: commit, rollback) and, when it fails, its error code. */
  async track<T>(kind: CallKind | null, owner: string | null, run: () => Promise<T>): Promise<T> {
    if (kind !== null) this.counts = { ...this.counts, [kind]: this.counts[kind] + 1 };
    if (owner !== null) this.resources.set(owner, (this.resources.get(owner) ?? 0) + 1);
    const startedAt = this.now();
    try {
      return await run();
    } catch (error) {
      const code: ErrorCode = error instanceof DriverError ? error.code : "INTERNAL_ERROR";
      this.counts = { ...this.counts, failures: this.counts.failures + 1 };
      this.errors.set(code, (this.errors.get(code) ?? 0) + 1);
      throw error;
    } finally {
      if (kind !== null) this.recordTiming(kind, this.now() - startedAt);
    }
  }

  private recordTiming(kind: CallKind, elapsedMs: number): void {
    const { count, totalMs, maxMs } = this.timing[kind];
    const updated = { count: count + 1, totalMs: totalMs + elapsedMs, maxMs: Math.max(maxMs, elapsedMs) };
    this.timing = { ...this.timing, [kind]: updated };
  }

  latency(): LatencyByKind {
    const rounded = (entry: Latency): Latency => ({
      count: entry.count,
      totalMs: Math.round(entry.totalMs),
      maxMs: Math.round(entry.maxMs),
    });
    const { queries, batches, pings, sessions } = this.timing;
    return { queries: rounded(queries), batches: rounded(batches), pings: rounded(pings), sessions: rounded(sessions) };
  }

  counters(): Counters {
    return { ...this.counts };
  }

  errorsByCode(): Record<string, number> {
    return Object.fromEntries(this.errors);
  }

  callsByResource(): Record<string, number> {
    return Object.fromEntries(this.resources);
  }
}
