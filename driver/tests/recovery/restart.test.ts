// driver/tests/recovery/restart.test.ts
// Database restarted under load (plan 2.0, J12): the restart is seen (failures while the
// server is down, a statement in flight fails with CONNECTION_LOST); the queries running on
// the lost connections fail with CONNECTION_LOST, at most one per pooled connection, the
// others with a connection error while the server is down; once it is back, queries pass again without
// restarting the driver. No log line holds the password or a param.
// Restarts real containers of tests/docker/compose.yml, so it runs on its own:
//   bun run test:recovery

import { afterEach, describe, expect, test } from "bun:test";
import { join } from "node:path";
import { loadDriverConfig } from "../../src/config/load";
import { Driver } from "../../src/driver";
import type { Logger } from "../../src/fivem/log";
import { DriverError } from "../../src/protocol/envelope";
import { PG_SERVERS, pgLocalUrl, SCRAM } from "../integration/pg-servers";
import { DOCKER_DIR, localUrl, NATIVE, TLS_SERVERS } from "../integration/servers";

const COMPOSE_FILE = join(DOCKER_DIR, "compose.yml");
const POOL_SIZE = 4;
const WORKERS = 8;
const STEADY_MS = 1500;
const RECOVERY_DEADLINE_MS = 60_000;
const PARAM_SENTINEL = "s3ntinel-recovery-param";
/** Seconds the in-flight statement sleeps: longer than the restart takes to stop the server. */
const IN_FLIGHT_SLEEP_S = 30;
const IN_FLIGHT_HEAD_START_MS = 300;
/** What a caller may get while the server restarts: never INTERNAL_ERROR, never a hang. */
const DOWN_CODES: ReadonlySet<string> = new Set([
  "CONNECTION_LOST",
  "CONNECT_FAILED",
  "CONNECT_TIMEOUT",
  "POOL_TIMEOUT",
]);

type Outcome = { readonly ok: true } | { readonly ok: false; readonly code: string };

let driver: Driver | undefined;

afterEach(() => {
  driver?.shutdown();
  driver = undefined;
});

function capturingLogger(lines: string[]): Logger {
  return { warn: (message) => lines.push(message), error: (message) => lines.push(message) };
}

async function compose(...args: string[]): Promise<void> {
  const child = Bun.spawn(["docker", "compose", "-f", COMPOSE_FILE, ...args], { stdout: "ignore", stderr: "pipe" });
  const status = await child.exited;
  if (status !== 0) throw new Error(`docker compose ${args.join(" ")}: ${await new Response(child.stderr).text()}`);
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function attempt(subject: Driver): Promise<Outcome> {
  try {
    await subject.query("recovery", "SELECT ? AS v", [PARAM_SENTINEL], 1, { timeoutMs: 5000 });
    return { ok: true };
  } catch (error) {
    return { ok: false, code: error instanceof DriverError ? error.code : `UNTYPED ${String(error)}` };
  }
}

/** WORKERS loops that query until `stop()`; every outcome is kept in order. */
function load(subject: Driver) {
  const outcomes: Outcome[] = [];
  let running = true;
  const loops = Array.from({ length: WORKERS }, async () => {
    while (running) {
      outcomes.push(await attempt(subject));
      await sleep(10);
    }
  });
  return {
    outcomes,
    stop: async () => {
      running = false;
      await Promise.all(loops);
    },
  };
}

async function untilSuccess(subject: Driver, deadlineMs: number): Promise<number> {
  const startedAt = performance.now();
  while (performance.now() - startedAt < deadlineMs) {
    if ((await attempt(subject)).ok) return performance.now() - startedAt;
    await sleep(250);
  }
  throw new Error(`no successful query ${deadlineMs} ms after the server came back`);
}

/** A statement still running when the server stops: its socket is lost under it. */
async function inFlight(subject: Driver, sleepSql: string): Promise<Outcome> {
  try {
    await subject.query("recovery", sleepSql, [IN_FLIGHT_SLEEP_S], 1, { timeoutMs: 60_000 });
    return { ok: true };
  } catch (error) {
    return { ok: false, code: error instanceof DriverError ? error.code : `UNTYPED ${String(error)}` };
  }
}

function downErrors(subject: Driver): number {
  const errors = subject.stats().errors;
  return [...DOWN_CODES].reduce((sum, code) => sum + (errors[code] ?? 0), 0);
}

async function restartUnderLoad(url: string, service: string, password: string, sleepSql: string) {
  const lines: string[] = [];
  const values: Record<string, string> = { orvex_connection_string: url, orvex_boot_wait_ms: "0" };
  driver = new Driver(
    loadDriverConfig((name) => values[name] ?? ""),
    {
      logger: capturingLogger(lines),
      resourceDir: DOCKER_DIR,
    },
  );
  driver.start();
  await untilSuccess(driver, RECOVERY_DEADLINE_MS);

  const before = load(driver);
  await sleep(STEADY_MS);
  await before.stop();

  const errorsBefore = downErrors(driver);
  const during = load(driver);
  const sleeping = inFlight(driver, sleepSql);
  await sleep(IN_FLIGHT_HEAD_START_MS);
  await compose("restart", "-t", "2", service);
  await compose("up", "-d", "--wait", service);
  const recoveredAfterMs = await untilSuccess(driver, RECOVERY_DEADLINE_MS);
  await during.stop();
  const inFlightOutcome = await sleeping;
  const downErrorsSeen = downErrors(driver) - errorsBefore;

  const after = load(driver);
  await sleep(STEADY_MS);
  await after.stop();

  return {
    before: before.outcomes,
    during: during.outcomes,
    after: after.outcomes,
    inFlight: inFlightOutcome,
    downErrorsSeen,
    recoveredAfterMs,
    lines,
    password,
  };
}

function failureCodes(outcomes: readonly Outcome[]): string[] {
  return outcomes.flatMap((outcome) => (outcome.ok ? [] : [outcome.code]));
}

function expectRecovered(run: Awaited<ReturnType<typeof restartUnderLoad>>, subject: Driver): void {
  expect(failureCodes(run.before)).toEqual([]);
  const down = failureCodes(run.during);
  // The restart was seen: the load failed while the server was down, and the statement
  // running when it stopped lost its connection (not only the breaker refusing calls).
  expect(down.length).toBeGreaterThan(0);
  expect(run.downErrorsSeen).toBeGreaterThanOrEqual(down.length);
  expect(run.inFlight).toEqual({ ok: false, code: "CONNECTION_LOST" });
  expect(down.filter((code) => !DOWN_CODES.has(code))).toEqual([]);
  expect(down.filter((code) => code === "CONNECTION_LOST").length).toBeLessThanOrEqual(POOL_SIZE);
  expect(run.after.length).toBeGreaterThan(0);
  expect(failureCodes(run.after)).toEqual([]);
  expect(subject.stats().pool).toMatchObject({ busy: 0, waiting: 0 });
  const log = run.lines.join("\n");
  expect(log).not.toContain(run.password);
  expect(log).not.toContain(PARAM_SENTINEL);
}

const MARIADB114 = TLS_SERVERS.find((server) => server.service === "mariadb114");
const POSTGRES17 = PG_SERVERS.find((server) => server.service === "postgres17");

describe("database restarted under load", () => {
  test("MariaDB 11.4: bounded CONNECTION_LOST, then the same driver queries again", async () => {
    if (MARIADB114 === undefined) throw new Error("mariadb114 is not a test server");
    const url = localUrl(MARIADB114, NATIVE, `poolSize=${POOL_SIZE}&connectTimeout=2000&acquireTimeout=3000`);
    const run = await restartUnderLoad(url, MARIADB114.service, NATIVE.password, "SELECT SLEEP(?) AS s");
    expectRecovered(run, driver as Driver);
  }, 180_000);

  test("PostgreSQL 17: bounded CONNECTION_LOST, then the same driver queries again", async () => {
    if (POSTGRES17 === undefined) throw new Error("postgres17 is not a test server");
    const url = pgLocalUrl(POSTGRES17, SCRAM, `poolSize=${POOL_SIZE}&connectTimeout=2000&acquireTimeout=3000`);
    const run = await restartUnderLoad(url, POSTGRES17.service, SCRAM.password, "SELECT pg_sleep(?) AS s");
    expectRecovered(run, driver as Driver);
  }, 180_000);
});
