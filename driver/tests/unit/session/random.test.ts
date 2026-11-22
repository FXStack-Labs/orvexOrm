// driver/tests/unit/session/random.test.ts
// Plan J10 criterion: 10 000 random scenarios (commit, rollback, expiry, error, owner stop)
// leave `pinned == 0` and `active == 0`. Operations overlap on purpose: a query is held while
// a rollback, commit, expiry or owner stop arrives, and ROLLBACKs are held while a second
// rollback or a commit comes in. No caller may ever see COMMIT_UNKNOWN or INTERNAL_ERROR (the
// fake connections never lose anything), no connection is destroyed or rolled back twice,
// and every slot must be free at the end.

import { expect, test } from "bun:test";
import { DriverError } from "../../../src/protocol/envelope";
import { SessionRegistry } from "../../../src/session/sessions";
import { sleep } from "../../support/fake-pool-connection";
import { type FakeHost, type FakeSessionConnection, fakeHost } from "../../support/fake-session-host";

const SCENARIOS = 10_000;
const PARALLEL = 8;
const OWNERS = 3;
/** What a commit may answer while a rollback ends the session (the time limit may come first). */
const AFTER_ROLLBACK = new Set(["SESSION_BUSY", "SESSION_NOT_FOUND", "SESSION_EXPIRED"]);
const NEVER_EXPECTED = new Set(["COMMIT_UNKNOWN", "INTERNAL_ERROR"]);

type Registry = SessionRegistry<FakeSessionConnection>;

function lcg(seed: number): (n: number) => number {
  let state = seed;
  return (n) => {
    state = (state * 1_103_515_245 + 12_345) % 2_147_483_648;
    return state % n;
  };
}

/** Lets the held statement answer after a few turns of the event loop (or never: interrupted). */
function finishSoon(connection: FakeSessionConnection, turns: number): void {
  void (async () => {
    for (let turn = 0; turn < turns; turn += 1) await Promise.resolve();
    connection.finish();
  })();
}

/** Waits for the calls, letting any statement still held answer meanwhile. */
async function settle(calls: Promise<unknown>[], connection: FakeSessionConnection): Promise<void> {
  let done = false;
  const all = Promise.all(calls).then(() => {
    done = true;
  });
  while (!done) {
    await sleep(0);
    connection.finish();
  }
  await all;
}

async function scenario(
  host: FakeHost,
  sessions: Registry,
  owner: string,
  random: (n: number) => number,
  seen: string[],
) {
  const note = (promise: Promise<unknown>) =>
    promise.catch((error: unknown) => {
      seen.push(error instanceof DriverError ? error.code : "THROWN");
    });
  const begun = await sessions.begin(owner, { timeoutMs: 1 + random(4) }).catch(() => null);
  if (begun === null) return;
  const id = begun.sessionId;
  const connection = host.created.at(-1);
  if (connection === undefined) return;
  const step = random(7);
  const calls: Promise<unknown>[] = [];
  if (step <= 4) {
    connection.hold = true;
    calls.push(note(sessions.query(owner, id, "SELECT SLEEP(1)", [], 0, undefined)));
  }
  if (step === 0) {
    connection.hold = random(2) === 0; // hold the ROLLBACK too
    calls.push(note(sessions.rollback(owner, id)), note(sessions.rollback(owner, id)));
    calls.push(note(sessions.commit(owner, id)));
    // Once the interrupted query has settled, a commit still meets the rollback under way.
    await sleep(random(3));
    calls.push(
      sessions.commit(owner, id).then(
        () => seen.push("COMMITTED_DURING_ROLLBACK"),
        (error: DriverError) => {
          if (!AFTER_ROLLBACK.has(error.code)) seen.push(`late ${error.code}`);
        },
      ),
    );
  } else if (step === 1) {
    calls.push(note(sessions.commit(owner, id)), note(sessions.query(owner, id, "SELECT 2", [], 0, undefined)));
  } else if (step === 2) {
    sessions.releaseOwner(owner);
  } else if (step === 3) {
    await sleep(random(6)); // expiry while the query is held
  } else if (step === 4) {
    const failing = connection.answer;
    connection.answer = (sql) =>
      sql.startsWith("SELECT") ? new DriverError("DB_ERROR", "x", { dbCode: 1 }) : failing(sql);
    finishSoon(connection, random(3));
    calls.push(note(sessions.rollback(owner, id)));
  } else if (step === 5) {
    calls.push(note(sessions.query(owner, id, "SELECT 1", [], 0, undefined).then(() => sessions.commit(owner, id))));
  } else {
    connection.hold = true;
    calls.push(note(sessions.rollback(owner, id)), note(sessions.commit(owner, id)));
    calls.push(note(sessions.rollback(owner, id)));
  }
  finishSoon(connection, random(4));
  await settle(calls, connection);
  // Whatever is left open ends now.
  connection.hold = false;
  await settle([note(sessions.rollback(owner, id))], connection);
}

test(`${SCENARIOS} overlapping random scenarios leave nothing pinned`, async () => {
  const host = fakeHost({
    limits: {
      total: 8,
      perResource: 2,
      acquireTimeoutMs: 5,
      maxWaiting: 4,
      transactionTimeoutMs: 30_000,
      queryTimeoutMs: 60_000,
    },
  });
  const sessions = new SessionRegistry(host);
  const random = lcg(42);
  const seen: string[] = [];
  try {
    for (let round = 0; round < SCENARIOS; round += PARALLEL) {
      const batch = Array.from({ length: PARALLEL }, () =>
        scenario(host, sessions, `r${random(OWNERS)}`, random, seen),
      );
      await Promise.all(batch);
    }
    await sleep(20);
    for (const connection of host.created) connection.finish();
    await sleep(5);
    expect(
      seen.filter(
        (code) => NEVER_EXPECTED.has(code) || code === "THROWN" || code.includes("ROLLBACK") || code.startsWith("late"),
      ),
    ).toEqual([]);
    expect(sessions.stats()).toEqual({ open: 0, pinned: 0, waiting: 0, byResource: {} });
    // Nothing here alters a session or loses a connection: none is destroyed, none rolled back twice.
    expect(host.created.filter((connection) => connection.destroyed).length).toBe(0);
    const rollbacks = host.created.map((connection) => connection.sql().filter((sql) => sql === "ROLLBACK").length);
    expect(Math.max(...rollbacks)).toBeLessThanOrEqual(1);
    expect(host.busy()).toBe(0);
    // Every slot is free again: each resource opens its two sessions at once.
    for (let owner = 0; owner < OWNERS; owner += 1) {
      await sessions.begin(`r${owner}`, undefined);
      await sessions.begin(`r${owner}`, undefined);
    }
    expect(sessions.stats().open).toBe(OWNERS * 2);
  } finally {
    sessions.closeAll();
  }
}, 60_000);
