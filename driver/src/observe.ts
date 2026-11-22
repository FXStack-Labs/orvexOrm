// driver/src/observe.ts
// Counters behind the stats export: calls, failures by code, calls by resource, and the
// time the calls took (pool wait included). Never any SQL text, param or server message.

import { DriverError, type ErrorCode } from "./protocol/envelope";

export type Counters = {
  readonly queries: number;
  readonly batches: number;
  readonly pings: number;
  /** Interactive sessions opened (begin). */
  readonly sessions: number;
  readonly failures: number;
};

/** Every tracked call, failed or not, from its start to its answer. */
export type Latency = {
  readonly count: number;
  readonly totalMs: number;
  readonly maxMs: number;
};

export type CallKind = "queries" | "batches" | "pings" | "sessions";

export class Observer {
  private counts = { queries: 0, batches: 0, pings: 0, sessions: 0, failures: 0 };
  private readonly errors = new Map<ErrorCode, number>();
  private readonly resources = new Map<string, number>();
  private timing: Latency = { count: 0, totalMs: 0, maxMs: 0 };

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
      this.recordTiming(this.now() - startedAt);
    }
  }

  private recordTiming(elapsedMs: number): void {
    const { count, totalMs, maxMs } = this.timing;
    this.timing = { count: count + 1, totalMs: totalMs + elapsedMs, maxMs: Math.max(maxMs, elapsedMs) };
  }

  latency(): Latency {
    const { count, totalMs, maxMs } = this.timing;
    return { count, totalMs: Math.round(totalMs), maxMs: Math.round(maxMs) };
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
