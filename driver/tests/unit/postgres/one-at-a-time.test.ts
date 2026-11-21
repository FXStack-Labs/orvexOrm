// driver/tests/unit/postgres/one-at-a-time.test.ts
// SCRAM key derivations run one at a time: a server that asks for 1,000,000 iterations
// with a new salt on every reconnect then holds one libuv thread, never the whole pool.

import { describe, expect, test } from "bun:test";
import { OneAtATime } from "../../../src/postgres/auth/one-at-a-time";

function deferred(): { promise: Promise<void>; resolve: () => void } {
  let resolve: () => void = () => undefined;
  const promise = new Promise<void>((done) => {
    resolve = done;
  });
  return { promise, resolve };
}

describe("OneAtATime", () => {
  test("a task starts only once the previous one has settled", async () => {
    const queue = new OneAtATime();
    const events: string[] = [];
    const first = deferred();
    const a = queue.run(async () => {
      events.push("a start");
      await first.promise;
      events.push("a end");
      return 1;
    });
    const b = queue.run(async () => {
      events.push("b start");
      return 2;
    });
    await Promise.resolve();
    expect(events).toEqual(["a start"]);
    first.resolve();
    expect(await Promise.all([a, b])).toEqual([1, 2]);
    expect(events).toEqual(["a start", "a end", "b start"]);
  });

  test("a failed task does not block the next one", async () => {
    const queue = new OneAtATime();
    const failed = queue.run(() => Promise.reject(new Error("boom")));
    const next = queue.run(() => Promise.resolve("ok"));
    await expect(failed).rejects.toThrow("boom");
    expect(await next).toBe("ok");
  });
});
