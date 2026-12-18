// driver/tests/unit/fivem/server-shutdown.test.ts
// txAdmin announces the server shutdown with a local event any resource could raise: the
// driver logs one line, only for the event raised by txAdmin's resource `monitor`, with the
// work still in flight. It refuses nothing and closes nothing.

import { describe, expect, test } from "bun:test";
import {
  onServerShuttingDown,
  SERVER_SHUTTING_DOWN_EVENT,
  type ShutdownStatsSource,
} from "../../../src/fivem/server-shutdown";

function setup(
  invoking: () => string | null,
  pool: { busy: number; waiting: number } | null = { busy: 3, waiting: 2 },
) {
  const lines: string[] = [];
  const driver: ShutdownStatsSource = {
    stats: () => ({ pool, sessions: { open: 1 } }),
  };
  return { handle: onServerShuttingDown(driver, (line) => lines.push(line), invoking), lines };
}

describe("onServerShuttingDown", () => {
  test("listens to the txAdmin shutdown event", () => {
    expect(SERVER_SHUTTING_DOWN_EVENT).toBe("txAdmin:events:serverShuttingDown");
  });

  test("the event from txAdmin logs the delay and the work in flight", () => {
    const { handle, lines } = setup(() => "monitor");
    handle({ delay: 5000, author: "admin", message: "restart" });
    expect(lines).toEqual([
      "txAdmin announced the server shutdown in 5000 ms (connections in use: 3, waiting for a connection: 2, interactive transactions open: 1)",
    ]);
  });

  test("an event raised by another resource, or by no resource, logs nothing", () => {
    for (const invoking of ["evil", "", null]) {
      const { handle, lines } = setup(() => invoking);
      handle({ delay: 5000 });
      expect(lines).toEqual([]);
    }
  });

  test("a failing GetInvokingResource logs nothing", () => {
    const { handle, lines } = setup(() => {
      throw new Error("native failed");
    });
    handle({ delay: 5000 });
    expect(lines).toEqual([]);
  });

  test("a delay that is not a number is left out", () => {
    for (const payload of [undefined, null, "soon", { delay: "5000" }, { delay: -1 }, { delay: Number.NaN }]) {
      const { handle, lines } = setup(() => "monitor");
      handle(payload);
      expect(lines).toEqual([
        "txAdmin announced the server shutdown (connections in use: 3, waiting for a connection: 2, interactive transactions open: 1)",
      ]);
    }
  });

  test("without a pool (no valid configuration), no connection is in use or awaited", () => {
    const { handle, lines } = setup(() => "monitor", null);
    handle({ delay: 2000 });
    expect(lines).toEqual([
      "txAdmin announced the server shutdown in 2000 ms (connections in use: 0, waiting for a connection: 0, interactive transactions open: 1)",
    ]);
  });
});
