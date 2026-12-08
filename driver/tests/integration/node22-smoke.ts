// driver/tests/integration/node22-smoke.ts
// Same connection code (MySQL / MariaDB, then PostgreSQL) under Node 22 (the FXServer runtime): bundled by node22-smoke.sh,
// run in a node:22 container on the host network. Prints one line per check.

import { loadDriverConfig } from "../../src/config/load";
import { Driver } from "../../src/driver";
import { KillSwitch } from "../../src/mysql/kill-switch";
import { changedRows, parseOkPacket } from "../../src/mysql/ok-packet";
import { postgresChecks } from "./node22-smoke-postgres";
import {
  CA,
  connectAndPing,
  connectUrl,
  DOCKER_DIR,
  defaultUser,
  hostUrl,
  localUrl,
  MYSQL_SERVERS,
  MYSQL_SOCKET,
  MYSQL84_UNNAMED_IP,
  NATIVE,
  NO_TLS_SERVER,
  OTHER_CA,
  remoteUrl,
  type Server,
  SHA2,
  TLS_SERVERS,
} from "./servers";

type Check = { readonly name: string; readonly run: () => Promise<string> };

async function expectCode(promise: Promise<unknown>, code: string): Promise<string> {
  try {
    await promise;
  } catch (error) {
    const actual = (error as { code?: string }).code;
    if (actual === code) return code;
    throw new Error(`expected ${code}, got ${actual}`);
  }
  throw new Error(`expected ${code}, got a connection`);
}

async function expectMethod(url: string, method: string): Promise<string> {
  const actual = (await connectAndPing(url)).authMethod;
  if (actual !== method) throw new Error(`expected ${method}, got ${actual}`);
  return actual;
}

async function tlsOf(url: string): Promise<string> {
  return `tls=${(await connectAndPing(url)).tls}`;
}

/** node22-smoke.sh flushes the privileges first: the first sha2 login of each server is cold. */
function sha2Checks(server: Server): Check[] {
  const name = server.service;
  return [
    {
      name: `${name} sha2 local (cold cache)`,
      run: () => expectMethod(localUrl(server, SHA2), "caching_sha2_password/full-rsa"),
    },
    {
      name: `${name} sha2 local (warm cache)`,
      run: () => expectMethod(localUrl(server, SHA2), "caching_sha2_password/fast"),
    },
  ];
}

function matrixChecks(server: Server): Check[] {
  const name = server.service;
  const user = defaultUser(server);
  return [
    { name: `${name} local clear`, run: () => tlsOf(localUrl(server, user)) },
    {
      name: `${name} remote verify-full + CA`,
      run: () => tlsOf(remoteUrl(server, user, `sslmode=verify-full&${CA}`)),
    },
    { name: `${name} remote verify-ca + CA`, run: () => tlsOf(remoteUrl(server, user, `sslmode=verify-ca&${CA}`)) },
    { name: `${name} remote require`, run: () => tlsOf(remoteUrl(server, user, "sslmode=require")) },
    {
      name: `${name} remote default`,
      run: () => expectCode(connectAndPing(remoteUrl(server, user)), "TLS_CERT_INVALID"),
    },
    {
      name: `${name} remote other CA`,
      run: () =>
        expectCode(connectAndPing(remoteUrl(server, user, `sslmode=verify-ca&${OTHER_CA}`)), "TLS_CERT_INVALID"),
    },
    {
      name: `${name} wrong password`,
      run: () => expectCode(connectAndPing(localUrl(server, { user: user.user, password: "x" })), "AUTH_FAILED"),
    },
  ];
}

const TYPED_SQL =
  "SELECT CAST(? AS SIGNED) AS big, CAST(1 AS DECIMAL(5,2)) AS dec1, CAST('2024-07-01' AS DATE) AS d, UNHEX('00FF') AS bin";
/** Same statement without placeholder, for the text protocol. */
const TYPED_TEXT_SQL =
  "SELECT CAST('9007199254740993' AS SIGNED) AS big, CAST(1 AS DECIMAL(5,2)) AS dec1, CAST('2024-07-01' AS DATE) AS d, UNHEX('00FF') AS bin";
const TYPED_EXPECTED = JSON.stringify({
  big: "9007199254740993",
  dec1: "1.00",
  d: Date.UTC(2024, 6, 1),
  bin: { __orvex_b64: "AP8=" },
});

async function typedQuery(url: string): Promise<string> {
  const connection = await connectUrl(url);
  try {
    const text = JSON.stringify((await connection.query(TYPED_TEXT_SQL)).rows[0]);
    const prepared = JSON.stringify((await connection.query(TYPED_SQL, ["9007199254740993"])).rows[0]);
    if (text !== TYPED_EXPECTED || prepared !== TYPED_EXPECTED) throw new Error(`got ${text} / ${prepared}`);
    return "text and prepared rows decoded";
  } finally {
    connection.close();
  }
}

async function killedSleep(server: Server): Promise<string> {
  const url = localUrl(server, defaultUser(server));
  const connection = await connectUrl(url);
  const kill = new KillSwitch(() => connectUrl(url));
  try {
    const code = await expectCode(
      connection.query("SELECT SLEEP(?)", [5], { timeoutMs: 300, canceller: kill }),
      "QUERY_TIMEOUT",
    );
    if (!(await connection.idle())) throw new Error("connection not reusable after KILL QUERY");
    await connection.query("SELECT 1");
    return `${code}, connection reused`;
  } finally {
    kill.close();
    connection.close();
  }
}

const QUIET = { warn: () => undefined, error: () => undefined };

/** The pool and batch path of the exports: 4 workers x 50 queries, a batch, a clean shutdown. */
async function pooledDriver(server: Server): Promise<string> {
  const url = localUrl(server, defaultUser(server));
  const driver = new Driver(
    loadDriverConfig((name) => (name === "orvex_connection_string" ? url : "")),
    { logger: QUIET, resourceDir: DOCKER_DIR },
  );
  driver.start();
  try {
    const worker = async () => {
      for (let i = 0; i < 50; i += 1) await driver.query("smoke", "SELECT ? AS v", [i], 1, undefined);
    };
    await Promise.all([worker(), worker(), worker(), worker()]);
    const batch = await driver.batch(
      "smoke",
      [
        { sql: "SELECT 1", n: 0 },
        { sql: "SELECT ?", params: [2], n: 1 },
      ],
      undefined,
    );
    const pool = driver.stats().pool;
    if (pool?.busy !== 0 || batch.results.length !== 2) throw new Error(`pool ${JSON.stringify(pool)}`);
    return `${driver.stats().counters.queries} queries, pool at rest (${pool.open} open)`;
  } finally {
    driver.shutdown();
  }
}

function queryChecks(server: Server): Check[] {
  const url = localUrl(server, defaultUser(server), "timezone=utc");
  return [
    { name: `${server.service} typed query`, run: () => typedQuery(url) },
    { name: `${server.service} query timeout + KILL`, run: () => killedSleep(server) },
    { name: `${server.service} pooled driver`, run: () => pooledDriver(server) },
  ];
}

/**
 * Linear first-keyword scan under V8 (its backtracking regex engine made the old pattern exponential).
 * A deliberate exception to "no absolute time budget" (A-13): a scan takes about 1 ms cold, the
 * exponential pattern took orders of magnitude more than 20 ms on 10 000 characters, and an n/2n
 * ratio on times below 1 ms would depend on the JIT and the GC (scaling.lua needs a floor for that).
 */
const SCAN_BUDGET_MS = 20;
const SCAN_INPUTS = [
  `\n${" ".repeat(10_000)}INSERT INTO t VALUES (?)`,
  `/*${" ".repeat(10_000)}`,
  `${"/**/ ".repeat(10_000)}INSERT INTO t VALUES (1)`,
];

async function linearKeywordScan(): Promise<string> {
  const ok = parseOkPacket(Buffer.from([0x00, 0x01, 0x00, 0x02, 0x00, 0x00, 0x00]));
  for (const sql of SCAN_INPUTS) {
    const started = performance.now();
    changedRows(sql, ok);
    const elapsed = performance.now() - started;
    if (elapsed > SCAN_BUDGET_MS) throw new Error(`${elapsed.toFixed(1)} ms for ${sql.length} characters`);
  }
  return `${SCAN_INPUTS.length} inputs under ${SCAN_BUDGET_MS} ms`;
}

function otherChecks(): Check[] {
  return [
    { name: "changedRows keyword scan is linear", run: linearKeywordScan },
    {
      name: "mysql84 sha2 unix socket",
      run: async () =>
        (await connectAndPing(`mysql://${SHA2.user}:${SHA2.password}@localhost/orvex_test?socketPath=${MYSQL_SOCKET}`))
          .authMethod,
    },
    {
      name: "mysql84 verify-full on an address the certificate does not name",
      run: () =>
        expectCode(connectAndPing(hostUrl(MYSQL84_UNNAMED_IP, SHA2, `sslmode=verify-full&${CA}`)), "TLS_CERT_INVALID"),
    },
    {
      name: "mysql84 verify-ca on that address",
      run: () => tlsOf(hostUrl(MYSQL84_UNNAMED_IP, SHA2, `sslmode=verify-ca&${CA}`)),
    },
    {
      name: "mariadb114-notls remote",
      run: () => expectCode(connectAndPing(remoteUrl(NO_TLS_SERVER, NATIVE)), "TLS_UNAVAILABLE"),
    },
  ];
}

function checksFor(): Check[] {
  return [
    ...MYSQL_SERVERS.flatMap(sha2Checks),
    ...TLS_SERVERS.flatMap(matrixChecks),
    ...TLS_SERVERS.flatMap(queryChecks),
    ...otherChecks(),
    ...postgresChecks(),
  ];
}

async function main(): Promise<void> {
  let failed = 0;
  process.stdout.write(`node ${process.versions.node}\n`);
  for (const check of checksFor()) {
    try {
      process.stdout.write(`ok   ${check.name}: ${await check.run()}\n`);
    } catch (error) {
      failed += 1;
      process.stdout.write(`FAIL ${check.name}: ${(error as Error).message}\n`);
    }
  }
  process.exit(failed === 0 ? 0 : 1);
}

void main();
