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

function subject(invoker: () => string | null = () => null, now?: () => number) {
  const connector = fakeDriverConnector();
  connector.handler = () => OK_RESULT;
  driver = new Driver(
    loadDriverConfig((name) => (name === "orvex_connection_string" ? URL : "")),
    { connector: connector.open, logger: { warn: () => undefined, error: () => undefined }, ...(now ? { now } : {}) },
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

  test("names the game on the first line", () => {
    const connector = fakeDriverConnector();
    driver = new Driver(
      loadDriverConfig((name) => (name === "orvex_connection_string" ? URL : "")),
      { connector: connector.open, logger: { warn: () => undefined, error: () => undefined }, game: "rdr3" },
    );
    const printed: string[] = [];
    statusCommand(driver, (line) => printed.push(line))(CONSOLE, ["status"]);
    expect(printed[0]).toMatch(/^version \S+, mysql, game rdr3$/);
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

  test("lists the 10 resources with the most database time; equal time, most calls first", async () => {
    // Fixed clock: every call takes 0 ms, so only the call count orders them.
    const { driver: current, printed, run } = subject(undefined, () => 0);
    for (let index = 1; index <= 12; index += 1) {
      for (let call = 0; call < index; call += 1) {
        await current.query(`res_${index}`, "SELECT 1", [], 0, undefined);
      }
    }
    run(CONSOLE, ["status"]);
    const lines = printed.filter((line) => line.startsWith("    res_"));
    expect(lines).toHaveLength(10);
    expect(lines[0]).toMatch(/^ {4}res_12: 12 calls, total \d+ ms, max \d+ ms, p95 last 60 s \d+ ms$/);
    expect(printed.join("\n")).toContain("database time by resource (top 10 of 12)");
    expect(printed.join("\n")).not.toContain("    res_1:");
  });

  test("more database time comes first, even with fewer calls", async () => {
    let clock = 0;
    let step = 0;
    const stepped = () => {
      clock += step;
      return clock;
    };
    const { driver: current, printed, run } = subject(undefined, stepped);
    step = 50;
    await current.query("res_slow", "SELECT 1", [], 0, undefined);
    step = 1;
    for (let call = 0; call < 5; call += 1) await current.query("res_busy", "SELECT 1", [], 0, undefined);
    step = 0;
    run(CONSOLE, ["status"]);
    const lines = printed.filter((line) => line.startsWith("    res_"));
    expect(lines.map((line) => line.trim().split(":")[0])).toEqual(["res_slow", "res_busy"]);
    expect(lines[0]).toContain("1 calls");
  });

  test("reset also clears the time by resource", async () => {
    const { driver: current, run } = subject();
    await current.query("res", "SELECT 1", [], 0, undefined);
    expect(Object.keys(current.stats().resourceLatency)).toEqual(["res"]);
    run(CONSOLE, ["reset"]);
    expect(current.stats().resourceLatency).toEqual({});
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

describe("orvexorm debug (convar orvex_debug)", () => {
  function debugSubject(initial = "", invoker: () => string | null = () => null) {
    const connector = fakeDriverConnector();
    driver = new Driver(
      loadDriverConfig((name) => (name === "orvex_connection_string" ? URL : "")),
      { connector: connector.open, logger: { warn: () => undefined, error: () => undefined } },
    );
    const convar = { value: initial, writes: 0 };
    const printed: string[] = [];
    const run = statusCommand(driver, (line) => printed.push(line), invoker, {
      read: () => convar.value,
      write: (value) => {
        convar.value = value;
        convar.writes += 1;
      },
    });
    return { convar, printed, run };
  }

  test("without arguments, prints the current value", () => {
    const { printed, run } = debugSubject("esx_core,my_shop");
    run(CONSOLE, ["debug"]);
    expect(printed.join("\n")).toContain("orvex_debug: esx_core,my_shop");
  });

  test("an empty convar says the code decides", () => {
    const { printed, run } = debugSubject("");
    run(CONSOLE, ["debug"]);
    expect(printed.join("\n")).toContain("ORM.debug");
  });

  test("add starts a list, then appends to it", () => {
    const { convar, run } = debugSubject("");
    run(CONSOLE, ["debug", "add", "esx_core"]);
    expect(convar.value).toBe("esx_core");
    run(CONSOLE, ["debug", "add", "my_shop"]);
    expect(convar.value).toBe("esx_core,my_shop");
  });

  test("add replaces false, and leaves true alone", () => {
    const off = debugSubject("false");
    off.run(CONSOLE, ["debug", "add", "my_shop"]);
    expect(off.convar.value).toBe("my_shop");
    const on = debugSubject("true");
    on.run(CONSOLE, ["debug", "add", "my_shop"]);
    expect(on.convar.writes).toBe(0);
    expect(on.printed.join("\n")).toContain("every resource");
  });

  test("add of a name already listed writes nothing", () => {
    const { convar, run } = debugSubject(" esx_core , my_shop ");
    run(CONSOLE, ["debug", "add", "my_shop"]);
    expect(convar.writes).toBe(0);
  });

  test("remove takes the name out; the last one empties the convar (the code decides again)", () => {
    const { convar, run } = debugSubject("esx_core,my_shop");
    run(CONSOLE, ["debug", "remove", "esx_core"]);
    expect(convar.value).toBe("my_shop");
    run(CONSOLE, ["debug", "remove", "my_shop"]);
    expect(convar.value).toBe("");
  });

  test("remove from true writes nothing and says why", () => {
    const { convar, printed, run } = debugSubject("TRUE");
    run(CONSOLE, ["debug", "remove", "my_shop"]);
    expect(convar.writes).toBe(0);
    expect(printed.join("\n")).toContain("every resource");
  });

  test("clear empties the convar", () => {
    const { convar, run } = debugSubject("esx_core");
    run(CONSOLE, ["debug", "clear"]);
    expect(convar.value).toBe("");
  });

  test("a change names the resource that ran it, or the console", () => {
    const byResource = debugSubject("", () => "res_other");
    byResource.run(CONSOLE, ["debug", "add", "my_shop"]);
    expect(byResource.printed.join("\n")).toContain("by resource res_other");
    const byConsole = debugSubject("");
    byConsole.run(CONSOLE, ["debug", "add", "my_shop"]);
    expect(byConsole.printed.join("\n")).toContain("from the console");
  });

  test("refuses a missing name, a name with a comma and a name that reads as a switch", () => {
    for (const args of [
      ["debug", "add"],
      ["debug", "add", "a,b"],
      ["debug", "add", "true"],
      ["debug", "remove", "0"],
    ]) {
      const { convar, printed, run } = debugSubject("esx_core");
      run(CONSOLE, args);
      expect(convar.writes).toBe(0);
      expect(printed.join("\n")).toContain("usage");
    }
  });

  test("an unknown debug action prints the usage", () => {
    const { convar, printed, run } = debugSubject("");
    run(CONSOLE, ["debug", "nope"]);
    expect(convar.writes).toBe(0);
    expect(printed.join("\n")).toContain("orvexorm debug");
  });

  test("a player (source > 0) changes nothing", () => {
    const { convar, printed, run } = debugSubject("");
    run(12, ["debug", "add", "my_shop"]);
    expect(convar.writes).toBe(0);
    expect(printed).toEqual([]);
  });
});
