// driver/src/observe.ts
// Counters behind the stats export: calls, failures by code, calls by resource, results
// above the large-result threshold by resource, and the time the calls took per kind (pool
// wait included): totals since the start, plus percentiles over the last minute and a peak
// the console command can reset (A-19). The time is also kept per resource, to tell which one
// loads the database: bounded to MAX_TIMED_RESOURCES resources, cleared by the reset and, for
// one resource, by its stop. Never any SQL text, param or server message.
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

/**
 * Database time of one resource since the start, its last stop or the last `orvexorm reset`:
 * statements, batches and the opening of interactive transactions, pool wait included.
 */
export type ResourceLatency = {
  readonly count: number;
  readonly totalMs: number;
  readonly maxMs: number;
  /** p95 of its calls of the last RECENT_WINDOW_MS (at most RESOURCE_SAMPLES of them). */
  readonly recentP95Ms: number;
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
/** Resources timed at once; the calls of the others are still counted in callsByResource(). */
export const MAX_TIMED_RESOURCES = 256;
/** Samples kept per resource for its p95. */
const RESOURCE_SAMPLES = 256;
const CALL_KINDS: readonly CallKind[] = ["queries", "batches", "pings", "sessions"];

type Totals = { readonly count: number; readonly totalMs: number; readonly maxMs: number; readonly peakMs: number };
export type Sample = { readonly at: number; readonly ms: number };

const NO_CALL: Totals = { count: 0, totalMs: 0, maxMs: 0, peakMs: 0 };

/** Per-call state of one timed resource, updated in place (see the mutation policy above). */
type ResourceTiming = { count: number; totalMs: number; maxMs: number; readonly samples: SampleRing };

/** Durations of the samples taken since `since`, sorted. */
function sortedSince(samples: readonly Sample[], since: number): number[] {
  return samples
    .filter((sample) => sample.at >= since)
    .map((sample) => sample.ms)
    .sort((a, b) => a - b);
}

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
  private timedResources = new Map<string, ResourceTiming>();
  /**
   * Stops of each resource so far: a call is timed only if its resource did not stop while it
   * ran, so the calls of a stopped instance never count for the one restarted after it. Never
   * cleared, not even by resetPeaks: a call in flight across a stop would count again. One
   * number per resource name that ever stopped.
   */
  private readonly generations = new Map<string, number>();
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
    const generation = owner === null ? 0 : this.generation(owner);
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
      if (kind !== null) {
        const elapsedMs = this.now() - startedAt;
        this.recordTiming(kind, elapsedMs);
        if (owner !== null && generation === this.generation(owner)) this.recordResourceTiming(owner, elapsedMs);
      }
    }
  }

  private generation(owner: string): number {
    return this.generations.get(owner) ?? 0;
  }

  private recordResourceTiming(owner: string, elapsedMs: number): void {
    let timing = this.timedResources.get(owner);
    if (timing === undefined) {
      if (this.timedResources.size >= MAX_TIMED_RESOURCES) return;
      timing = { count: 0, totalMs: 0, maxMs: 0, samples: new SampleRing(RESOURCE_SAMPLES) };
      this.timedResources.set(owner, timing);
    }
    timing.count += 1;
    timing.totalMs += elapsedMs;
    timing.maxMs = Math.max(timing.maxMs, elapsedMs);
    timing.samples.push({ at: this.now(), ms: elapsedMs });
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
    const sorted = sortedSince(this.samples[kind].values(), since);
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

  /** Database time per timed resource (fresh copies). */
  latencyByResource(): Record<string, ResourceLatency> {
    const since = this.now() - RECENT_WINDOW_MS;
    const entries = [...this.timedResources].map(([owner, timing]): [string, ResourceLatency] => [
      owner,
      {
        count: timing.count,
        totalMs: Math.round(timing.totalMs),
        maxMs: Math.round(timing.maxMs),
        recentP95Ms: percentile(sortedSince(timing.samples.values(), since), 95),
      },
    ]);
    return Object.fromEntries(entries);
  }

  /** Real stop of a resource: its time goes, its call count stays; its calls in flight are not timed. */
  forgetResource(owner: string): void {
    this.timedResources.delete(owner);
    this.generations.set(owner, this.generation(owner) + 1);
  }

  /**
   * Clears the peaks, the recent window and the time by resource (console `orvexorm reset`);
   * the totals by kind stay.
   */
  resetPeaks(): void {
    const reset = (kind: CallKind): Totals => ({ ...this.timing[kind], peakMs: 0 });
    this.timing = Object.fromEntries(CALL_KINDS.map((kind) => [kind, reset(kind)])) as Record<CallKind, Totals>;
    this.samples = emptySamples();
    this.timedResources = new Map();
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
