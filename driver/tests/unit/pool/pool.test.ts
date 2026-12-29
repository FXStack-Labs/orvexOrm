// driver/tests/unit/pool/pool.test.ts

import { afterEach, describe, expect, setDefaultTimeout, test } from "bun:test";
import { Breaker } from "../../../src/pool/breaker";
import { Pool, type PoolSettings } from "../../../src/pool/pool";
import { DriverError } from "../../../src/protocol/envelope";
import {
  type FakeConnection,
  type FakeConnector,
  fakeConnector,
  silentLogger,
  sleep,
} from "../../support/fake-pool-connection";
import { TEST_TIMEOUT_MS, waitUntil } from "../../support/wait";

// Polling file: the deadline of waitUntil must end before the test does (support/wait.ts).
setDefaultTimeout(TEST_TIMEOUT_MS);

const REFUSED = new DriverError("CONNECT_FAILED", "the database server refused the connection", { retryable: true });
const AUTH = new DriverError("AUTH_FAILED", "access denied for the configured user");

let pool: Pool<FakeConnection> | undefined;

afterEach(() => {
  pool?.close();
  pool = undefined;
});

const BASE: PoolSettings = {
  size: 2,
  acquireTimeoutMs: 60,
  maxWaiting: 10,
  bootWaitMs: 0,
  idleCheckMs: 30_000,
  idleTimeoutMs: 600_000,
  sweepIntervalMs: 30_000,
};

function makePool(connector: FakeConnector, settings: Partial<PoolSettings> = {}, threshold = 3, baseDelayMs = 20) {
  const breaker = new Breaker(
    { threshold, baseDelayMs, maxDelayMs: baseDelayMs * 2, longDelayMs: 10_000, random: () => 1 },
    silentLogger,
  );
  pool = new Pool<FakeConnection>(connector.open, { ...BASE, ...settings }, breaker, silentLogger);
  return pool;
}

async function codeOf(promise: Promise<unknown>): Promise<string> {
  try {
    await promise;
  } catch (error) {
    return (error as DriverError).code;
  }
  return "no error";
}

describe("Pool: acquire and release", () => {
  test("opens on demand, reuses a released connection, never beyond size", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector);

    const first = await subject.acquire();
    subject.release(first.connection);
    const again = await subject.acquire();
    expect(again.connection).toBe(first.connection);

    const second = await subject.acquire();
    expect(second.connection).not.toBe(first.connection);
    expect(connector.created).toHaveLength(2);
    expect(subject.stats()).toMatchObject({ size: 2, open: 2, busy: 2, idle: 0 });
  });

  test("opens connections one at a time", async () => {
    const connector = fakeConnector();
    connector.hold = true;
    const subject = makePool(connector);
    const leases = [subject.acquire(), subject.acquire()];
    await sleep(5);
    expect(connector.attempts).toBe(1);
    connector.hold = false;
    connector.release();
    await Promise.all(leases);
    expect(connector.attempts).toBe(2);
  });

  test("a waiter gets the next released connection, first come first served", async () => {
    const subject = makePool(fakeConnector(), { size: 1 });
    const held = await subject.acquire();
    const order: number[] = [];
    const first = subject.acquire().then((lease) => {
      order.push(1);
      return lease;
    });
    const second = subject.acquire().then((lease) => {
      order.push(2);
      return lease;
    });
    subject.release(held.connection);
    subject.release((await first).connection);
    await second;
    expect(order).toEqual([1, 2]);
  });

  test("reports the time spent waiting", async () => {
    const subject = makePool(fakeConnector(), { size: 1 });
    const held = await subject.acquire();
    const waiting = subject.acquire();
    await sleep(20);
    subject.release(held.connection);
    expect((await waiting).waitMs).toBeGreaterThanOrEqual(15);
  });

  test("POOL_TIMEOUT when no connection frees up in time", async () => {
    const subject = makePool(fakeConnector(), { size: 1 });
    await subject.acquire();
    expect(await codeOf(subject.acquire())).toBe("POOL_TIMEOUT");
    expect(subject.stats().waiting).toBe(0);
  });

  test("POOL_BUSY beyond maxWaiting", async () => {
    const subject = makePool(fakeConnector(), { size: 1, maxWaiting: 1, acquireTimeoutMs: 200 });
    await subject.acquire();
    const queued = subject.acquire();
    expect(await codeOf(subject.acquire())).toBe("POOL_BUSY");
    expect(await codeOf(queued)).toBe("POOL_TIMEOUT");
  });

  test("a closed connection given back is dropped, and a waiter gets a fresh one", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector, { size: 1, acquireTimeoutMs: 200 });
    const held = await subject.acquire();
    const waiting = subject.acquire();
    held.connection.current = "closed";
    subject.release(held.connection);
    const fresh = await waiting;
    expect(fresh.connection).not.toBe(held.connection);
    expect(held.connection.destroyed).toBe(true);
    expect(subject.stats().open).toBe(1);
  });

  test("a cancelling connection stays busy until its cancellation ends", async () => {
    const subject = makePool(fakeConnector(), { size: 1, acquireTimeoutMs: 500 });
    const held = await subject.acquire();
    held.connection.current = "cancelling";
    subject.release(held.connection);
    const waiting = subject.acquire();
    await sleep(5);
    expect(subject.stats()).toMatchObject({ busy: 1, idle: 0, waiting: 1 });
    held.connection.finishCancel(true);
    expect((await waiting).connection).toBe(held.connection);
  });

  test("a released connection whose socket died is not handed out again", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector);
    const held = await subject.acquire();
    subject.release(held.connection);
    held.connection.open = false;
    const next = await subject.acquire();
    expect(next.connection).not.toBe(held.connection);
    expect(held.connection.destroyed).toBe(true);
  });
});

describe("Pool: maxWaiting 0 (no queue)", () => {
  // Nothing ever waits, so the pool grows and recovers on the refused requests (POOL_BUSY).
  test("a request refused with POOL_BUSY makes the pool open one more connection, up to size", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector, { size: 2, maxWaiting: 0 });
    subject.start();
    expect(await waitUntil(() => subject.stats().idle === 1)).toBe(true);
    const held = await subject.acquire();

    expect(await codeOf(subject.acquire())).toBe("POOL_BUSY");
    expect(await waitUntil(() => subject.stats().idle === 1)).toBe(true);
    const second = await subject.acquire();
    expect(second.connection).not.toBe(held.connection);

    expect(await codeOf(subject.acquire())).toBe("POOL_BUSY");
    await Promise.resolve();
    expect(connector.attempts).toBe(2);
    expect(subject.stats()).toMatchObject({ open: 2, opening: 0 });
  });

  test("once its only connection is lost, a refused request makes the pool open a new one", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector, { size: 1, maxWaiting: 0 });
    subject.start();
    expect(await waitUntil(() => subject.stats().idle === 1)).toBe(true);
    const held = await subject.acquire();
    held.connection.current = "closed";
    subject.release(held.connection);
    expect(subject.stats().open).toBe(0);

    expect(await codeOf(subject.acquire())).toBe("POOL_BUSY");
    expect(await waitUntil(() => subject.stats().idle === 1)).toBe(true);
    const fresh = await subject.acquire();
    expect(fresh.connection).not.toBe(held.connection);
  });

  test("once the idle sweep closed its only connection, a refused request makes the pool open a new one", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector, { size: 1, maxWaiting: 0, idleTimeoutMs: 10, sweepIntervalMs: 15 });
    subject.start();
    expect(await waitUntil(() => connector.created[0]?.closed === true)).toBe(true);
    expect(subject.stats().open).toBe(0);

    expect(await codeOf(subject.acquire())).toBe("POOL_BUSY");
    expect(await waitUntil(() => connector.created.length === 2)).toBe(true);
  });
});

describe("Pool: health check and eviction", () => {
  test("pings a connection idle for longer than idleCheckMs, and drops it if the ping fails", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector, { idleCheckMs: 10 });
    const held = await subject.acquire();
    subject.release(held.connection);
    held.connection.failPing = true;
    await sleep(20);
    const next = await subject.acquire();
    expect(held.connection.pings).toBe(1);
    expect(next.connection).not.toBe(held.connection);
  });

  test("pings that never answer count in acquireTimeoutMs: POOL_TIMEOUT, the connection dropped", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector, { idleCheckMs: 0, acquireTimeoutMs: 60 });
    const leases = await Promise.all([subject.acquire(), subject.acquire()]);
    for (const { connection } of leases) {
      subject.release(connection);
      connection.hangPing = true;
    }
    const outcome = await Promise.race([codeOf(subject.acquire()), sleep(5_000).then(() => "still waiting")]);
    expect(outcome).toBe("POOL_TIMEOUT");
    expect(leases.filter(({ connection }) => connection.destroyed)).toHaveLength(1);
    expect(subject.stats()).toMatchObject({ busy: 0, idle: 1 });
  });

  test("after a dead connection, the request only waits what is left of acquireTimeoutMs", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector, { size: 2, idleCheckMs: 0, acquireTimeoutMs: 200 });
    const [first, second] = await Promise.all([subject.acquire(), subject.acquire()]);
    subject.release(first.connection);
    first.connection.ping = async () => {
      await sleep(150);
      first.connection.destroy();
      throw new DriverError("CONNECTION_LOST", "gone", { retryable: true });
    };
    connector.hold = true;
    const startedAt = performance.now();
    expect(await codeOf(subject.acquire())).toBe("POOL_TIMEOUT");
    expect(performance.now() - startedAt).toBeLessThan(330);
    expect(second.connection.isOpen).toBe(true);
  });

  test("does not ping a connection used recently", async () => {
    const subject = makePool(fakeConnector(), { idleCheckMs: 10_000 });
    const held = await subject.acquire();
    subject.release(held.connection);
    await subject.acquire();
    expect(held.connection.pings).toBe(0);
  });

  test("evicts connections idle for longer than idleTimeoutMs", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector, { idleTimeoutMs: 10, sweepIntervalMs: 15 });
    subject.start();
    const held = await subject.acquire();
    subject.release(held.connection);
    await sleep(50);
    expect(held.connection.closed).toBe(true);
    expect(subject.stats().open).toBe(0);
  });
});

describe("Pool: boot wait", () => {
  test("the warm-up connection is opened at start", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector);
    subject.start();
    await sleep(5);
    expect(connector.created).toHaveLength(1);
    expect(subject.stats()).toMatchObject({ idle: 1, booted: true });
  });

  test("requests wait for the first connection while the database is still starting", async () => {
    const connector = fakeConnector();
    connector.failures.push(REFUSED, REFUSED, REFUSED, REFUSED);
    const subject = makePool(connector, { bootWaitMs: 2000, acquireTimeoutMs: 50 });
    subject.start();
    const lease = await subject.acquire();
    expect(connector.attempts).toBe(5);
    expect(lease.connection.id).toBe(1);
    expect(subject.stats().booted).toBe(true);
  });

  test("past the boot wait, requests fail with the connection error, not POOL_TIMEOUT", async () => {
    const connector = fakeConnector();
    for (let i = 0; i < 50; i += 1) connector.failures.push(REFUSED);
    const subject = makePool(connector, { bootWaitMs: 80, acquireTimeoutMs: 10 });
    subject.start();
    expect(await codeOf(subject.acquire())).toBe("CONNECT_FAILED");
  });

  test("a permanent failure (AUTH_FAILED) fails the waiters at once, without retrying in a loop", async () => {
    const connector = fakeConnector();
    connector.failures.push(AUTH, AUTH, AUTH);
    const subject = makePool(connector, { bootWaitMs: 5000 });
    subject.start();
    const started = Date.now();
    expect(await codeOf(subject.acquire())).toBe("AUTH_FAILED");
    expect(Date.now() - started).toBeLessThan(500);
    await sleep(50);
    expect(connector.attempts).toBe(1);
    // The fail-fast error keeps the permanent cause: ORM.ready() must not wait on it.
    const again = await subject.acquire().catch((error: DriverError) => error);
    expect(again).toMatchObject({ code: "AUTH_FAILED", details: { retryable: false } });
    expect((again as DriverError).message).toContain("next attempt in");
  });
});

describe("Pool: circuit breaker after boot", () => {
  test("after threshold failures, requests fail fast; once the delay is over one attempt is made", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector, { size: 1 });
    const first = await subject.acquire();
    first.connection.current = "closed";
    subject.release(first.connection);

    connector.failures.push(REFUSED, REFUSED, REFUSED);
    expect(await codeOf(subject.acquire())).toBe("CONNECT_FAILED");
    expect(await codeOf(subject.acquire())).toBe("CONNECT_FAILED");
    expect(await codeOf(subject.acquire())).toBe("CONNECT_FAILED");
    const attempts = connector.attempts;
    expect(await codeOf(subject.acquire())).toBe("CONNECT_FAILED");
    expect(connector.attempts).toBe(attempts);

    await sleep(60);
    const lease = await subject.acquire();
    expect(lease.connection.id).toBe(2);
    expect(subject.stats().breaker).toBe("closed");
  });
});

describe("Pool: breaker with live connections", () => {
  test("an idle connection is still handed out while the breaker is open", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector, { size: 2, acquireTimeoutMs: 500 }, 1, 10_000);
    const held = await subject.acquire();
    connector.failures.push(REFUSED);
    const waiting = subject.acquire();
    await sleep(5);
    expect(subject.stats().breaker).toBe("open");

    subject.release(held.connection);
    const served = await waiting;
    expect(served.connection).toBe(held.connection);
    subject.release(served.connection);
    expect((await subject.acquire()).connection).toBe(held.connection);
  });

  test("while a connection is busy, a request made with the breaker open waits for it", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector, { size: 2, acquireTimeoutMs: 500 }, 1, 10_000);
    const held = await subject.acquire();
    connector.failures.push(REFUSED);
    const first = subject.acquire();
    await sleep(5);
    const second = subject.acquire();
    await sleep(5);
    expect(subject.stats()).toMatchObject({ breaker: "open", waiting: 2 });

    subject.release(held.connection);
    subject.release((await first).connection);
    expect((await second).connection).toBe(held.connection);
  });

  test("a permanent failure while connections are busy leaves the waiters for the released ones", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector, { size: 2, acquireTimeoutMs: 500 });
    const held = await subject.acquire();
    connector.failures.push(AUTH);
    const waiting = subject.acquire();
    await sleep(5);
    expect(subject.stats().breaker).toBe("open");

    subject.release(held.connection);
    expect((await waiting).connection).toBe(held.connection);
  });

  test("the last live connection dying while the breaker is open fails the waiters fast", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector, { size: 2, acquireTimeoutMs: 5000 }, 1, 10_000);
    const held = await subject.acquire();
    connector.failures.push(REFUSED);
    const waiting = subject.acquire();
    await sleep(5);
    held.connection.current = "closed";
    const startedAt = Date.now();
    subject.release(held.connection);
    expect(await codeOf(waiting)).toBe("CONNECT_FAILED");
    expect(Date.now() - startedAt).toBeLessThan(500);
  });
});

describe("Pool: session state", () => {
  test("a connection given back inside a transaction (or with autocommit off) is destroyed", async () => {
    const connector = fakeConnector();
    const subject = makePool(connector, { size: 1 });
    const held = await subject.acquire();
    held.connection.holdsTransaction = true;
    subject.release(held.connection);
    expect(held.connection.destroyed).toBe(true);
    const next = await subject.acquire();
    expect(next.connection).not.toBe(held.connection);
  });
});

describe("Pool: close", () => {
  test("is synchronous: waiters get POOL_CLOSED, every connection is closed and destroyed", async () => {
    const subject = makePool(fakeConnector(), { size: 1, acquireTimeoutMs: 1000 });
    const held = await subject.acquire();
    const waiting = subject.acquire();
    subject.close();
    expect(await codeOf(waiting)).toBe("POOL_CLOSED");
    expect(held.connection.destroyed).toBe(true);
    expect(await codeOf(subject.acquire())).toBe("POOL_CLOSED");
  });

  test("a connection that finishes opening after close is destroyed at once", async () => {
    const connector = fakeConnector();
    connector.hold = true;
    const subject = makePool(connector);
    subject.start();
    await sleep(1);
    subject.close();
    connector.hold = false;
    connector.release();
    await sleep(5);
    expect(connector.created[0]?.destroyed).toBe(true);
  });

  test("aborts a connection being opened at once, without waiting for the connector", async () => {
    const connector = fakeConnector();
    connector.hold = true;
    const subject = makePool(connector);
    subject.start();
    await sleep(1);
    expect(connector.signals).toHaveLength(1);
    subject.close();
    expect(connector.signals[0]?.aborted).toBe(true);
  });

  test("releasing a connection after close destroys it", async () => {
    const subject = makePool(fakeConnector());
    const held = await subject.acquire();
    subject.close();
    subject.release(held.connection);
    expect(held.connection.destroyed).toBe(true);
  });
});

describe("Pool: unexpected opening failure", () => {
  test("is INTERNAL_ERROR with a generic message, the original kept as its cause", async () => {
    const thrown = new TypeError("secret-value");
    const subject = makePool({ ...fakeConnector(), open: () => Promise.reject(thrown) }, { bootWaitMs: 0 });
    const error = await subject.acquire().catch((failure: DriverError) => failure);
    expect(error).toMatchObject({ code: "INTERNAL_ERROR" });
    expect((error as DriverError).message).not.toContain("secret-value");
    expect((error as DriverError).cause).toBe(thrown);
  });
});

describe("Pool: boot wait bounds", () => {
  test("a request ends at the boot deadline even while the first attempt hangs (CONNECT_TIMEOUT)", async () => {
    const connector = fakeConnector();
    connector.hold = true;
    const subject = makePool(connector, { bootWaitMs: 80, acquireTimeoutMs: 5000 });
    subject.start();
    const startedAt = Date.now();
    expect(await codeOf(subject.acquire())).toBe("CONNECT_TIMEOUT");
    expect(Date.now() - startedAt).toBeLessThan(1000);
  });

  test("past the boot wait, CONNECT_TIMEOUT names the time the request waited (acquireTimeoutMs)", async () => {
    const connector = fakeConnector();
    connector.hold = true;
    const subject = makePool(connector, { bootWaitMs: 0, acquireTimeoutMs: 80 });
    subject.start();
    const error = await subject.acquire().catch((failure: DriverError) => failure);
    expect(error).toMatchObject({ code: "CONNECT_TIMEOUT", details: { retryable: true } });
    expect((error as DriverError).message).toContain("within 80 ms");
    expect((error as DriverError).message).not.toContain("(0 ms)");
  });
});
