// driver/tests/unit/resource-stop.test.ts
// onResourceStop is a local event any server resource can raise with TriggerEvent. FXServer
// raises the real one with no invoking resource from the console, but under the name of the
// script that called StopResource or ExecuteCommand("stop ...") (seen on FXServer 38435): such
// a stop counts once the resource is no longer started, or once it starts again (restart).

import { describe, expect, test } from "bun:test";
import { resourceStopHandlers, type StopNatives, type StoppableDriver } from "../../src/fivem/resource-stop";

function setup(invoking: () => string | null, state: (resource: string) => string = () => "started") {
  const calls: string[] = [];
  const timers: Array<{ ms: number; fn: () => void }> = [];
  let marks = 0;
  const driver: StoppableDriver = {
    shutdown: () => calls.push("shutdown"),
    releaseOwner: (owner) => calls.push(`release ${owner}`),
    markOwnerStop: (owner) => {
      marks += 1;
      calls.push(`mark ${owner}`);
      return { owner, generation: marks };
    },
    releaseMarked: (mark) => calls.push(`release ${mark.owner} up to ${mark.generation}`),
  };
  const natives: StopNatives = {
    readInvoking: invoking,
    readState: (resource) => state(resource),
    later: (ms, fn) => timers.push({ ms, fn }),
  };
  const { onStop, onStart } = resourceStopHandlers(driver, "orvexorm", natives);
  const runTimers = () => {
    for (const timer of timers.splice(0)) timer.fn();
  };
  return { onStop, onStart, calls, runTimers };
}

describe("onResourceStop raised by FXServer", () => {
  test("the stop of a consumer releases its sessions at once", () => {
    for (const invoking of [null, ""]) {
      const { onStop, calls } = setup(() => invoking);
      onStop("shop");
      expect(calls).toEqual(["release shop"]);
    }
  });

  test("the stop of orvexorm shuts the driver down", () => {
    const { onStop, calls } = setup(() => null);
    onStop("orvexorm");
    expect(calls).toEqual(["shutdown"]);
  });

  test("a payload that is not a resource name is ignored", () => {
    const { onStop, onStart, calls } = setup(() => null);
    onStop(42);
    onStop(undefined);
    onStart(42);
    expect(calls).toEqual([]);
  });
});

describe("onResourceStop raised by a script", () => {
  test("a consumer stopped by a script (state stopped on the next tick) loses only the sessions it held", () => {
    let state = "started"; // still started while the event runs
    const { onStop, calls, runTimers } = setup(
      () => "admin_menu",
      () => state,
    );
    onStop("shop");
    expect(calls).toEqual(["mark shop"]);
    state = "stopped";
    runTimers();
    expect(calls).toEqual(["mark shop", "release shop up to 1"]);
  });

  test("a consumer restarted by a script: its old sessions are released at the start", () => {
    const { onStop, onStart, calls, runTimers } = setup(() => "admin_menu");
    onStop("shop");
    onStart("shop");
    runTimers();
    expect(calls).toEqual(["mark shop", "release shop up to 1"]);
  });

  test("a TriggerEvent stop (the resource keeps running) releases nothing", () => {
    const { onStop, onStart, calls, runTimers } = setup(() => "evil");
    onStop("shop");
    runTimers();
    runTimers();
    onStart("shop"); // a later, unrelated start
    expect(calls).toEqual(["mark shop"]);
  });

  test("a stop of orvexorm raised by a script leaves the driver running (FXServer closes its sockets)", () => {
    const { onStop, calls, runTimers } = setup(
      () => "evil",
      () => "stopped",
    );
    onStop("orvexorm");
    runTimers();
    expect(calls).toEqual([]);
  });

  test("a failing GetInvokingResource: a consumer is left alone, orvexorm still shuts down", () => {
    const { onStop, calls, runTimers } = setup(() => {
      throw new Error("native failed");
    });
    onStop("shop");
    onStop("orvexorm");
    runTimers();
    expect(calls).toEqual(["shutdown"]);
  });

  test("a failing GetResourceState does not confirm the stop", () => {
    const { onStop, calls, runTimers } = setup(
      () => "admin_menu",
      () => {
        throw new Error("native failed");
      },
    );
    onStop("shop");
    runTimers();
    expect(calls).toEqual(["mark shop"]);
  });
});
