// driver/tests/unit/support/wait.test.ts
// waitUntil: the deadline-bounded polling that replaced the fixed sleeps of the tests (A-13).

import { describe, expect, test } from "bun:test";
import { waitUntil } from "../../support/wait";

describe("waitUntil", () => {
  test("true as soon as the condition holds, without waiting for the deadline", async () => {
    let calls = 0;
    const startedAt = performance.now();
    expect(await waitUntil(() => ++calls >= 3, { deadlineMs: 10_000, intervalMs: 1 })).toBe(true);
    expect(calls).toBe(3);
    expect(performance.now() - startedAt).toBeLessThan(10_000);
  });

  test("an async condition is awaited", async () => {
    let calls = 0;
    expect(await waitUntil(async () => ++calls === 2, { intervalMs: 1 })).toBe(true);
  });

  test("false once the deadline has passed, after one last check", async () => {
    let calls = 0;
    expect(
      await waitUntil(
        () => {
          calls += 1;
          return false;
        },
        { deadlineMs: 30, intervalMs: 5 },
      ),
    ).toBe(false);
    expect(calls).toBeGreaterThan(1);
  });

  test("a condition true at once never sleeps", async () => {
    expect(await waitUntil(() => true, { deadlineMs: 0 })).toBe(true);
  });
});
