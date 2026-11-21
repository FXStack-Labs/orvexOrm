// driver/tests/conformance/pg-support.ts
// PostgreSQL conformance (plan J5): the same scenarios on PostgreSQL 14 and 17, local in
// clear text and remote over TLS, compared by meaning with node-postgres (pg), used here as
// a test oracle only (never bundled). Node runs in Europe/Paris while the servers stay on UTC.

process.env.TZ = "Europe/Paris";

import pg from "pg";
import type { PostgresConnection } from "../../src/postgres/connection";
import {
  connectPgUrl,
  PG_DATABASE,
  PG_SERVERS,
  type PgServer,
  pgLocalUrl,
  pgRemoteUrl,
  SCRAM,
} from "../integration/pg-servers";
import { CA } from "../integration/servers";

export { assertPgServersUp } from "../integration/pg-servers";
export { codeOf, errorOf } from "./support";

export type PgMode = "local" | "tls";

/** Every server, local in clear text and remote over verified TLS. */
export const PG_TARGETS: ReadonlyArray<{ readonly server: PgServer; readonly mode: PgMode; readonly name: string }> =
  PG_SERVERS.flatMap((server) =>
    (["local", "tls"] as const).map((mode) => ({ server, mode, name: `${server.service} ${mode}` })),
  );

export function openPgDriver(server: PgServer, mode: PgMode = "local", query = ""): Promise<PostgresConnection> {
  const options = [mode === "tls" ? CA : "", query].filter((part) => part !== "").join("&");
  return connectPgUrl(mode === "tls" ? pgRemoteUrl(server, SCRAM, options) : pgLocalUrl(server, SCRAM, options));
}

export type PgOracle = pg.Client;

const OID_INTERVAL = 1186;
/** Kept as the server's text by the oracle too: json (to tell JSON null from SQL NULL) and interval. */
const RAW_TEXT_TYPES: ReadonlySet<number> = new Set([114, 3802, OID_INTERVAL]);

const oracleTypes = {
  getTypeParser: ((oid: number, format?: string) =>
    RAW_TEXT_TYPES.has(oid)
      ? (value: string) => value
      : pg.types.getTypeParser(oid, format as "text")) as typeof pg.types.getTypeParser,
};

export async function openPgOracle(server: PgServer): Promise<PgOracle> {
  const client = new pg.Client({
    types: oracleTypes,
    host: "127.0.0.1",
    port: server.localPort,
    user: SCRAM.user,
    password: SCRAM.password,
    database: PG_DATABASE,
  });
  await client.connect();
  return client;
}

/** Runs fixture SQL (constant text, no values from outside) on the oracle connection. */
export async function pgSetup(oracle: PgOracle, ...statements: string[]): Promise<void> {
  for (const sql of statements) await oracle.query(sql);
}

// ─── Semantic comparison with pg ───

const OID_INT8 = 20;
const OID_JSON = 114;
const OID_JSONB = 3802;
const OID_FLOAT4 = 700;

function normalizeOracleValue(value: unknown, typeOid: number): unknown {
  if (value === null || value === undefined) return undefined;
  if (typeOid === OID_INT8) {
    const big = BigInt(value as string);
    return big >= BigInt(Number.MIN_SAFE_INTEGER) && big <= BigInt(Number.MAX_SAFE_INTEGER) ? Number(big) : value;
  }
  if (typeOid === OID_FLOAT4) return Math.fround(value as number);
  if (typeOid === OID_JSON || typeOid === OID_JSONB) return JSON.parse(value as string);
  if (value instanceof Date) return value.getTime();
  if (Buffer.isBuffer(value)) return { __orvex_b64: value.toString("base64") };
  return value;
}

function normalizeDriverValue(value: unknown, typeOid: number): unknown {
  if (value === undefined) return undefined;
  if (typeOid === OID_JSON || typeOid === OID_JSONB) return JSON.parse(value as string);
  if (typeOid === OID_FLOAT4) return Math.fround(value as number);
  return value;
}

export type Comparison = { readonly driver: unknown; readonly oracle: unknown };

/** Both sides of one query, normalized with the oracle's field metadata. */
export async function comparePg(
  connection: PostgresConnection,
  oracle: PgOracle,
  sql: string,
  params: ReadonlyArray<string | number | null> = [],
): Promise<Comparison> {
  const ours = await connection.query(sql, params);
  let index = 0;
  const numbered = sql.replace(/\?/g, () => {
    index += 1;
    return `$${index}`;
  });
  const theirs = await oracle.query(numbered, [...params]);
  const normalize = (row: Record<string, unknown>, pick: (value: unknown, oid: number) => unknown) =>
    Object.fromEntries(theirs.fields.map((field) => [field.name, pick(row[field.name], field.dataTypeID)]));
  return {
    driver: ours.rows.map((row) => normalize(row, normalizeDriverValue)),
    oracle: theirs.rows.map((row: Record<string, unknown>) => normalize(row, normalizeOracleValue)),
  };
}
