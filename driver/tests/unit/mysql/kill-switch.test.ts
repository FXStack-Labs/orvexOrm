// driver/tests/unit/mysql/kill-switch.test.ts
// One side connection, reused, that runs KILL QUERY ? for timed-out queries; bounded queue.

import { describe, expect, test } from "bun:test";
import { KillSwitch, type KillTarget } from "../../../src/mysql/kill-switch";
import { DriverError } from "../../../src/protocol/envelope";

type Call = { sql: string; params: readonly unknown[] };

function fakeTarget(
  calls: Call[],
  answer: () => Promise<void> = () => Promise.resolve(),
): KillTarget & {
  destroyed: boolean;
} {
  return {
    destroyed: false,
    async query(sql, params) {
      calls.push({ sql, params: params ?? [] });
      await answer();
      return { rows: [], affectedRows: 0, changedRows: 0, insertId: null, warnings: 0 };
    },
    destroy() {
      this.destroyed = true;
    },
  };
}

/** A side connection whose KILL runs until destroy(), which then fails it as a lost socket. */
function hangingTarget(): KillTarget & { readonly running: Promise<void> } {
  let started = (): void => undefined;
  let lose: (error: DriverError) => void = () => undefined;
  const running = new Promise<void>((resolve) => {
    started = resolve;
  });
  return {
    running,
    query: () =>
      new Promise((_resolve, reject) => {
        lose = reject;
        started();
      }),
    destroy: () => lose(new DriverError("CONNECTION_LOST", "socket destroyed", { retryable: true })),
  };
}

describe("KillSwitch", () => {
  test("opens one side connection and reuses it, with the id as a bound param", async () => {
    const calls: Call[] = [];
    let opened = 0;
    const kill = new KillSwitch(async () => {
      opened += 1;
      return fakeTarget(calls);
    });
    await kill.cancel(11);
    await kill.cancel(12);
    expect(opened).toBe(1);
    expect(calls).toEqual([
      { sql: "KILL QUERY ?", params: [11] },
      { sql: "KILL QUERY ?", params: [12] },
    ]);
  });

  test("an unknown thread (the query already ended) is not an error", async () => {
    const kill = new KillSwitch(async () =>
      fakeTarget([], () => Promise.reject(new DriverError("DB_ERROR", "x", { dbCode: 1094 }))),
    );
    await expect(kill.cancel(5)).resolves.toBeUndefined();
  });

  test("a failed side connection is dropped and reopened next time; cancel never rejects", async () => {
    const targets: Array<ReturnType<typeof fakeTarget>> = [];
    let fail = true;
    const kill = new KillSwitch(async () => {
      const target = fakeTarget([], () =>
        fail ? Promise.reject(new DriverError("CONNECTION_LOST", "gone")) : Promise.resolve(),
      );
      targets.push(target);
      return target;
    });
    await expect(kill.cancel(1)).resolves.toBeUndefined();
    fail = false;
    await kill.cancel(2);
    expect(targets.length).toBe(2);
    expect(targets[0]?.destroyed).toBe(true);
  });

  test("opening failure: cancel resolves, the next call tries again", async () => {
    let attempts = 0;
    const kill = new KillSwitch(async () => {
      attempts += 1;
      throw new DriverError("CONNECT_FAILED", "down");
    });
    await expect(kill.cancel(1)).resolves.toBeUndefined();
    await expect(kill.cancel(2)).resolves.toBeUndefined();
    expect(attempts).toBe(2);
  });

  test("beyond the queue bound, cancel refuses with null", async () => {
    let release = (): void => undefined;
    const blocked = new Promise<void>((resolve) => {
      release = resolve;
    });
    const kill = new KillSwitch(async () => fakeTarget([], () => blocked), 2);
    const first = kill.cancel(1);
    const second = kill.cancel(2);
    expect(first).not.toBeNull();
    expect(second).not.toBeNull();
    expect(kill.cancel(3)).toBeNull();
    release();
    await first;
    await second;
    expect(kill.cancel(4)).not.toBeNull();
  });

  test("close destroys the side connection", async () => {
    const target = fakeTarget([]);
    const kill = new KillSwitch(async () => target);
    await kill.cancel(1);
    kill.close();
    expect(target.destroyed).toBe(true);
  });

  test("close during the opening: the opening is aborted, the late connection destroyed, no KILL runs", async () => {
    const calls: Call[] = [];
    const target = fakeTarget(calls);
    const reasons: string[] = [];
    let opens = 0;
    let openSignal: AbortSignal | undefined;
    let finishOpening = (): void => undefined;
    let opened = (): void => undefined;
    const opening = new Promise<void>((resolve) => {
      opened = resolve;
    });
    const kill = new KillSwitch(
      (signal) => {
        opens += 1;
        openSignal = signal;
        opened();
        return new Promise<KillTarget>((resolve) => {
          finishOpening = () => resolve(target);
        });
      },
      undefined,
      (reason) => reasons.push(reason),
    );
    const first = kill.cancel(11);
    const second = kill.cancel(12);
    await opening;
    kill.close();
    expect(openSignal?.aborted).toBe(true);
    finishOpening();
    await expect(first).resolves.toBeUndefined();
    await expect(second).resolves.toBeUndefined();
    await expect(kill.cancel(13)).resolves.toBeUndefined();
    expect(target.destroyed).toBe(true);
    expect(calls).toEqual([]);
    expect(opens).toBe(1);
    expect(reasons).toEqual([]);
  });
});

describe("KillSwitch: failed cancellations are reported (S12)", () => {
  test("a KILL running when close() destroys the side connection is not reported as a failure", async () => {
    const reasons: string[] = [];
    const side = hangingTarget();
    const kill = new KillSwitch(
      async () => side,
      undefined,
      (reason) => reasons.push(reason),
    );
    const first = kill.cancel(11);
    await side.running;
    kill.close();
    await expect(first).resolves.toBeUndefined();
    expect(reasons).toEqual([]);
  });

  test("a retried KILL running when close() destroys the side connection is not reported either", async () => {
    const reasons: string[] = [];
    const calls: Call[] = [];
    const retry = hangingTarget();
    let opens = 0;
    let lost = false;
    const kill = new KillSwitch(
      async () => {
        opens += 1;
        if (opens > 1) return retry;
        return fakeTarget(calls, () =>
          lost
            ? Promise.reject(new DriverError("CONNECTION_LOST", "idle timeout", { retryable: true, dbCode: 4031 }))
            : Promise.resolve(),
        );
      },
      undefined,
      (reason) => reasons.push(reason),
    );
    await kill.cancel(10);
    lost = true;
    const second = kill.cancel(11);
    await retry.running;
    kill.close();
    await expect(second).resolves.toBeUndefined();
    expect(opens).toBe(2);
    expect(reasons).toEqual([]);
  });

  test("a side connection that cannot open is reported", async () => {
    const reasons: string[] = [];
    const kill = new KillSwitch(
      () => Promise.reject(new DriverError("CONNECT_FAILED", "refused")),
      undefined,
      (reason) => reasons.push(reason),
    );
    await kill.cancel(7);
    expect(reasons).toEqual([expect.stringContaining("CONNECT_FAILED")]);
  });

  test("a KILL refused by the server is reported with its error number only", async () => {
    const reasons: string[] = [];
    const kill = new KillSwitch(
      async () => fakeTarget([], () => Promise.reject(new DriverError("DB_ERROR", "secret text", { dbCode: 1095 }))),
      undefined,
      (reason) => reasons.push(reason),
    );
    await kill.cancel(7);
    expect(reasons).toEqual([expect.stringContaining("1095")]);
    expect(reasons[0]).not.toContain("secret text");
  });

  test("a side connection closed by the server while idle (ERR 4031) is reopened, the KILL retried", async () => {
    const reasons: string[] = [];
    const calls: Call[] = [];
    const targets: Array<ReturnType<typeof fakeTarget>> = [];
    let lost = false;
    const kill = new KillSwitch(
      async () => {
        const first = targets.length === 0;
        const target = fakeTarget(calls, () =>
          first && lost
            ? Promise.reject(new DriverError("CONNECTION_LOST", "idle timeout", { retryable: true, dbCode: 4031 }))
            : Promise.resolve(),
        );
        targets.push(target);
        return target;
      },
      undefined,
      (reason) => reasons.push(reason),
    );
    await kill.cancel(11);
    lost = true;
    await kill.cancel(12);
    expect(targets.length).toBe(2);
    expect(targets[0]?.destroyed).toBe(true);
    expect(calls.map((call) => call.params)).toEqual([[11], [12], [12]]);
    expect(reasons).toEqual([]);
  });

  test("an unknown thread (the query already ended) is not a failure", async () => {
    const reasons: string[] = [];
    const kill = new KillSwitch(
      async () => fakeTarget([], () => Promise.reject(new DriverError("DB_ERROR", "x", { dbCode: 1094 }))),
      undefined,
      (reason) => reasons.push(reason),
    );
    await kill.cancel(7);
    await kill.cancel(8);
    expect(reasons).toEqual([]);
  });

  test("a queue full of pending KILLs is reported", async () => {
    const reasons: string[] = [];
    let release: () => void = () => undefined;
    const kill = new KillSwitch(
      async () => fakeTarget([], () => new Promise<void>((resolve) => (release = resolve))),
      1,
      (reason) => reasons.push(reason),
    );
    const first = kill.cancel(1);
    expect(kill.cancel(2)).toBeNull();
    await Bun.sleep(5);
    release();
    await first;
    expect(reasons).toEqual([expect.stringContaining("queue")]);
  });
});
