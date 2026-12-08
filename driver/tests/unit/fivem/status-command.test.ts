// driver/tests/unit/fivem/status-command.test.ts
// Console command `orvexorm status` (A-19): prints info() and stats() for an incident, from
// the server console only, and never the host, the user, the password or a param.

import { afterEach, describe, expect, test } from "bun:test";
import { loadDriverConfig } from "../../../src/config/load";
import { Driver } from "../../../src/driver";
import { statusCommand } from "../../../src/fivem/status-command";
import { fakeDriverConnector, OK_RESULT } from "../../support/fake-pool-connection";

const URL = "mysql://s3ntinel_user:S3ntinel-Pa55@db-s3ntinel.example:3306/s3ntinel_db?sslmode=require";
const CONSOLE = 0;

let driver: Driver | undefined;

afterEach(() => {
  driver?.shutdown();
  driver = undefined;
});

function subject(invoker: () => string | null = () => null) {
  const connector = fakeDriverConnector();
  connector.handler = () => OK_RESULT;
  driver = new Driver(
    loadDriverConfig((name) => (name === "orvex_connection_string" ? URL : "")),
    { connector: connector.open, logger: { warn: () => undefined, error: () => undefined } },
  );
  driver.start();
  const printed: string[] = [];
  return { driver, printed, run: statusCommand(driver, (line) => printed.push(line), invoker) };
}

describe("orvexorm status", () => {
  test("prints the version, the pool, the counters, the latency percentiles and the errors", async () => {
    const { driver: current, printed, run } = subject();
    await current.query("res_sentinel", "SELECT ? AS v", ["S3ntinel-param"], 1, undefined);
    run(CONSOLE, ["status"]);
    const text = printed.join("\n");
    expect(text).toContain("version");
    expect(text).toContain("pool");
    expect(text).toContain("breaker=closed");
    expect(text).toContain("p95");
    expect(text).toContain("res_sentinel");
    expect(text).toContain("largeResults");
    expect(text).toContain("counters: queries=1,");
    expect(text).toContain("errors: none");
  });

  test("never prints the host, the user, the password, the database or a param", async () => {
    const { driver: current, printed, run } = subject();
    await current.query("res", "SELECT ? AS v", ["S3ntinel-param"], 1, undefined);
    run(CONSOLE, ["status"]);
    const text = printed.join("\n").toLowerCase();
    expect(text).not.toContain("s3ntinel");
  });

  test("status reset clears the peaks", async () => {
    const { driver: current, printed, run } = subject();
    await current.query("res", "SELECT 1", [], 0, undefined);
    expect(current.stats().latency.queries.recent.count).toBe(1);
    run(CONSOLE, ["reset"]);
    expect(printed.join("\n")).toContain("reset");
    expect(current.stats().latency.queries.recent.count).toBe(0);
  });

  test("reset names the resource that ran it (ExecuteCommand also runs with source 0)", () => {
    const { printed, run } = subject(() => "res_other");
    run(CONSOLE, ["reset"]);
    expect(printed.join("\n")).toContain("by resource res_other");
  });

  test("reset typed in the console says so", () => {
    const { printed, run } = subject(() => null);
    run(CONSOLE, ["reset"]);
    expect(printed.join("\n")).toContain("from the console");
  });

  test("a player (source > 0) gets nothing", () => {
    const { printed, run } = subject();
    run(12, ["status"]);
    expect(printed).toEqual([]);
  });

  test("an unknown sub-command prints the usage", () => {
    const { printed, run } = subject();
    run(CONSOLE, ["nope"]);
    expect(printed.join("\n")).toContain("orvexorm status");
  });
});
