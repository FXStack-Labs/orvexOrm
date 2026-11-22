// driver/tests/unit/observe.test.ts
// Observer latency (J12 review): one Latency per call kind, so a slow ping or a session
// waiting for a lease never shows up as query time; commit and rollback are not timed.

import { describe, expect, test } from "bun:test";
import { Observer } from "../../src/observe";
import { DriverError } from "../../src/protocol/envelope";

/** Clock that `run` advances by `ms` before answering. */
function clocked() {
  let now = 0;
  const observer = new Observer(() => now);
  const call =
    (ms: number, fail = false) =>
    async () => {
      now += ms;
      if (fail) throw new DriverError("QUERY_TIMEOUT", "timed out");
      return ms;
    };
  return { observer, call };
}

describe("Observer latency", () => {
  test("each kind keeps its own count, total and max", async () => {
    const { observer, call } = clocked();
    await observer.track("queries", "res", call(4));
    await observer.track("queries", "res", call(6));
    await observer.track("batches", "res", call(10));
    await observer.track("pings", null, call(900));
    await observer.track("sessions", "res", call(2500));
    expect(observer.latency()).toEqual({
      queries: { count: 2, totalMs: 10, maxMs: 6 },
      batches: { count: 1, totalMs: 10, maxMs: 10 },
      pings: { count: 1, totalMs: 900, maxMs: 900 },
      sessions: { count: 1, totalMs: 2500, maxMs: 2500 },
    });
  });

  test("a failed call is timed under its kind", async () => {
    const { observer, call } = clocked();
    await expect(observer.track("queries", "res", call(7, true))).rejects.toBeInstanceOf(DriverError);
    expect(observer.latency().queries).toEqual({ count: 1, totalMs: 7, maxMs: 7 });
  });

  test("commit and rollback (kind null) are not timed", async () => {
    const { observer, call } = clocked();
    await observer.track(null, "res", call(50));
    const latency = observer.latency();
    for (const kind of ["queries", "batches", "pings", "sessions"] as const) {
      expect(latency[kind]).toEqual({ count: 0, totalMs: 0, maxMs: 0 });
    }
  });
});
