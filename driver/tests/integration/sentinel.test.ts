// driver/tests/integration/sentinel.test.ts
// Sentinel search (plan 2.0, J12): the driver, run as the exports run it on real servers,
// logs and answers failures (refused password, unique violation, timeout, large result)
// without the password or a param in any log line or error message. Only dbMessage, never
// logged, may hold the server's text.

import { afterEach, beforeAll, describe, expect, test } from "bun:test";
import { loadDriverConfig } from "../../src/config/load";
import { Driver } from "../../src/driver";
import type { Logger } from "../../src/fivem/log";
import { DriverError } from "../../src/protocol/envelope";
import { assertPgServersUp, PG_SERVERS, pgLocalUrl, SCRAM } from "./pg-servers";
import { assertServersUp, DOCKER_DIR, localUrl, MYSQL84, SHA2 } from "./servers";

const PARAM_SENTINEL = "s3ntinel-param-4f2a";
const WRONG_PASSWORD = "s3ntinel-wrong-pa55";
const TABLE = "orvex_sentinel";

type Target = {
  readonly name: string;
  readonly url: (password?: string) => string;
  readonly password: string;
  /** MySQL quotes the duplicate value in its message; PostgreSQL keeps it in a detail the driver drops. */
  readonly messageQuotesValue: boolean;
};

const POSTGRES17 = PG_SERVERS.find((server) => server.service === "postgres17");
if (POSTGRES17 === undefined) throw new Error("postgres17 is not a test server");

const TARGETS: readonly Target[] = [
  {
    name: "MySQL 8.4",
    url: (password = SHA2.password) => localUrl(MYSQL84, { ...SHA2, password }, "connectTimeout=2000"),
    password: SHA2.password,
    messageQuotesValue: true,
  },
  {
    name: "PostgreSQL 17",
    url: (password = SCRAM.password) => pgLocalUrl(POSTGRES17, { ...SCRAM, password }, "connectTimeout=2000"),
    password: SCRAM.password,
    messageQuotesValue: false,
  },
];

beforeAll(async () => {
  await assertServersUp();
  await assertPgServersUp();
});

const drivers: Driver[] = [];

afterEach(() => {
  for (const driver of drivers.splice(0)) driver.shutdown();
});

function startDriver(url: string, lines: string[]): Driver {
  const values: Record<string, string> = { orvex_connection_string: url, orvex_boot_wait_ms: "0" };
  const logger: Logger = { warn: (line) => lines.push(line), error: (line) => lines.push(line) };
  const driver = new Driver(
    loadDriverConfig((name) => values[name] ?? ""),
    { logger, resourceDir: DOCKER_DIR },
  );
  driver.start();
  drivers.push(driver);
  return driver;
}

async function failureOf(promise: Promise<unknown>): Promise<DriverError> {
  try {
    await promise;
  } catch (error) {
    if (error instanceof DriverError) return error;
    throw error;
  }
  throw new Error("expected a failure");
}

function expectClean(text: string, ...secrets: string[]): void {
  for (const secret of secrets) expect(text).not.toContain(secret);
}

describe.each(TARGETS)("$name", (target) => {
  test("a refused password is never logged nor answered", async () => {
    const lines: string[] = [];
    const driver = startDriver(target.url(WRONG_PASSWORD), lines);
    const failures = await Promise.all([1, 2, 3, 4].map(() => failureOf(driver.ping())));
    expect(failures.map((failure) => failure.code)).toContain("AUTH_FAILED");
    expect(lines.length).toBeGreaterThan(0);
    expectClean([...lines, ...failures.map((failure) => failure.message)].join("\n"), WRONG_PASSWORD);
  });

  test("failing queries keep their params out of the logs and the messages", async () => {
    const lines: string[] = [];
    const driver = startDriver(target.url(), lines);
    await driver.query("res", `DROP TABLE IF EXISTS ${TABLE}`, [], 0, undefined);
    await driver.query("res", `CREATE TABLE ${TABLE} (v VARCHAR(64) PRIMARY KEY)`, [], 0, undefined);
    try {
      await driver.query("res", `INSERT INTO ${TABLE} (v) VALUES (?)`, [PARAM_SENTINEL], 1, undefined);
      const duplicate = await failureOf(
        driver.query("res", `INSERT INTO ${TABLE} (v) VALUES (?)`, [PARAM_SENTINEL], 1, undefined),
      );
      expect(duplicate.code).toBe("UNIQUE_VIOLATION");
      // Where the server text holds the value, the test would see it leak.
      if (target.messageQuotesValue) expect(duplicate.details.dbMessage ?? "").toContain(PARAM_SENTINEL);
      const sleep = target.name.startsWith("MySQL")
        ? "SELECT SLEEP(?) AS s, ? AS v"
        : "SELECT pg_sleep(?), ?::text AS v";
      const timeout = await failureOf(driver.query("res", sleep, [3, PARAM_SENTINEL], 2, { timeoutMs: 300 }));
      expect(timeout.code).toBe("QUERY_TIMEOUT");
      const missing = await failureOf(
        driver.query("res", "SELECT * FROM orvex_missing_table WHERE v = ?", [PARAM_SENTINEL], 1, undefined),
      );
      expect(missing.code).toBe("UNDEFINED_TABLE");
      const messages = [duplicate, timeout, missing].map((failure) => `${failure.code} ${failure.message}`);
      expectClean([...lines, ...messages, JSON.stringify(driver.stats())].join("\n"), PARAM_SENTINEL, target.password);
    } finally {
      await driver.query("res", `DROP TABLE IF EXISTS ${TABLE}`, [], 0, undefined);
    }
  });
});
