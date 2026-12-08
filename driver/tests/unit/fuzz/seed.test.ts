// driver/tests/unit/fuzz/seed.test.ts
// Fuzz seeds (A-27): fixed in CI (ORVEX_FUZZ_SEED unset or 0), a new base every nightly run,
// and any run replays from the base printed in its log.

import { describe, expect, test } from "bun:test";
import { DEFAULT_FUZZ_RUNS, fuzzBaseSeed, fuzzRuns, parserSeed } from "./seed";

describe("fuzzBaseSeed", () => {
  test("unset or empty: 0, the fixed seeds of the CI", () => {
    expect(fuzzBaseSeed(undefined)).toBe(0);
    expect(fuzzBaseSeed("")).toBe(0);
  });

  test("a decimal integer up to 2^32 - 1 is the base", () => {
    expect(fuzzBaseSeed("123456789")).toBe(123456789);
    expect(fuzzBaseSeed(" 4294967295 ")).toBe(4294967295);
  });

  test("anything else is refused, so a typo never silently replays another run", () => {
    for (const bad of ["-1", "1.5", "abc", "4294967296", "0x10"]) {
      expect(() => fuzzBaseSeed(bad)).toThrow("ORVEX_FUZZ_SEED");
    }
  });
});

describe("fuzzRuns", () => {
  test("unset or empty: 50 000, the CI run", () => {
    expect(DEFAULT_FUZZ_RUNS).toBe(50_000);
    expect(fuzzRuns(undefined)).toBe(50_000);
    expect(fuzzRuns("")).toBe(50_000);
  });

  test("a positive decimal integer is the number of inputs per parser", () => {
    expect(fuzzRuns("50000")).toBe(50_000);
    expect(fuzzRuns(" 1000000 ")).toBe(1_000_000);
  });

  test("anything else is refused, so a typo never passes without testing a single input", () => {
    for (const bad of ["abc", "0", "-5", "1 000 000", "1_000_000", "1e6", "2.5", "99999999999999999999"]) {
      expect(() => fuzzRuns(bad)).toThrow("ORVEX_FUZZ_RUNS");
    }
  });
});

describe("parserSeed", () => {
  test("base 0 keeps each parser's fixed seed", () => {
    expect([1, 2, 3, 4, 5].map((parser) => parserSeed(0, parser))).toEqual([1, 2, 3, 4, 5]);
  });

  test("another base gives every parser another 32-bit seed, the same on every replay", () => {
    const seeds = [1, 2, 3, 4, 5].map((parser) => parserSeed(987654321, parser));
    expect(new Set(seeds).size).toBe(5);
    expect(seeds.every((seed) => Number.isInteger(seed) && seed >= 0 && seed < 2 ** 32)).toBe(true);
    expect(seeds.some((seed, index) => seed === index + 1)).toBe(false);
    expect([1, 2, 3, 4, 5].map((parser) => parserSeed(987654321, parser))).toEqual(seeds);
  });
});
