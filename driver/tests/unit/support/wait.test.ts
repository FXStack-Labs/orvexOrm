// driver/tests/unit/support/wait.test.ts
// waitUntil: the deadline-bounded polling that replaced the fixed sleeps of the tests (A-13).

import { describe, expect, setDefaultTimeout, test } from "bun:test";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { DEFAULT_DEADLINE_MS, TEST_TIMEOUT_MS, waitUntil } from "../../support/wait";

// Polling file: the deadline of waitUntil must end before the test does (support/wait.ts).
setDefaultTimeout(TEST_TIMEOUT_MS);

/** Room a test keeps around its polling: setup, the bounded wait itself, then the checks. */
const ROOM_AROUND_DEADLINE_MS = 10_000;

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

describe("the polling deadline fits in the test timeout", () => {
  test("every test file that polls raises its own default timeout to TEST_TIMEOUT_MS", () => {
    const testsDir = resolve(__dirname, "../..");
    const polling = [...new Bun.Glob("**/*.test.ts").scanSync(testsDir)].filter((file) =>
      readFileSync(resolve(testsDir, file), "utf8").includes('support/wait"'),
    );
    expect(polling.length).toBeGreaterThan(1);
    const missing = polling.filter(
      (file) => !readFileSync(resolve(testsDir, file), "utf8").includes("\nsetDefaultTimeout(TEST_TIMEOUT_MS);\n"),
    );
    expect(missing).toEqual([]);
  });

  test("a deadline reached leaves the test time to report its own assertion", () => {
    expect(DEFAULT_DEADLINE_MS + ROOM_AROUND_DEADLINE_MS).toBeLessThanOrEqual(TEST_TIMEOUT_MS);
  });

  test("a test of a polling file may outlast Bun's default 5 s timeout", async () => {
    await Bun.sleep(5_100);
    expect(true).toBe(true);
  });
});
