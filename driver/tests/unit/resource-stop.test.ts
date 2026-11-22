// driver/tests/unit/resource-stop.test.ts
// onResourceStop is a local event any server resource can raise with TriggerEvent: the
// handler acts only on the event FXServer raises itself (no invoking resource).

import { describe, expect, test } from "bun:test";
import { onResourceStop, type StoppableDriver } from "../../src/fivem/resource-stop";

function setup(invoking: () => string | null) {
  const calls: string[] = [];
  const driver: StoppableDriver = {
    shutdown: () => calls.push("shutdown"),
    releaseOwner: (owner) => calls.push(`release ${owner}`),
  };
  return { handle: onResourceStop(driver, "orvexorm", invoking), calls };
}

describe("onResourceStop", () => {
  test("the real stop of a consumer (raised by FXServer) releases its sessions", () => {
    for (const invoking of [null, ""]) {
      const { handle, calls } = setup(() => invoking);
      handle("shop");
      expect(calls).toEqual(["release shop"]);
    }
  });

  test("an event raised by another resource leaves the consumer's sessions alone", () => {
    const { handle, calls } = setup(() => "evil");
    handle("shop");
    expect(calls).toEqual([]);
  });

  test("the real stop of orvexorm shuts the driver down", () => {
    const { handle, calls } = setup(() => null);
    handle("orvexorm");
    expect(calls).toEqual(["shutdown"]);
  });

  test("a stop of orvexorm raised by another resource leaves the driver running", () => {
    const { handle, calls } = setup(() => "evil");
    handle("orvexorm");
    expect(calls).toEqual([]);
  });

  test("a payload that is not a resource name is ignored", () => {
    const { handle, calls } = setup(() => null);
    handle(42);
    handle(undefined);
    expect(calls).toEqual([]);
  });

  test("a failing GetInvokingResource: a consumer is left alone, orvexorm still shuts down", () => {
    const { handle, calls } = setup(() => {
      throw new Error("native failed");
    });
    handle("shop");
    handle("orvexorm");
    expect(calls).toEqual(["shutdown"]);
  });
});
