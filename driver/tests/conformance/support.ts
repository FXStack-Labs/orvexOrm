// driver/tests/conformance/support.ts
// Conformance suite (plan J3): the same scenarios on every MySQL / MariaDB test server,
// compared by meaning with mysql2, used here as a test oracle only (never bundled).
// Node runs in Europe/Paris while the servers stay on UTC, so local-time reading is tested
// against a server whose time zone differs.

process.env.TZ = "Europe/Paris";

import type { FieldPacket } from "mysql2";
import mysql from "mysql2/promise";
import type { MysqlConnection } from "../../src/mysql/connection";
import { DriverError } from "../../src/protocol/envelope";
import { connectUrl, defaultUser, localUrl, type Server, TLS_SERVERS } from "../integration/servers";

export { assertServersUp } from "../integration/servers";

/** MySQL 8.0 and 8.4, MariaDB 10.4 and 11.4. */
export const SERVERS: readonly Server[] = TLS_SERVERS;

export type Oracle = mysql.Connection;

export function openDriver(server: Server, query = ""): Promise<MysqlConnection> {
  return connectUrl(localUrl(server, defaultUser(server), query));
}

export function openOracle(server: Server): Promise<Oracle> {
  const who = defaultUser(server);
  return mysql.createConnection({
    host: "127.0.0.1",
    port: server.localPort,
    user: who.user,
    password: who.password,
    database: "orvex_test",
    // Throwaway container on 127.0.0.1: mysql2 3.27 no longer asks for the RSA key without TLS by default.
    allowPublicKeyRetrieval: true,
    supportBigNumbers: true,
    bigNumberStrings: false,
    dateStrings: false,
    timezone: "local",
  });
}

/** Runs fixture SQL (constant text, no values from outside) on the oracle connection. */
export async function setup(oracle: Oracle, ...statements: string[]): Promise<void> {
  for (const sql of statements) await oracle.query(sql);
}

// ─── Semantic comparison with mysql2 ───

const TYPE_TINY = 1;
const TYPE_FLOAT = 4;
const TYPE_TIME = 11;
const TYPE_BIT = 16;
const TYPE_JSON = 245;

type Normalized = unknown;

/** mysql2 drops trailing zeros of TIME fractions in the binary protocol ("-00:00:01.5"). */
function trimFraction(time: string): string {
  return time.includes(".") ? time.replace(/\.?0+$/, "") : time;
}

/** mysql2 value → the form the driver promises for the same column (plan §3.4). */
function normalizeOracleValue(value: unknown, field: FieldPacket): Normalized {
  if (value === null || value === undefined) return undefined;
  const length = field.columnLength ?? 0;
  if (field.columnType === TYPE_TINY && length === 1) return Number(value) !== 0;
  if (field.columnType === TYPE_BIT) {
    const bytes = value as Buffer;
    const number = bytes.reduce((acc, byte) => acc * 256 + byte, 0);
    return length === 1 ? number !== 0 : number;
  }
  if (field.columnType === TYPE_FLOAT) return Math.fround(value as number);
  if (field.columnType === TYPE_TIME) return trimFraction(value as string);
  if (field.columnType === TYPE_JSON) return typeof value === "string" ? JSON.parse(value) : value;
  if (value instanceof Date) return Number.isNaN(value.getTime()) ? undefined : value.getTime();
  if (Buffer.isBuffer(value)) return { __orvex_b64: value.toString("base64") };
  return value;
}

function normalizeDriverValue(value: unknown, field: FieldPacket): Normalized {
  if (value === undefined) return undefined;
  if (field.columnType === TYPE_FLOAT) return Math.fround(value as number);
  if (field.columnType === TYPE_TIME) return trimFraction(value as string);
  if (field.columnType === TYPE_JSON) return JSON.parse(value as string);
  return value;
}

/** MariaDB 11 tells mysql2 a column holds JSON, which mysql2 then parses: compare parsed. */
function isParsedJson(value: unknown): boolean {
  return typeof value === "object" && value !== null && !Buffer.isBuffer(value) && !(value instanceof Date);
}

function normalizeRow(
  ours: Record<string, unknown>,
  theirs: Record<string, unknown>,
  fields: readonly FieldPacket[],
): { driver: Record<string, Normalized>; oracle: Record<string, Normalized> } {
  const driver: Record<string, Normalized> = {};
  const oracle: Record<string, Normalized> = {};
  for (const field of fields) {
    const raw = ours[field.name];
    const parse = isParsedJson(theirs[field.name]) && typeof raw === "string";
    driver[field.name] = parse ? JSON.parse(raw) : normalizeDriverValue(raw, field);
    oracle[field.name] = normalizeOracleValue(theirs[field.name], field);
  }
  return { driver, oracle };
}

export type Comparison = { readonly driver: unknown; readonly oracle: unknown };

/** Both sides of one query, normalized with the oracle's column metadata. */
export async function compareWithOracle(
  connection: MysqlConnection,
  oracle: Oracle,
  sql: string,
  params: ReadonlyArray<string | number | null> = [],
): Promise<Comparison> {
  const ours = await connection.query(sql, params);
  const [rows, fields] =
    params.length === 0 ? await oracle.query(sql) : await oracle.execute(sql, params as Array<string | number | null>);
  const oracleRows = rows as Array<Record<string, unknown>>;
  const pairs = oracleRows.map((row, index) => normalizeRow(ours.rows[index] ?? {}, row, fields));
  return {
    driver: [...pairs.map((pair) => pair.driver), ...ours.rows.slice(oracleRows.length)],
    oracle: pairs.map((pair) => pair.oracle),
  };
}

export async function codeOf(promise: Promise<unknown>): Promise<string> {
  try {
    await promise;
  } catch (error) {
    if (error instanceof DriverError) return error.code;
    throw error;
  }
  return "no error";
}

export async function errorOf(promise: Promise<unknown>): Promise<DriverError> {
  try {
    await promise;
  } catch (error) {
    if (error instanceof DriverError) return error;
    throw error;
  }
  throw new Error("expected a DriverError");
}
