// driver/src/observe.ts
// Counters behind the stats export: calls, failures by code, calls by resource, results
// above the large-result threshold by resource, and the time the calls took per kind (pool
// wait included): totals since the start, plus percentiles over the last minute and a peak
// the console command can reset (A-19). Never any SQL text, param or server message.
// Mutation policy: this runs on every call, so the per-call state (the counter maps and the
// sample rings) is updated in place, O(1), and never leaves the class: every reader gets a
// fresh copy (counters(), errorsByCode(), latency()...). driver.ts follows the same rule.

import { DriverError, type ErrorCode } from "./protocol/envelope";

export type Counters = {
  readonly queries: number;
  readonly batches: number;
  readonly pings: number;
  /** Interactive sessions opened (begin). */
  readonly sessions: number;
  readonly failures: number;
  /** Results (or batches) above the large-result threshold (A-18). */
  readonly largeResults: number;
};

/** Calls of one kind that ended in the last `windowMs` (at most the RECENT_SAMPLES latest). */
export type RecentLatency = {
  readonly windowMs: number;
  readonly count: number;
  readonly p50Ms: number;
  readonly p95Ms: number;
  readonly p99Ms: number;
  readonly maxMs: number;
};

/** Calls of one kind, failed or not, each from its start to its answer (pool wait included). */
export type Latency = {
  readonly count: number;
  readonly totalMs: number;
  /** Slowest call since the driver started (never reset). */
  readonly maxMs: number;
  /** Slowest call since the start or the last `orvexorm reset`. */
  readonly peakMs: number;
  readonly recent: RecentLatency;
};

export type CallKind = "queries" | "batches" | "pings" | "sessions";

/**
 * Latency per call kind: `queries` (statements, interactive sessions included), `batches`,
 * `pings`, `sessions` (begin, which waits for a lease). Commit and rollback are not timed.
 */
export type LatencyByKind = Readonly<Record<CallKind, Latency>>;

/** Window of the percentiles. */
export const RECENT_WINDOW_MS = 60_000;
/** Samples kept per kind: memory stays bounded whatever the call rate. */
const RECENT_SAMPLES = 4096;
const CALL_KINDS: readonly CallKind[] = ["queries", "batches", "pings", "sessions"];

type Totals = { readonly count: number; readonly totalMs: number; readonly maxMs: number; readonly peakMs: number };
export type Sample = { readonly at: number; readonly ms: number };

const NO_CALL: Totals = { count: 0, totalMs: 0, maxMs: 0, peakMs: 0 };

/** Nearest-rank percentile of sorted durations. */
function percentile(sorted: readonly number[], rank: number): number {
  if (sorted.length === 0) return 0;
  const index = Math.min(sorted.length - 1, Math.max(0, Math.ceil((rank / 100) * sorted.length) - 1));
  return Math.round(sorted[index] as number);
}

/** The latest `capacity` samples: a fixed array and a write index, O(1) per sample. */
export class SampleRing {
  private readonly slots: Sample[] = [];
  private next = 0;

  constructor(private readonly capacity: number) {}

  push(sample: Sample): void {
    if (this.slots.length < this.capacity) this.slots.push(sample);
    else this.slots[this.next] = sample;
    this.next = (this.next + 1) % this.capacity;
  }

  /** A copy of the samples, in no particular order. */
  values(): Sample[] {
    return [...this.slots];
  }
}

function emptySamples(): Record<CallKind, SampleRing> {
  return {
    queries: new SampleRing(RECENT_SAMPLES),
    batches: new SampleRing(RECENT_SAMPLES),
    pings: new SampleRing(RECENT_SAMPLES),
    sessions: new SampleRing(RECENT_SAMPLES),
  };
}

export class Observer {
  private counts = { queries: 0, batches: 0, pings: 0, sessions: 0, failures: 0, largeResults: 0 };
  private readonly errors = new Map<ErrorCode, number>();
  private readonly resources = new Map<string, number>();
  private readonly large = new Map<string, number>();
  private timing: Readonly<Record<CallKind, Totals>> = {
    queries: NO_CALL,
    batches: NO_CALL,
    pings: NO_CALL,
    sessions: NO_CALL,
  };
  /** Ring buffers of the latest durations. */
  private samples = emptySamples();

  constructor(
    private readonly now: () => number = () => performance.now(),
    /** Told the code of every failed call (pool pressure warnings). */
    private readonly onFailure: (code: ErrorCode) => void = () => undefined,
  ) {}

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
      this.onFailure(code);
      throw error;
    } finally {
      if (kind !== null) this.recordTiming(kind, this.now() - startedAt);
    }
  }

  private recordTiming(kind: CallKind, elapsedMs: number): void {
    const { count, totalMs, maxMs, peakMs } = this.timing[kind];
    const updated = {
      count: count + 1,
      totalMs: totalMs + elapsedMs,
      maxMs: Math.max(maxMs, elapsedMs),
      peakMs: Math.max(peakMs, elapsedMs),
    };
    this.timing = { ...this.timing, [kind]: updated };
    this.samples[kind].push({ at: this.now(), ms: elapsedMs });
  }

  private recent(kind: CallKind): RecentLatency {
    const since = this.now() - RECENT_WINDOW_MS;
    const sorted = this.samples[kind]
      .values()
      .filter((sample) => sample.at >= since)
      .map((sample) => sample.ms)
      .sort((a, b) => a - b);
    return {
      windowMs: RECENT_WINDOW_MS,
      count: sorted.length,
      p50Ms: percentile(sorted, 50),
      p95Ms: percentile(sorted, 95),
      p99Ms: percentile(sorted, 99),
      maxMs: percentile(sorted, 100),
    };
  }

  latency(): LatencyByKind {
    const entry = (kind: CallKind): Latency => {
      const totals = this.timing[kind];
      return {
        count: totals.count,
        totalMs: Math.round(totals.totalMs),
        maxMs: Math.round(totals.maxMs),
        peakMs: Math.round(totals.peakMs),
        recent: this.recent(kind),
      };
    };
    return { queries: entry("queries"), batches: entry("batches"), pings: entry("pings"), sessions: entry("sessions") };
  }

  /** Clears the peaks and the recent window (console `orvexorm reset`); totals stay. */
  resetPeaks(): void {
    const reset = (kind: CallKind): Totals => ({ ...this.timing[kind], peakMs: 0 });
    this.timing = Object.fromEntries(CALL_KINDS.map((kind) => [kind, reset(kind)])) as Record<CallKind, Totals>;
    this.samples = emptySamples();
  }

  /** One result (or batch) above the large-result threshold, for `owner`. */
  recordLargeResult(owner: string): void {
    this.counts = { ...this.counts, largeResults: this.counts.largeResults + 1 };
    this.large.set(owner, (this.large.get(owner) ?? 0) + 1);
  }

  largeResultsByResource(): Record<string, number> {
    return Object.fromEntries(this.large);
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
