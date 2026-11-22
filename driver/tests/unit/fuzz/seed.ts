// driver/tests/unit/fuzz/seed.ts
// Seeds of the parser fuzz (A-27). CI keeps fixed seeds (ORVEX_FUZZ_SEED unset or 0), so a red
// run always replays; the nightly run sets a new base every night, printed in its log, so it
// explores new inputs and any failure replays with ORVEX_FUZZ_SEED=<that base>.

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

/** The seed of one parser: its fixed number under base 0, else a mix of the base and that number. */
export function parserSeed(base: number, parser: number): number {
  if (base === 0) return parser;
  return (base + Math.imul(parser, SPREAD)) >>> 0;
}
