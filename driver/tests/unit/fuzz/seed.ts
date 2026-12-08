// driver/tests/unit/fuzz/seed.ts
// Seeds and size of the parser fuzz (A-27). CI keeps fixed seeds (ORVEX_FUZZ_SEED unset or 0),
// so a red run always replays; the nightly run sets a new base every night, printed in its log,
// so it explores new inputs and any failure replays with ORVEX_FUZZ_SEED=<that base> and
// enough ORVEX_FUZZ_RUNS to reach the failing input.

/** Inputs per parser when ORVEX_FUZZ_RUNS is unset: the CI run (the nightly one sets 1 000 000). */
export const DEFAULT_FUZZ_RUNS = 50_000;
const MAX_SEED = 2 ** 32 - 1;
/** Odd 32-bit constant (golden ratio): spreads consecutive parser numbers apart. */
const SPREAD = 0x9e3779b1;

/** The base seed read from ORVEX_FUZZ_SEED: 0 when unset, else a decimal integer in [0, 2^32 - 1]. */
export function fuzzBaseSeed(value: string | undefined): number {
  const text = (value ?? "").trim();
  if (text === "") return 0;
  if (!/^\d+$/.test(text) || Number(text) > MAX_SEED) {
    throw new Error(`ORVEX_FUZZ_SEED must be an integer from 0 to ${MAX_SEED}, got "${value}"`);
  }
  return Number(text);
}

/** Inputs per parser read from ORVEX_FUZZ_RUNS: DEFAULT_FUZZ_RUNS when unset or empty, else a positive decimal integer. */
export function fuzzRuns(value: string | undefined): number {
  const text = (value ?? "").trim();
  if (text === "") return DEFAULT_FUZZ_RUNS;
  const runs = Number(text);
  if (!/^\d+$/.test(text) || runs === 0 || !Number.isSafeInteger(runs)) {
    throw new Error(`ORVEX_FUZZ_RUNS must be a positive integer, got "${value}"`);
  }
  return runs;
}

/** The seed of one parser: its fixed number under base 0, else a mix of the base and that number. */
export function parserSeed(base: number, parser: number): number {
  if (base === 0) return parser;
  return (base + Math.imul(parser, SPREAD)) >>> 0;
}
