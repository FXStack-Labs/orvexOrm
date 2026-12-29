// driver/tests/integration/migration.test.ts
// Replays a full migration of the Lua runner on the real servers (plan 2.0 J8): every
// statement migrate() then rollback() sent, tracking table included, as recorded in
// tests/golden/migration.json by tests/test_migration_golden.lua. MySQL 8.0 / 8.4 and
// MariaDB 11.4 take the mysql run (RENAME COLUMN), MariaDB 10.4 its own (CHANGE COLUMN
// after reading the column), PostgreSQL 14 / 17 the postgres run, whose steps are
// batches sent in one transaction. After migrate, the schema is checked (columns,
// renamed columns, a renamed JSON column still refusing invalid JSON — MariaDB keeps it
// through a json_valid() check that CHANGE COLUMN must write again —, unique indexes
// ignoring or keeping the letter case, tracking rows); after rollback, the tables and
// the tracking rows are gone.

import { afterAll, beforeAll, describe, expect, setDefaultTimeout, test } from "bun:test";
import { randomBytes } from "node:crypto";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import type { BindValue } from "../../src/fivem/params";
import { DriverError } from "../../src/protocol/envelope";
import { openPgDriver } from "../conformance/pg-support";
import { openDriver, SERVERS } from "../conformance/support";
import { TEST_TIMEOUT_MS } from "../support/wait";
import { assertPgServersUp, PG_SERVERS, type PgServer, runPgAsSuperuser } from "./pg-servers";
import { assertServersUp } from "./servers";

setDefaultTimeout(TEST_TIMEOUT_MS);

type Statement = { sql: string; params: BindValue[] };
type Entry = Statement | { batch: Statement[] };
type Variant = "mysql" | "mariadb-10.4" | "postgres";
type Golden = Record<"migrate" | "rollback", Record<Variant, Entry[]>>;
type Runner = {
  query(sql: string, params?: readonly BindValue[]): Promise<{ rows: Record<string, unknown>[] }>;
  close(): void | Promise<void>;
};

const GOLDEN: Golden = JSON.parse(readFileSync(resolve(__dirname, "../../../tests/golden/migration.json"), "utf8"));
const TABLES = ["j8_posts", "j8_players", "orvex_migrations"] as const;
const EXPECTED_COLUMNS = [
  "id",
  "identifier",
  "name",
  "token",
  "cash",
  "steam",
  "vip",
  "profile",
  "job",
  "avatar",
  "created_at",
  "updated_at",
  "deleted_at",
  "nickname",
];

/**
 * PostgreSQL runs in a schema of its own, created for the run and dropped after it: a table
 * left in public by another role (a FXServer check connected as postgres, say) would make
 * the cleanup DROP TABLE fail with PERMISSION_DENIED.
 */
async function openPgIsolated(server: PgServer): Promise<Runner> {
  const connection = await openPgDriver(server);
  const schema = `"orvex_it_j8_${randomBytes(6).toString("hex")}"`;
  try {
    await connection.query(`CREATE SCHEMA ${schema}`);
    await connection.query(`SET search_path TO ${schema}`);
  } catch (error) {
    connection.close();
    throw error;
  }
  return {
    query: (sql, params) => connection.query(sql, params),
    close: async () => {
      try {
        await connection.query(`DROP SCHEMA IF EXISTS ${schema} CASCADE`);
      } finally {
        connection.close();
      }
    },
  };
}

/** Runs the entries in order; a batch runs in one transaction, like the driver's batch export. */
async function replay(runner: Runner, entries: readonly Entry[]): Promise<void> {
  for (const entry of entries) {
    if (!("batch" in entry)) {
      await runner.query(entry.sql, entry.params);
      continue;
    }
    await runner.query("BEGIN");
    try {
      for (const statement of entry.batch) await runner.query(statement.sql, statement.params);
      await runner.query("COMMIT");
    } catch (error) {
      await runner.query("ROLLBACK");
      throw error;
    }
  }
}

async function codeOf(promise: Promise<unknown>): Promise<string> {
  try {
    await promise;
    return "ok";
  } catch (error) {
    if (error instanceof DriverError) return error.code;
    throw error;
  }
}

type Dialect = { quote: string; columnsSql: string; tablesSql: string };

const MYSQL: Dialect = {
  quote: "`",
  columnsSql:
    "SELECT COLUMN_NAME AS name FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? ORDER BY ORDINAL_POSITION",
  tablesSql:
    "SELECT TABLE_NAME AS name FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME IN ('j8_players', 'j8_posts')",
};
const POSTGRES: Dialect = {
  quote: '"',
  columnsSql:
    "SELECT column_name AS name FROM information_schema.columns WHERE table_schema = current_schema() AND table_name = ? ORDER BY ordinal_position",
  tablesSql:
    "SELECT table_name AS name FROM information_schema.tables WHERE table_schema = current_schema() AND table_name IN ('j8_players', 'j8_posts')",
};

function scenario(label: string, variant: Variant, dialect: Dialect, open: () => Promise<Runner>): void {
  const q = (name: string) => `${dialect.quote}${name}${dialect.quote}`;
  test(`${label}: migrate then rollback (${variant})`, async () => {
    const runner = await open();
    try {
      for (const table of TABLES) await runner.query(`DROP TABLE IF EXISTS ${q(table)}`);
      await replay(runner, GOLDEN.migrate[variant]);

      const columns = await runner.query(dialect.columnsSql, ["j8_players"]);
      expect(columns.rows.map((row) => row.name)).toEqual(EXPECTED_COLUMNS);
      const tracking = await runner.query("SELECT name, batch, resource, finished FROM orvex_migrations ORDER BY id");
      expect(tracking.rows.map((row) => [row.name, Number(row.batch), row.resource, Number(row.finished)])).toEqual([
        ["j8_001_players", 1, "j8_resource", 1],
        ["j8_002_alter", 1, "j8_resource", 1],
      ]);

      const insert = `INSERT INTO ${q("j8_players")} (${q("identifier")}, ${q("token")}, ${q("cash")}) VALUES (?, ?, ?)`;
      await runner.query(insert, ["License:A", "AbC", 1]);
      // `string` unique: case ignored on every server (collation, or the LOWER() index).
      expect(await codeOf(runner.query(insert, ["license:a", "zz", 2]))).toBe("UNIQUE_VIOLATION");
      // caseSensitive unique: only the exact same token is refused.
      expect(await codeOf(runner.query(insert, ["license:b", "abc", 3]))).toBe("ok");
      expect(await codeOf(runner.query(insert, ["license:c", "AbC", 4]))).toBe("UNIQUE_VIOLATION");
      // The renamed JSON column still validates its content on every server.
      const profile = `UPDATE ${q("j8_players")} SET ${q("profile")} = ? WHERE ${q("token")} = ?`;
      expect(await codeOf(runner.query(profile, ['{"a":1}', "AbC"]))).toBe("ok");
      expect(await codeOf(runner.query(profile, ["not json", "AbC"]))).not.toBe("ok");
      const post = `INSERT INTO ${q("j8_posts")} (${q("player_id")}, ${q("title")}) VALUES (?, ?)`;
      expect(await codeOf(runner.query(post, [999999, "orphan"]))).toBe("FOREIGN_KEY_VIOLATION");

      await replay(runner, GOLDEN.rollback[variant]);
      expect((await runner.query(dialect.tablesSql)).rows).toEqual([]);
      expect((await runner.query("SELECT name FROM orvex_migrations")).rows).toEqual([]);
    } finally {
      for (const table of TABLES) await runner.query(`DROP TABLE IF EXISTS ${q(table)}`);
      await runner.close();
    }
  });
}

type TrackingSql = Record<"mysql" | "postgres", string>;
const DIALECT_GOLDEN: Record<string, TrackingSql> = JSON.parse(
  readFileSync(resolve(__dirname, "../../../tests/golden/dialect.json"), "utf8"),
);

/** The SQL that adds `finished` to a tracking table of an older version, whose rows count as finished. */
function upgrade(label: string, name: "mysql" | "postgres", open: () => Promise<Runner>): void {
  const sql = (key: string) => DIALECT_GOLDEN[`tracking.${key}`]?.[name] ?? "";
  test(`${label}: a tracking table of an older version gets its finished column`, async () => {
    const runner = await open();
    try {
      await runner.query("DROP TABLE IF EXISTS orvex_migrations");
      const older = sql("createTableSQL").replace(/\n[^\n]*finished[^\n]*/, "");
      expect(older).not.toContain("finished");
      await runner.query(older);
      await runner.query("INSERT INTO orvex_migrations (name, batch, resource) VALUES (?, ?, ?)", ["old", 1, "r"]);
      expect((await runner.query(sql("finishedColumnExistsSQL"))).rows).toEqual([]);
      await runner.query(sql("addFinishedColumnSQL"));
      expect((await runner.query(sql("finishedColumnExistsSQL"))).rows).toHaveLength(1);
      await runner.query(sql("recordSQL"), ["new", 2, "r"]);
      const finished = async () => (await runner.query(sql("readRecordsSQL"))).rows.map((row) => Number(row.finished));
      expect(await finished()).toEqual([1, 0]);
      await runner.query(sql("finishSQL"), ["new", "r"]);
      expect(await finished()).toEqual([1, 1]);
    } finally {
      await runner.query("DROP TABLE IF EXISTS orvex_migrations");
      await runner.close();
    }
  });
}

/** The query that tells who owns an index name, as migrate() sends it. */
const OWNER_SQL =
  GOLDEN.migrate.postgres
    .flatMap((entry) => ("batch" in entry ? [] : [entry.sql]))
    .find((s) => s.includes("indnkeyatts")) ?? "";

/** Marks the table this run plants, so that only that one is dropped afterwards. */
const PLANTED_MARK = "orvex-it: planted by migration.test.ts";
const PLANT_FOREIGN_TRACKING_TABLE = `DO $$ BEGIN
  IF to_regclass('public.orvex_migrations') IS NULL THEN
    CREATE TABLE public.orvex_migrations (id int);
    ALTER TABLE public.orvex_migrations OWNER TO postgres;
    COMMENT ON TABLE public.orvex_migrations IS '${PLANTED_MARK}';
  END IF;
END $$`;
const DROP_PLANTED_TRACKING_TABLE = `DO $$ BEGIN
  IF obj_description(to_regclass('public.orvex_migrations'), 'pg_class') = '${PLANTED_MARK}' THEN
    DROP TABLE public.orvex_migrations;
  END IF;
END $$`;

describe("migration replay", () => {
  beforeAll(async () => {
    await assertServersUp();
    await assertPgServersUp();
    // The condition that once failed the run: an orvex_migrations table left in public by
    // another role (a FXServer check connected as postgres). The replay must not touch it.
    for (const server of PG_SERVERS) runPgAsSuperuser(server.service, PLANT_FOREIGN_TRACKING_TABLE);
  });
  // The planted table must not outlive the run: left in public, it would fail every later
  // migrate() of orvex_scram on these shared servers (FXServer checks, manual checklist).
  afterAll(() => {
    for (const server of PG_SERVERS) runPgAsSuperuser(server.service, DROP_PLANTED_TRACKING_TABLE);
  });
  for (const server of SERVERS) {
    const variant: Variant = server.service === "mariadb104" ? "mariadb-10.4" : "mysql";
    scenario(server.service, variant, MYSQL, () => openDriver(server));
    upgrade(server.service, "mysql", () => openDriver(server));
  }
  for (const server of PG_SERVERS) {
    scenario(server.service, "postgres", POSTGRES, () => openPgIsolated(server));
    upgrade(server.service, "postgres", () => openPgIsolated(server));
    test(`${server.service}: the owner of an index name is read with its columns`, async () => {
      const runner = await openPgIsolated(server);
      try {
        await runner.query('CREATE TABLE a (b_c INTEGER, "Name" VARCHAR(20), n TEXT)');
        await runner.query("CREATE UNIQUE INDEX a_b_c_key ON a (b_c)");
        await runner.query('CREATE INDEX a_mixed_idx ON a (LOWER("Name"), LOWER(n), n DESC) INCLUDE (b_c)');
        const owner = async (name: string) => (await runner.query(OWNER_SQL, [name])).rows;
        expect(await owner("a_b_c_key")).toEqual([{ table_name: "a", is_unique: true, columns: "b_c" }]);
        expect(await owner("a_mixed_idx")).toEqual([
          { table_name: "a", is_unique: false, columns: 'lower("Name"::text)\nlower(n)\nn' },
        ]);
        // A table has the name: a row, whose NULL columns the driver leaves out.
        expect(await owner("a")).toEqual([{}]);
        expect(await owner("nothing")).toEqual([]);
      } finally {
        await runner.close();
      }
    });
  }
});
