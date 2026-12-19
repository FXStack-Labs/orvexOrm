// driver/tests/unit/observe.test.ts
// Observer latency (J12 review): one Latency per call kind, so a slow ping or a session
// waiting for a lease never shows up as query time; commit and rollback are not timed.

import { describe, expect, test } from "bun:test";
import { MAX_TIMED_RESOURCES, Observer, SampleRing } from "../../src/observe";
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

describe("Observer recent latency and peaks (A-19)", () => {
  test("p50, p95, p99 and max over the last minute, older calls left out", async () => {
    let now = 0;
    const observer = new Observer(() => now);
    const call = (ms: number) => async () => {
      now += ms;
    };
    await observer.track("queries", "res", call(8000));
    now = 120_000;
    for (let ms = 1; ms <= 100; ms += 1) await observer.track("queries", "res", call(ms));
    const { queries } = observer.latency();
    expect(queries.maxMs).toBe(8000);
    expect(queries.recent).toEqual({ windowMs: 60_000, count: 100, p50Ms: 50, p95Ms: 95, p99Ms: 99, maxMs: 100 });
  });

  test("nearest rank rounds the rank up: on 10 calls, p95 and p99 are the slowest", async () => {
    let now = 0;
    const observer = new Observer(() => now);
    for (let ms = 1; ms <= 10; ms += 1) {
      await observer.track("queries", "res", async () => {
        now += ms;
      });
    }
    expect(observer.latency().queries.recent).toEqual({
      windowMs: 60_000,
      count: 10,
      p50Ms: 5,
      p95Ms: 10,
      p99Ms: 10,
      maxMs: 10,
    });
  });

  test("no call in the window: zeros", () => {
    expect(new Observer(() => 0).latency().pings.recent).toEqual({
      windowMs: 60_000,
      count: 0,
      p50Ms: 0,
      p95Ms: 0,
      p99Ms: 0,
      maxMs: 0,
    });
  });

  test("resetPeaks clears peakMs and the window, not the totals", async () => {
    let now = 0;
    const observer = new Observer(() => now);
    await observer.track("queries", "res", async () => {
      now += 8000;
    });
    expect(observer.latency().queries.peakMs).toBe(8000);
    observer.resetPeaks();
    await observer.track("queries", "res", async () => {
      now += 3;
    });
    const { queries } = observer.latency();
    expect(queries).toMatchObject({ count: 2, totalMs: 8003, maxMs: 8000, peakMs: 3 });
    expect(queries.recent.count).toBe(1);
  });
});

describe("Observer latency", () => {
  test("each kind keeps its own count, total and max", async () => {
    const { observer, call } = clocked();
    await observer.track("queries", "res", call(4));
    await observer.track("queries", "res", call(6));
    await observer.track("batches", "res", call(10));
    await observer.track("pings", null, call(900));
    await observer.track("sessions", "res", call(2500));
    expect(observer.latency()).toMatchObject({
      queries: { count: 2, totalMs: 10, maxMs: 6 },
      batches: { count: 1, totalMs: 10, maxMs: 10 },
      pings: { count: 1, totalMs: 900, maxMs: 900 },
      sessions: { count: 1, totalMs: 2500, maxMs: 2500 },
    });
  });

  test("a failed call is timed under its kind", async () => {
    const { observer, call } = clocked();
    await expect(observer.track("queries", "res", call(7, true))).rejects.toBeInstanceOf(DriverError);
    expect(observer.latency().queries).toMatchObject({ count: 1, totalMs: 7, maxMs: 7 });
  });

  test("commit and rollback (kind null) are not timed", async () => {
    const { observer, call } = clocked();
    await observer.track(null, "res", call(50));
    const latency = observer.latency();
    for (const kind of ["queries", "batches", "pings", "sessions"] as const) {
      expect(latency[kind]).toMatchObject({ count: 0, totalMs: 0, maxMs: 0, peakMs: 0 });
    }
  });
});

describe("SampleRing (G2 review)", () => {
  test("keeps the latest `capacity` samples, overwriting the oldest in place", () => {
    const ring = new SampleRing(3);
    for (let ms = 1; ms <= 5; ms += 1) ring.push({ at: ms, ms });
    expect(
      ring
        .values()
        .map((sample) => sample.ms)
        .sort(),
    ).toEqual([3, 4, 5]);
  });

  test("values() is a copy: changing it does not touch the ring", () => {
    const ring = new SampleRing(2);
    ring.push({ at: 0, ms: 1 });
    ring.values().pop();
    expect(ring.values()).toHaveLength(1);
  });
});

describe("Observer failure hook", () => {
  test("hands the code of every failed call to onFailure, and nothing for successes", async () => {
    const codes: string[] = [];
    const observer = new Observer(
      () => 0,
      (code) => codes.push(code),
    );
    await observer.track("queries", "res", async () => 1);
    await expect(
      observer.track("queries", "res", async () => {
        throw new DriverError("POOL_TIMEOUT", "no connection");
      }),
    ).rejects.toThrow("no connection");
    await expect(
      observer.track(null, "res", async () => {
        throw new Error("boom");
      }),
    ).rejects.toThrow("boom");
    expect(codes).toEqual(["POOL_TIMEOUT", "INTERNAL_ERROR"]);
  });
});

describe("Observer latency by resource", () => {
  test("count, total, max and the p95 of the last minute, per resource", async () => {
    let now = 0;
    const observer = new Observer(() => now);
    const call = (ms: number) => async () => {
      now += ms;
    };
    await observer.track("queries", "shop", call(9000));
    now = 120_000;
    for (let ms = 1; ms <= 20; ms += 1) await observer.track("queries", "shop", call(ms));
    await observer.track("batches", "bank", call(40));
    await observer.track("sessions", "bank", call(60));
    expect(observer.latencyByResource()).toEqual({
      shop: { count: 21, totalMs: 9210, maxMs: 9000, recentP95Ms: 19 },
      bank: { count: 2, totalMs: 100, maxMs: 60, recentP95Ms: 60 },
    });
  });

  test("failed calls count; commit, rollback and pings (no owner or no kind) do not", async () => {
    const { observer, call } = clocked();
    await expect(observer.track("queries", "shop", call(7, true))).rejects.toBeInstanceOf(DriverError);
    await observer.track(null, "shop", call(50));
    await observer.track("pings", null, call(900));
    expect(observer.latencyByResource()).toEqual({ shop: { count: 1, totalMs: 7, maxMs: 7, recentP95Ms: 7 } });
  });

  test("resetPeaks clears every resource", async () => {
    const { observer, call } = clocked();
    await observer.track("queries", "shop", call(5));
    observer.resetPeaks();
    expect(observer.latencyByResource()).toEqual({});
    await observer.track("queries", "shop", call(3));
    expect(observer.latencyByResource()).toEqual({ shop: { count: 1, totalMs: 3, maxMs: 3, recentP95Ms: 3 } });
  });

  test("forgetResource drops one resource and keeps the others", async () => {
    const { observer, call } = clocked();
    await observer.track("queries", "shop", call(5));
    await observer.track("queries", "bank", call(6));
    observer.forgetResource("shop");
    expect(Object.keys(observer.latencyByResource())).toEqual(["bank"]);
    expect(observer.callsByResource()).toEqual({ shop: 1, bank: 1 });
  });

  test("a call still running when its resource stops does not bring the entry back", async () => {
    const { observer, call } = clocked();
    let finish: () => void = () => undefined;
    const pending = observer.track("queries", "shop", () => new Promise<void>((resolve) => (finish = resolve)));
    observer.forgetResource("shop");
    finish();
    await pending;
    expect(observer.latencyByResource()).toEqual({});
    await observer.track("queries", "shop", call(4));
    expect(observer.latencyByResource()).toEqual({ shop: { count: 1, totalMs: 4, maxMs: 4, recentP95Ms: 4 } });
  });

  test("a call of the stopped instance that ends after the restarted one called is not timed", async () => {
    const { observer, call } = clocked();
    let finish: () => void = () => undefined;
    const pending = observer.track("queries", "shop", () => new Promise<void>((resolve) => (finish = resolve)));
    observer.forgetResource("shop");
    await observer.track("queries", "shop", call(4));
    finish();
    await pending;
    expect(observer.latencyByResource()).toEqual({ shop: { count: 1, totalMs: 4, maxMs: 4, recentP95Ms: 4 } });
  });

  test("a reset does not let a call of a stopped instance be timed", async () => {
    const { observer, call } = clocked();
    let finish: () => void = () => undefined;
    const pending = observer.track("queries", "shop", () => new Promise<void>((resolve) => (finish = resolve)));
    observer.forgetResource("shop");
    observer.resetPeaks();
    await observer.track("queries", "shop", call(4));
    finish();
    await pending;
    expect(observer.latencyByResource()).toEqual({ shop: { count: 1, totalMs: 4, maxMs: 4, recentP95Ms: 4 } });
  });

  test("memory stays bounded: at most MAX_TIMED_RESOURCES resources are timed", async () => {
    const { observer, call } = clocked();
    for (let index = 0; index <= MAX_TIMED_RESOURCES; index += 1) {
      await observer.track("queries", `res_${index}`, call(1));
    }
    const timed = observer.latencyByResource();
    expect(Object.keys(timed)).toHaveLength(MAX_TIMED_RESOURCES);
    expect(timed[`res_${MAX_TIMED_RESOURCES}`]).toBeUndefined();
    observer.forgetResource("res_0");
    await observer.track("queries", `res_${MAX_TIMED_RESOURCES}`, call(1));
    expect(observer.latencyByResource()[`res_${MAX_TIMED_RESOURCES}`]).toMatchObject({ count: 1 });
  });
});
