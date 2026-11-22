// driver/tests/unit/protocol/command-cycle.test.ts
// The command life cycle shared by the MySQL and PostgreSQL connections: claim/release,
// timed queries with cancellation and grace period, and interrupt().

import { describe, expect, test } from "bun:test";
import { CommandCycle } from "../../../src/protocol/command-cycle";
import { DriverError } from "../../../src/protocol/envelope";

function cycle(graceMs = 50): { cycle: CommandCycle; torn: () => number } {
  let teardowns = 0;
  const value = new CommandCycle(
    {
      healthy: () => true,
      teardown: () => {
        teardowns += 1;
      },
    },
    graceMs,
  );
  return { cycle: value, torn: () => teardowns };
}

function deferred<T>(): { promise: Promise<T>; resolve: (value: T) => void } {
  let resolve: (value: T) => void = () => undefined;
  const promise = new Promise<T>((done) => {
    resolve = done;
  });
  return { promise, resolve };
}

async function failure(promise: Promise<unknown>): Promise<DriverError> {
  try {
    await promise;
  } catch (error) {
    return error as DriverError;
  }
  throw new Error("expected a failure");
}

describe("CommandCycle", () => {
  test("claim refuses a second command and a closed connection", () => {
    const { cycle: c } = cycle();
    c.claim();
    expect(() => c.claim()).toThrow("already running");
    c.markClosed();
    expect(() => c.claim()).toThrow("closed");
  });

  test("a timed query answered in time releases the connection", async () => {
    const { cycle: c } = cycle();
    c.claim();
    expect(await c.timed(Promise.resolve(7), 1000, { requestCancel: () => Promise.resolve() })).toBe(7);
    expect(c.state).toBe("idle");
  });

  test("an expired query fails with QUERY_TIMEOUT and stays cancelling until cancelled", async () => {
    const { cycle: c } = cycle();
    const work = deferred<number>();
    const cancel = deferred<void>();
    c.claim();
    const error = await failure(c.timed(work.promise, 10, { requestCancel: () => cancel.promise }));
    expect(error.code).toBe("QUERY_TIMEOUT");
    expect(c.state).toBe("cancelling");
    work.resolve(1);
    cancel.resolve();
    expect(await c.idle()).toBe(true);
  });

  test("interrupt ends the wait at once with its error, then cancels", async () => {
    const { cycle: c } = cycle();
    const work = deferred<number>();
    let cancels = 0;
    c.claim();
    const pending = c.timed(work.promise, 60_000, {
      requestCancel: () => {
        cancels += 1;
        return Promise.resolve();
      },
    });
    expect(c.interrupt(new DriverError("SESSION_EXPIRED", "expired"))).toBe(true);
    expect((await failure(pending)).code).toBe("SESSION_EXPIRED");
    expect(cancels).toBe(1);
    work.resolve(1);
    expect(await c.idle()).toBe(true);
  });

  test("interrupt without a timed query does nothing", () => {
    const { cycle: c } = cycle();
    expect(c.interrupt(new DriverError("SESSION_EXPIRED", "expired"))).toBe(false);
  });

  test("no cancel possible or a cancel past the grace period closes the connection", async () => {
    const { cycle: c, torn } = cycle(10);
    c.claim();
    await failure(c.timed(new Promise(() => undefined), 5, { requestCancel: () => null }));
    expect(c.state).toBe("closed");
    expect(torn()).toBe(1);

    const other = cycle(10);
    other.cycle.claim();
    await failure(other.cycle.timed(new Promise(() => undefined), 5, { requestCancel: () => Promise.resolve() }));
    expect(await other.cycle.idle()).toBe(false);
    expect(other.torn()).toBe(1);
  });
});
