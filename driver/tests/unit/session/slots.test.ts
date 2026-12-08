// driver/tests/unit/session/slots.test.ts
// Session slot queue (ADR 0006): a resource waiting on its own quota never holds back the
// others, the waiting begins of one resource are bounded, and a quota error only describes
// the caller's own sessions.

import { describe, expect, test } from "bun:test";
import { DriverError } from "../../../src/protocol/envelope";
import { type SlotLimits, SlotQueue } from "../../../src/session/slots";
import { sleep } from "../../support/fake-pool-connection";
import { failure } from "../../support/fake-session-host";

const LIMITS: SlotLimits = { total: 8, perResource: 2, acquireTimeoutMs: 300, maxWaiting: 1000 };

function queue(limits: Partial<SlotLimits> = {}, describe: (owner: string) => string = () => "none"): SlotQueue {
  return new SlotQueue({ ...LIMITS, ...limits }, describe);
}

describe("SlotQueue: isolation between resources", () => {
  test("a begin from another resource is granted at once while a resource waits on its own quota", async () => {
    const slots = queue();
    await slots.reserve("a");
    await slots.reserve("a");
    const third = slots.reserve("a");
    let granted = false;
    const other = slots.reserve("b").then(() => {
      granted = true;
    });
    await sleep(1);
    expect(granted).toBe(true);
    await other;
    expect(slots.waiting).toBe(1);
    slots.free("a");
    await third;
    expect(slots.waiting).toBe(0);
  });

  test("a freed slot skips a head of the queue blocked by its own quota and serves the next resource", async () => {
    const slots = queue({ total: 3, perResource: 2 });
    await slots.reserve("a");
    await slots.reserve("a");
    await slots.reserve("b");
    let aGranted = false;
    const aWaits = slots.reserve("a").then(() => {
      aGranted = true;
    });
    const bWaits = slots.reserve("b");
    expect(slots.waiting).toBe(2);

    slots.free("b");
    await bWaits;
    expect(aGranted).toBe(false);
    expect(slots.waiting).toBe(1);
    slots.free("a");
    await aWaits;
    expect(slots.waiting).toBe(0);
  });

  test("FIFO between resources blocked by the total: the first waiter gets the freed slot", async () => {
    const slots = queue({ total: 2 });
    await slots.reserve("a");
    await slots.reserve("b");
    const order: string[] = [];
    const c = slots.reserve("c").then(() => order.push("c"));
    const d = slots.reserve("d").then(() => order.push("d"));
    slots.free("a");
    await c;
    expect(order).toEqual(["c"]);
    slots.free("b");
    await d;
    expect(order).toEqual(["c", "d"]);
  });
});

describe("SlotQueue: bounded waiting", () => {
  test("a resource cannot queue more than maxWaiting begins: POOL_BUSY, retryable", async () => {
    const slots = queue({ maxWaiting: 2 });
    await slots.reserve("a");
    await slots.reserve("a");
    const waiting = [slots.reserve("a").catch(() => null), slots.reserve("a").catch(() => null)];
    const error = await failure(slots.reserve("a"));
    expect(error.code).toBe("POOL_BUSY");
    expect(error.details.retryable).toBe(true);
    expect(slots.waiting).toBe(2);
    // Another resource keeps its own allowance.
    await slots.reserve("b");
    await slots.reserve("b");
    const bWaits = slots.reserve("b").catch(() => null);
    expect(slots.waiting).toBe(3);
    slots.close(new DriverError("POOL_CLOSED", "stop"));
    await Promise.all([...waiting, bWaits]);
  });

  test("maxWaiting 0: a begin that does not fit fails at once", async () => {
    const slots = queue({ maxWaiting: 0 });
    await slots.reserve("a");
    await slots.reserve("a");
    expect((await failure(slots.reserve("a"))).code).toBe("POOL_BUSY");
  });
});

describe("SlotQueue: quota error", () => {
  test("POOL_TIMEOUT describes the caller's sessions and the global counts only", async () => {
    const seen: string[] = [];
    const slots = queue({ acquireTimeoutMs: 20 }, (owner) => {
      seen.push(owner);
      return `${owner}: 2 (open for 1, 3 s)`;
    });
    await slots.reserve("a");
    await slots.reserve("a");
    await slots.reserve("b");
    const error = await failure(slots.reserve("a"));
    expect(error.code).toBe("POOL_TIMEOUT");
    expect(seen).toEqual(["a"]);
    expect(error.message).toContain("a: 2 (open for 1, 3 s)");
    expect(error.message).toContain("3 of 8 sessions open in all");
    expect(error.message).not.toContain("b:");
  });
});
