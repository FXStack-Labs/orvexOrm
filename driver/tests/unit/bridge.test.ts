// driver/tests/unit/bridge.test.ts

import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { droppedAnswers, unexpectedReporter, wrap } from "../../src/fivem/bridge";
import { DriverError } from "../../src/protocol/envelope";
import { CURRENT_RESOURCE, type FiveMShim, installFiveMShim } from "../support/fivem-shim";

let shim: FiveMShim;

beforeEach(() => {
  shim = installFiveMShim();
});

afterEach(() => {
  shim.uninstall();
});

describe("wrap: synchronous handlers", () => {
  test("returns a success envelope with the handler value", () => {
    const exported = wrap(() => ({ answer: 42 }));
    expect(exported()).toEqual({ ok: true, value: { answer: 42 } });
  });

  test("passes the bridge arguments through", () => {
    const exported = wrap((_context, left: unknown, right: unknown) => [left, right]);
    expect(exported("a", 2)).toEqual({ ok: true, value: ["a", 2] });
  });

  test("turns a DriverError thrown synchronously into its failure envelope", () => {
    const exported = wrap(() => {
      throw new DriverError("PARAMS_INVALID", "params[1] is a nested table", { index: 1 });
    });

    expect(exported()).toEqual({
      ok: false,
      error: { code: "PARAMS_INVALID", message: "params[1] is a nested table", retryable: false, index: 1 },
    });
  });

  test("hides the text of an unexpected synchronous throw", () => {
    const exported = wrap(() => {
      throw new Error("leaked secret-value");
    });

    const envelope = exported();
    expect(envelope).toMatchObject({ ok: false, error: { code: "INTERNAL_ERROR", retryable: false } });
    expect(JSON.stringify(envelope)).not.toContain("secret-value");
  });

  test("survives a thrown value that is not an Error", () => {
    const exported = wrap(() => {
      throw "plain string";
    });
    expect(exported()).toMatchObject({ ok: false, error: { code: "INTERNAL_ERROR" } });
  });
});

describe("wrap: asynchronous handlers", () => {
  test("resolves to a success envelope", async () => {
    const exported = wrap(async () => "done");
    await expect(exported()).resolves.toEqual({ ok: true, value: "done" });
  });

  test("never rejects: a rejected DriverError becomes its failure envelope", async () => {
    const exported = wrap(async () => {
      throw new DriverError("QUERY_TIMEOUT", "query timed out after 5000 ms", { retryable: true });
    });

    await expect(exported()).resolves.toEqual({
      ok: false,
      error: { code: "QUERY_TIMEOUT", message: "query timed out after 5000 ms", retryable: true },
    });
  });

  test("never rejects: an unexpected rejection becomes INTERNAL_ERROR", async () => {
    const exported = wrap(() => Promise.reject(new Error("socket secret-value")));

    const envelope = await exported();
    expect(envelope).toMatchObject({ ok: false, error: { code: "INTERNAL_ERROR" } });
    expect(JSON.stringify(envelope)).not.toContain("secret-value");
  });

  test("schedules a resource tick once the promise settles", async () => {
    await wrap(async () => 1)();
    await wrap(async () => {
      throw new Error("boom");
    })();

    expect(shim.scheduledTicks).toEqual([CURRENT_RESOURCE, CURRENT_RESOURCE]);
  });
});

describe("wrap: unexpected errors reach the console, not Lua", () => {
  test("an unexpected error or INTERNAL_ERROR goes to the reporter; another typed error does not", async () => {
    const reported: unknown[] = [];
    const report = (error: unknown) => {
      reported.push(error);
    };
    const thrown = new TypeError("secret-value");
    const internal = new DriverError("INTERNAL_ERROR", "unexpected session error", {}, thrown);
    const asynchronous = await wrap(() => Promise.reject(thrown), report)();
    const synchronous = wrap(() => {
      throw internal;
    }, report)();
    wrap(() => {
      throw new DriverError("QUERY_TIMEOUT", "query timed out after 5000 ms");
    }, report)();

    expect(reported).toEqual([thrown, internal]);
    expect(JSON.stringify([asynchronous, synchronous])).not.toContain("secret-value");
  });

  test("the console line names the type and the stack frames, never the message, at most once a minute", () => {
    const lines: string[] = [];
    let now = 0;
    const report = unexpectedReporter({ warn: () => undefined, error: (line) => lines.push(line) }, () => now);
    report(new TypeError('Received "secret-value"\nsecond line secret-value'));
    now = 59_999;
    report(new Error("dropped"));
    now = 60_000;
    report(new DriverError("INTERNAL_ERROR", "unexpected session error", {}, new RangeError("secret-value")));

    expect(lines).toHaveLength(2);
    expect(lines[0]).toContain("TypeError");
    expect(lines[0]).toMatch(/\n\s+at /);
    expect(lines[1]).toContain("RangeError");
    expect(lines.join("\n")).not.toContain("secret-value");
    expect(lines.join("\n")).not.toContain("dropped");
  });

  test("a message line shaped like a stack frame stays out of the console line", () => {
    const lines: string[] = [];
    const report = unexpectedReporter({ warn: () => undefined, error: (line) => lines.push(line) });
    report(new Error("bad row\n    at password=hunter2 (value echoed by a library)"));

    expect(lines).toHaveLength(1);
    expect(lines[0]).toMatch(/\n\s+at /);
    expect(lines[0]).not.toContain("hunter2");
  });

  test("the original stays out of the envelope and of the error's JSON", () => {
    const error = new DriverError("INTERNAL_ERROR", "unexpected session error", {}, new Error("secret-value"));
    expect(error.cause).toBeInstanceOf(Error);
    expect(JSON.stringify(error.toEnvelope())).not.toContain("secret-value");
    expect(JSON.stringify(error)).not.toContain("secret-value");
  });
});

describe("wrap: resource tick failure", () => {
  test("still resolves to the envelope when ScheduleResourceTick throws", async () => {
    shim.failResourceTick(new Error("native secret-value"));

    const success = await wrap(async () => "done")();
    const failure = await wrap(async () => {
      throw new DriverError("QUERY_TIMEOUT", "query timed out after 5000 ms", { retryable: true });
    })();

    expect(success).toEqual({ ok: true, value: "done" });
    expect(failure).toMatchObject({ ok: false, error: { code: "QUERY_TIMEOUT" } });
    expect(JSON.stringify([success, failure])).not.toContain("secret-value");
  });
});

describe("wrap: owner", () => {
  test("is the invoking resource when another resource calls the export", () => {
    shim.setInvokingResource("es_extended");
    const exported = wrap((context) => context.owner);
    expect(exported()).toEqual({ ok: true, value: "es_extended" });
  });

  test("falls back to the current resource when the call comes from orvexorm itself", () => {
    shim.setInvokingResource(null);
    const exported = wrap((context) => context.owner);
    expect(exported()).toEqual({ ok: true, value: CURRENT_RESOURCE });
  });

  test("falls back to the current resource when the invoking resource is empty", () => {
    shim.setInvokingResource("");
    const exported = wrap((context) => context.owner);
    expect(exported()).toEqual({ ok: true, value: CURRENT_RESOURCE });
  });

  test("is captured synchronously, before any await", async () => {
    shim.setInvokingResource("qb-core");
    const exported = wrap(async (context) => {
      await Promise.resolve();
      return context.owner;
    });

    const pending = exported();
    shim.setInvokingResource("someone_else");

    await expect(pending).resolves.toEqual({ ok: true, value: "qb-core" });
  });
});

describe("wrap: caller stopped before the answer", () => {
  test("the answer of a caller that stopped meanwhile is dropped (its function reference is gone)", async () => {
    shim.setInvokingResource("shop");
    let finish: () => void = () => undefined;
    const exported = wrap(() => new Promise<string>((resolve) => (finish = () => resolve("late"))));
    const pending = exported() as Promise<unknown>;
    shim.setResourceState("shop", "stopped");
    finish();
    const outcome = await Promise.race([pending, Bun.sleep(20).then(() => "never settled")]);
    expect(outcome).toBe("never settled");
  });

  test("a caller still started or starting gets its answer", async () => {
    for (const state of ["started", "starting", "uninitialized", "missing"]) {
      shim.setInvokingResource("shop");
      shim.setResourceState("shop", state);
      const exported = wrap(async () => "done");
      expect(await exported()).toEqual({ ok: true, value: "done" });
    }
  });

  test("a dropped answer still schedules the tick and is counted", async () => {
    shim.setInvokingResource("bank");
    const before = droppedAnswers();
    const ticks = shim.scheduledTicks.length;
    let finish: () => void = () => undefined;
    const exported = wrap(() => new Promise<string>((resolve) => (finish = () => resolve("late"))));
    const pending = exported() as Promise<unknown>;
    shim.setResourceState("bank", "stopping");
    finish();
    await Promise.race([pending, Bun.sleep(20)]);
    expect(shim.scheduledTicks.length).toBe(ticks + 1);
    expect(droppedAnswers()).toBe(before + 1);
  });
});
