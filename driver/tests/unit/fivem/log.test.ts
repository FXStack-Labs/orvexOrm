// driver/tests/unit/fivem/log.test.ts
// The console sink: warnings and errors reach console.warn / console.error with the prefix.

import { afterEach, expect, spyOn, test } from "bun:test";
import { consoleLogger } from "../../../src/fivem/log";

const spies: Array<{ mockRestore(): void }> = [];

afterEach(() => {
  for (const spy of spies.splice(0)) spy.mockRestore();
});

test("warn and error go to the matching console method, prefixed", () => {
  const warn = spyOn(console, "warn").mockImplementation(() => undefined);
  const error = spyOn(console, "error").mockImplementation(() => undefined);
  spies.push(warn, error);
  consoleLogger.warn("pool waiting");
  consoleLogger.error("config refused");
  expect(warn).toHaveBeenCalledWith("[OrvexORM] pool waiting");
  expect(error).toHaveBeenCalledWith("[OrvexORM] config refused");
});
