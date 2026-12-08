// driver/tests/unit/mysql/commands.test.ts
// An exception that is not a DriverError inside a command (a bug) leaves the stream unknown:
// the channel is aborted with INTERNAL_ERROR, whose message never repeats the exception text,
// and the original is kept as its cause for the console line of the bridge.

import { describe, expect, test } from "bun:test";
import type { PacketChannel } from "../../../src/mysql/channel";
import { runText } from "../../../src/mysql/commands";
import { DriverError } from "../../../src/protocol/envelope";

describe("runText: an unexpected exception", () => {
  test("is INTERNAL_ERROR with the original as cause, and the channel is aborted", async () => {
    const original = new TypeError("secret-value");
    const aborts: DriverError[] = [];
    const channel = {
      beginCommand: () => undefined,
      endCommand: () => undefined,
      write: () => Promise.reject(original),
      abort: (error: DriverError) => aborts.push(error),
    } as unknown as PacketChannel;
    const settings = { timezone: "utc" } as const;
    const limits = { maxRows: 10, maxResultBytes: 1024 };
    let caught: unknown;
    try {
      await runText({ channel, settings, limits }, "DO 1");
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
