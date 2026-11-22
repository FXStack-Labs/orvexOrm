// driver/tests/support/wait.ts
// Deadline-bounded polling for the tests (A-13). A fixed sleep (sleep 1300 ms, then check) fails on
// a busy runner without any regression; polling until the condition holds returns as soon as
// it does, and the deadline only bounds a real failure. Keep the deadline well above the
// contract the test checks: it is a CI margin, not the contract.
// The deadline must also end before the test does: Bun stops a test at 5 s by default, which
// would turn a reached deadline into a bare "timed out" instead of the test's own assertion.
// Every test file that imports this module calls setDefaultTimeout(TEST_TIMEOUT_MS) at its top:
// the default timeout is per file (a preload or a shared import only sets it for the first file
// Bun runs). tests/unit/support/wait.test.ts checks both the margin and those calls.

/** Default deadline: far above every bound the tests check, so only a real failure reaches it. */
export const DEFAULT_DEADLINE_MS = 10_000;

/** Timeout of every driver test: the polling deadline plus room for setup and assertions. */
export const TEST_TIMEOUT_MS = 30_000;
const DEFAULT_INTERVAL_MS = 10;

export type WaitOptions = {
  /** Total time to wait for the condition, in ms. */
  readonly deadlineMs?: number;
  /** Pause between two checks, in ms. */
  readonly intervalMs?: number;
};

/**
 * Checks `condition` until it holds (true) or the deadline has passed (false). The condition is
 * checked once more at the deadline, so a slow last check is not lost.
 */
export async function waitUntil(
  condition: () => boolean | Promise<boolean>,
  { deadlineMs = DEFAULT_DEADLINE_MS, intervalMs = DEFAULT_INTERVAL_MS }: WaitOptions = {},
): Promise<boolean> {
  const deadline = performance.now() + deadlineMs;
  while (!(await condition())) {
    if (performance.now() >= deadline) return false;
    await Bun.sleep(intervalMs);
  }
  return true;
}
