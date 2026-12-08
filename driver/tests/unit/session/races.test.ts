// driver/tests/unit/session/races.test.ts
// Interactive sessions under overlapping calls (ADR 0006, plan J10 deviation 4): a rollback
// that interrupts a running query stays final, a second rollback / commit / expiry during
// that ROLLBACK neither restarts it nor destroys the connection, COMMIT and ROLLBACK never
// outlive the session's time limit by more than a grace, `pinned` counts the connections not
// yet given back, and a resource waiting on its own quota never blocks another one.

import { afterEach, describe, expect, test } from "bun:test";
import { SessionRegistry } from "../../../src/session/sessions";
import { sleep } from "../../support/fake-pool-connection";
import { type FakeHost, type FakeSessionConnection, failure, fakeHost } from "../../support/fake-session-host";

const registries: SessionRegistry<never>[] = [];

afterEach(() => {
  for (const registry of registries.splice(0)) registry.closeAll();
});

function setup(overrides: Parameters<typeof fakeHost>[0] = {}): { host: FakeHost; sessions: SessionRegistry<never> } {
  const host = fakeHost(overrides);
  const sessions = new SessionRegistry(host) as unknown as SessionRegistry<never>;
  registries.push(sessions);
  return { host, sessions };
}

function connectionOf(host: FakeHost, index = 0): FakeSessionConnection {
  const connection = host.created[index];
  if (connection === undefined) throw new Error("no connection");
  return connection;
}

/** A session whose query is running and whose ROLLBACK, once sent, is held. */
async function rollbackHeldDuringQuery(timeoutMs?: number) {
  const { host, sessions } = setup();
  const { sessionId: id } = await sessions.begin("shop", timeoutMs === undefined ? undefined : { timeoutMs });
  const connection = connectionOf(host);
  connection.hold = true;
  const running = failure(sessions.query("shop", id, "SELECT SLEEP(60)", [], 0, undefined));
  connection.hold = true; // the ROLLBACK
  const rollback = sessions.rollback("shop", id);
  const queryError = await running;
  return { host, sessions, id, connection, rollback, queryError };
}

describe("rollback during a running query (deviation 4)", () => {
  test("the running query gets TX_ABORTED, the transaction is rolled back once", async () => {
    const { connection, rollback, queryError } = await rollbackHeldDuringQuery();
    expect(queryError.code).toBe("TX_ABORTED");
    connection.finish();
    expect(await rollback).toEqual({ alreadyClosed: false });
    expect(connection.sql()).toEqual(["START TRANSACTION", "SELECT SLEEP(60)", "ROLLBACK"]);
    expect(connection.destroyed).toBe(false);
  });

  test("while the ROLLBACK runs, a commit or a query is SESSION_BUSY", async () => {
    const { sessions, id, connection, rollback } = await rollbackHeldDuringQuery();
    expect((await failure(sessions.commit("shop", id))).code).toBe("SESSION_BUSY");
    expect((await failure(sessions.query("shop", id, "SELECT 1", [], 0, undefined))).code).toBe("SESSION_BUSY");
    connection.finish();
    await rollback;
    expect(connection.sql()).toEqual(["START TRANSACTION", "SELECT SLEEP(60)", "ROLLBACK"]);
  });

  test("a second rollback waits for the first one and does not destroy the connection", async () => {
    const { host, sessions, id, connection, rollback } = await rollbackHeldDuringQuery();
    const second = sessions.rollback("shop", id);
    connection.finish();
    expect(await rollback).toEqual({ alreadyClosed: false });
    expect(await second).toEqual({ alreadyClosed: true });
    expect(connection.destroyed).toBe(false);
    expect(connection.sql().filter((sql) => sql === "ROLLBACK")).toHaveLength(1);
    expect(host.busy()).toBe(0);
  });

  test("the time limit and the owner's stop during the ROLLBACK leave it alone", async () => {
    const { host, sessions, connection, rollback } = await rollbackHeldDuringQuery(30);
    await sleep(50); // past the time limit
    sessions.releaseOwner("shop");
    expect(connection.destroyed).toBe(false);
    connection.finish();
    expect(await rollback).toEqual({ alreadyClosed: false });
    expect(connection.sql().filter((sql) => sql === "ROLLBACK")).toHaveLength(1);
    expect(host.busy()).toBe(0);
    expect(sessions.stats()).toMatchObject({ open: 0, pinned: 0 });
  });
});

describe("pinned connections", () => {
  test("a session ended by the time limit stays pinned until its ROLLBACK returns", async () => {
    const { host, sessions } = setup();
    const { sessionId: id } = await sessions.begin("shop", { timeoutMs: 20 });
    const connection = connectionOf(host);
    connection.hold = true;
    const running = failure(sessions.query("shop", id, "SELECT SLEEP(60)", [], 0, undefined));
    connection.hold = true; // the ROLLBACK after the interruption
    expect((await running).code).toBe("SESSION_EXPIRED");
    await sleep(1);
    expect(sessions.stats()).toMatchObject({ open: 0, pinned: 1 });
    connection.finish();
    await sleep(1);
    expect(sessions.stats()).toMatchObject({ open: 0, pinned: 0 });
    expect(host.busy()).toBe(0);
  });
});

describe("COMMIT and ROLLBACK within the time limit", () => {
  test("COMMIT gets the time the session has left plus a short grace, not the full statement timeout", async () => {
    const { host, sessions } = setup({
      limits: {
        total: 8,
        perResource: 2,
        acquireTimeoutMs: 50,
        maxWaiting: 1000,
        transactionTimeoutMs: 30_000,
        queryTimeoutMs: 0,
      },
    });
    const { sessionId: id } = await sessions.begin("shop", { timeoutMs: 1000 });
    await sessions.commit("shop", id);
    const commit = connectionOf(host).sent.find((entry) => entry.sql === "COMMIT");
    expect(commit?.options.timeoutMs ?? 0).toBeGreaterThan(0);
    expect(commit?.options.timeoutMs ?? Number.POSITIVE_INFINITY).toBeLessThanOrEqual(1000 + 5000);
  });
});

describe("isolation between resources", () => {
  test("a begin from another resource succeeds at once while a resource waits on its own quota", async () => {
    const { sessions } = setup({
      limits: {
        total: 8,
        perResource: 2,
        acquireTimeoutMs: 300,
        maxWaiting: 1000,
        transactionTimeoutMs: 30_000,
        queryTimeoutMs: 60_000,
      },
    });
    const a1 = await sessions.begin("a", undefined);
    await sessions.begin("a", undefined);
    // Ordered, not timed (A-13): held back, "b" would only start once "a"'s third begin had
    // settled (its acquire timeout). Observer only: a failure of `third` surfaces at `await third`.
    let thirdSettled = false;
    const third = sessions.begin("a", undefined);
    third.then(
      () => {
        thirdSettled = true;
      },
      () => {
        thirdSettled = true;
      },
    );
    await sessions.begin("b", undefined);
    expect(thirdSettled).toBe(false);
    await sessions.commit("a", a1.sessionId);
    expect((await third).sessionId).toMatch(/-/);
  });
});
