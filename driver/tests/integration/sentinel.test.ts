// driver/tests/integration/sentinel.test.ts
// Sentinel search (plan 2.0, J12): the driver, run as the exports run it on real servers,
// logs and answers failures (refused password, unique violation, timeout, missing table,
// result over maxRows) without the password or a param in any log line or error message, on
// MySQL 8.4, MariaDB 11.4 and PostgreSQL 17. Only dbMessage, never logged, may hold the
// server's text.

import { afterEach, beforeAll, describe, expect, test } from "bun:test";
import { loadDriverConfig } from "../../src/config/load";
import { Driver } from "../../src/driver";
import type { Logger } from "../../src/fivem/log";
import { DriverError } from "../../src/protocol/envelope";
import { assertPgServersUp, PG_SERVERS, pgLocalUrl, SCRAM } from "./pg-servers";
import { assertServersUp, DOCKER_DIR, localUrl, MYSQL84, NATIVE, SHA2, TLS_SERVERS } from "./servers";

const PARAM_SENTINEL = "s3ntinel-param-4f2a";
const WRONG_PASSWORD = "s3ntinel-wrong-pa55";
const TABLE = "orvex_sentinel";
const MAX_ROWS = 5;
const URL_OPTIONS = `connectTimeout=2000&maxRows=${MAX_ROWS}`;
/** MAX_ROWS + 5 rows, each carrying the param. */
const MANY_ROWS = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 10) SELECT i, ";

type Target = {
  readonly name: string;
  readonly url: (password?: string) => string;
  readonly password: string;
  /** MySQL and MariaDB quote the duplicate value in their message; PostgreSQL keeps it in a detail the driver drops. */
  readonly messageQuotesValue: boolean;
  /** Sleeps for the first param and returns the second. */
  readonly sleepSql: string;
  /** The param as a text column. */
  readonly textParam: string;
};

const POSTGRES17 = PG_SERVERS.find((server) => server.service === "postgres17");
if (POSTGRES17 === undefined) throw new Error("postgres17 is not a test server");
const MARIADB114 = TLS_SERVERS.find((server) => server.service === "mariadb114");
if (MARIADB114 === undefined) throw new Error("mariadb114 is not a test server");

const MYSQL_SLEEP = "SELECT SLEEP(?) AS s, ? AS v";
const MYSQL_TEXT = "CAST(? AS CHAR(64)) AS v";

const TARGETS: readonly Target[] = [
  {
    name: "MySQL 8.4",
    url: (password = SHA2.password) => localUrl(MYSQL84, { ...SHA2, password }, URL_OPTIONS),
    password: SHA2.password,
    messageQuotesValue: true,
    sleepSql: MYSQL_SLEEP,
    textParam: MYSQL_TEXT,
  },
  {
    name: "MariaDB 11.4",
    url: (password = NATIVE.password) => localUrl(MARIADB114, { ...NATIVE, password }, URL_OPTIONS),
    password: NATIVE.password,
    messageQuotesValue: true,
    sleepSql: MYSQL_SLEEP,
    textParam: MYSQL_TEXT,
  },
  {
    name: "PostgreSQL 17",
    url: (password = SCRAM.password) => pgLocalUrl(POSTGRES17, { ...SCRAM, password }, URL_OPTIONS),
    password: SCRAM.password,
    messageQuotesValue: false,
    sleepSql: "SELECT pg_sleep(?), ?::text AS v",
    textParam: "?::text AS v",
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
      const timeout = await failureOf(driver.query("res", target.sleepSql, [3, PARAM_SENTINEL], 2, { timeoutMs: 300 }));
      expect(timeout.code).toBe("QUERY_TIMEOUT");
      const missing = await failureOf(
        driver.query("res", "SELECT * FROM orvex_missing_table WHERE v = ?", [PARAM_SENTINEL], 1, undefined),
      );
      expect(missing.code).toBe("UNDEFINED_TABLE");
      const tooLarge = await failureOf(
        driver.query("res", `${MANY_ROWS}${target.textParam} FROM n`, [PARAM_SENTINEL], 1, undefined),
      );
      expect(tooLarge.code).toBe("RESULT_TOO_LARGE");
      const messages = [duplicate, timeout, missing, tooLarge].map((failure) => `${failure.code} ${failure.message}`);
      expectClean([...lines, ...messages, JSON.stringify(driver.stats())].join("\n"), PARAM_SENTINEL, target.password);
    } finally {
      await driver.query("res", `DROP TABLE IF EXISTS ${TABLE}`, [], 0, undefined);
    }
  });
});
