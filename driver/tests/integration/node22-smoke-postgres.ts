// driver/tests/integration/node22-smoke-postgres.ts
// PostgreSQL checks of the Node 22 smoke run (J5): SCRAM (async pbkdf2 of node:crypto) and
// md5, the TLS matrix, typed rows, a canceled query and the pooled driver, under the
// FXServer runtime instead of Bun.

import { loadDriverConfig } from "../../src/config/load";
import { Driver } from "../../src/driver";
import type { PostgresConnection } from "../../src/postgres/connection";
import { CLEAR, connectPgUrl, MD5, PG_SERVERS, type PgServer, pgLocalUrl, pgRemoteUrl, SCRAM } from "./pg-servers";
import { CA, DOCKER_DIR, OTHER_CA } from "./servers";

export type Check = { readonly name: string; readonly run: () => Promise<string> };

async function expectCode(promise: Promise<unknown>, code: string): Promise<string> {
  try {
    const connection = (await promise) as PostgresConnection;
    connection.close();
  } catch (error) {
    const actual = (error as { code?: string }).code;
    if (actual === code) return code;
    throw new Error(`expected ${code}, got ${actual}`);
  }
  throw new Error(`expected ${code}, got a connection`);
}

async function describeConnection(url: string): Promise<string> {
  const connection = await connectPgUrl(url);
  try {
    await connection.ping();
    return `${connection.authMethod}, tls=${connection.tls}`;
  } finally {
    connection.close();
  }
}

const TYPED_SQL =
  "SELECT ?::int8 AS big, 1.5::numeric(5,2) AS dec1, DATE '2024-07-01' AS d, '\\x00ff'::bytea AS bin, true AS flag";
const TYPED_EXPECTED = JSON.stringify({
  big: "9007199254740993",
  dec1: "1.50",
  d: Date.UTC(2024, 6, 1),
  bin: { __orvex_b64: "AP8=" },
  flag: true,
});

async function typedQuery(server: PgServer): Promise<string> {
  const connection = await connectPgUrl(pgLocalUrl(server, SCRAM, "timezone=utc"));
  try {
    const row = JSON.stringify((await connection.query(TYPED_SQL, ["9007199254740993"])).rows[0]);
    if (row !== TYPED_EXPECTED) throw new Error(`got ${row}`);
    return "rows decoded";
  } finally {
    connection.close();
  }
}

async function canceledSleep(server: PgServer): Promise<string> {
  const connection = await connectPgUrl(pgRemoteUrl(server, SCRAM, CA));
  try {
    const code = await expectCode(connection.query("SELECT pg_sleep(?)", [5], { timeoutMs: 300 }), "QUERY_TIMEOUT");
    if (!(await connection.idle())) throw new Error("connection not reusable after CancelRequest");
    await connection.query("SELECT 1");
    return `${code}, canceled over TLS, connection reused`;
  } finally {
    connection.close();
  }
}

const QUIET = { warn: () => undefined, error: () => undefined };

async function pooledDriver(server: PgServer): Promise<string> {
  const url = pgLocalUrl(server);
  const driver = new Driver(
    loadDriverConfig((name) => (name === "orvex_connection_string" ? url : "")),
    { logger: QUIET, resourceDir: DOCKER_DIR },
  );
  driver.start();
  try {
    const worker = async () => {
      for (let i = 0; i < 50; i += 1) await driver.query("smoke", "SELECT ?::int AS v", [i], 1, undefined);
    };
    await Promise.all([worker(), worker(), worker(), worker()]);
    const batch = await driver.batch(
      "smoke",
      [
        { sql: "SELECT 1", n: 0 },
        { sql: "SELECT ?::int", params: [2], n: 1 },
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

function serverChecks(server: PgServer): Check[] {
  const name = server.service;
  return [
    { name: `${name} scram local`, run: () => describeConnection(pgLocalUrl(server, SCRAM)) },
    { name: `${name} md5 local`, run: () => describeConnection(pgLocalUrl(server, MD5)) },
    { name: `${name} remote verify-full + CA`, run: () => describeConnection(pgRemoteUrl(server, SCRAM, CA)) },
    {
      name: `${name} remote cleartext over verified TLS`,
      run: () => describeConnection(pgRemoteUrl(server, CLEAR, `${CA}&allowCleartextPassword=true`)),
    },
    { name: `${name} remote require`, run: () => describeConnection(pgRemoteUrl(server, SCRAM, "sslmode=require")) },
    {
      name: `${name} remote other CA`,
      run: () =>
        expectCode(connectPgUrl(pgRemoteUrl(server, SCRAM, `sslmode=verify-ca&${OTHER_CA}`)), "TLS_CERT_INVALID"),
    },
    {
      name: `${name} wrong password`,
      run: () => expectCode(connectPgUrl(pgLocalUrl(server, { ...SCRAM, password: "x" })), "AUTH_FAILED"),
    },
    { name: `${name} typed query`, run: () => typedQuery(server) },
    { name: `${name} query timeout + CancelRequest`, run: () => canceledSleep(server) },
    { name: `${name} pooled driver`, run: () => pooledDriver(server) },
  ];
}

export function postgresChecks(): Check[] {
  return PG_SERVERS.flatMap(serverChecks);
}
