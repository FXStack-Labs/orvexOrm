// driver/tests/support/scaling.ts
// Linear-time guards that do not depend on the speed of the runner (A-13), as
// tests/support/scaling.lua does for the Lua suites. An absolute budget (under 20 ms) fails on a
// slow or busy runner without any regression; the cost at size 2n divided by the cost at size n
// does not: about 2 for linear work, about 4 for quadratic work.
// Usage:
//   const result = checkScaling((n) => " ".repeat(n), (input) => scan(input), 4096);
//   expect(result.ok ? "linear" : result.detail).toBe("linear");

/** Above this ratio the work grows faster than linearly (linear ≈ 2, quadratic ≈ 4). */
export const MAX_RATIO = 3;

/**
 * Each sample repeats the call until it has spent this much CPU time, so the clock's
 * resolution and a single preemption weigh little.
 */
const MIN_SAMPLE_MS = 10;
/** ... or until it has made this many calls (constant work would otherwise loop for long). */
const MAX_SAMPLE_CALLS = 200;
/** Under this cost per call at size 2n the work is too cheap to time and to matter: it passes. */
const NEGLIGIBLE_MS = 0.1;
/** Samples per size, alternating n and 2n; the cheapest one is kept (noise only adds time). */
const SAMPLES = 5;
/**
 * Once one call at size n costs this much, two samples are enough: the noise is small next to
 * it, and a quadratic regression would otherwise spend long in the remaining samples.
 */
const SLOW_CALL_MS = 50;
const MIN_SAMPLES = 2;
const MICROSECONDS_PER_MS = 1000;
/** Floor of the small cost, so a zero reading does not divide by zero. */
const MIN_COST_MS = 1e-6;

export type ScalingResult = {
  readonly ok: boolean;
  /** "n -> 2n: xratio (small ms, large ms)" */
  readonly detail: string;
};

/** CPU time of the process, in ms: time spent by other processes on a busy runner is not counted. */
function cpuMs(): number {
  const usage = process.cpuUsage();
  return (usage.user + usage.system) / MICROSECONDS_PER_MS;
}

/**
 * CPU ms of one call of `run`, averaged over one sample. `prepare` builds a fresh input for
 * every call, outside the measure (a cache must not answer the second call for free).
 */
function sampleMs<T>(prepare: (n: number, call: number) => T, run: (input: T) => unknown, n: number): number {
  let spent = 0;
  let calls = 0;
  do {
    calls += 1;
    const input = prepare(n, calls);
    const started = cpuMs();
    run(input);
    spent += cpuMs() - started;
  } while (spent < MIN_SAMPLE_MS && calls < MAX_SAMPLE_CALLS);
  return spent / calls;
}

/** ok when the cost of `run` at size 2n stays under MAX_RATIO times its cost at size n. */
export function checkScaling<T>(
  prepare: (n: number, call: number) => T,
  run: (input: T) => unknown,
  n: number,
): ScalingResult {
  if (!Number.isInteger(n) || n < 1) throw new Error(`checkScaling: size must be an integer of at least 1, got ${n}`);
  let small = Number.POSITIVE_INFINITY;
  let large = Number.POSITIVE_INFINITY;
  for (let sample = 1; sample <= SAMPLES; sample += 1) {
    Bun.gc(true);
    small = Math.min(small, sampleMs(prepare, run, n));
    Bun.gc(true);
    large = Math.min(large, sampleMs(prepare, run, 2 * n));
    if (sample >= MIN_SAMPLES && small >= SLOW_CALL_MS) break;
  }
  const ratio = large / Math.max(small, MIN_COST_MS);
  const detail = `${n} -> ${2 * n}: x${ratio.toFixed(2)} (${small.toFixed(3)} ms, ${large.toFixed(3)} ms)`;
  return { ok: ratio < MAX_RATIO || large < NEGLIGIBLE_MS, detail };
}
