// driver/tests/unit/postgres/extended-query.test.ts
// An exception that is not a DriverError inside a command (a bug) leaves the stream unknown:
// the channel is aborted with INTERNAL_ERROR, whose message never repeats the exception text,
// and the original is kept as its cause for the console line of the bridge.

import { describe, expect, test } from "bun:test";
import type { PgChannel } from "../../../src/postgres/channel";
import { runExtended } from "../../../src/postgres/extended-query";
import { DriverError } from "../../../src/protocol/envelope";

describe("runExtended: an unexpected exception", () => {
  test("is INTERNAL_ERROR with the original as cause, and the channel is aborted", async () => {
    const original = new TypeError("secret-value");
    const aborts: DriverError[] = [];
    const channel = {
      beginCommand: () => undefined,
      endCommand: () => undefined,
      write: () => Promise.reject(original),
      abort: (error: DriverError) => aborts.push(error),
    } as unknown as PgChannel;
    let caught: unknown;
    try {
      await runExtended(channel, "SELECT 1", [], { maxRows: 10, maxResultBytes: 1024 }, { timezone: "utc" });
    } catch (error) {
      caught = error;
    }
    expect(caught).toBeInstanceOf(DriverError);
    expect(caught).toMatchObject({ code: "INTERNAL_ERROR" });
    expect(String((caught as Error).message)).not.toContain("secret-value");
    expect((caught as Error).cause).toBe(original);
    expect(aborts).toEqual([caught as DriverError]);
  });
});
