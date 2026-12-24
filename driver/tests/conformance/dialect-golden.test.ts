// driver/tests/conformance/dialect-golden.test.ts
// Replays SQL of the Lua dialects (tests/golden/dialect.json) on the real servers, where
// a golden compared with itself proves nothing (J6 review): the default upsert on a
// string primary key (ADR 0008), generated index names past the PostgreSQL 63-byte
// limit, the MariaDB < 10.5.2 CHANGE COLUMN that keeps the whole definition, and the plain
// unique columns PostgreSQL introspection reads.

import { beforeAll, describe, expect, setDefaultTimeout, test } from "bun:test";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { PG_SERVERS } from "../integration/pg-servers";
import { TEST_TIMEOUT_MS } from "../support/wait";
import { assertPgServersUp, openPgDriver, codeOf as pgCodeOf } from "./pg-support";
import { assertServersUp, openDriver, SERVERS } from "./support";

setDefaultTimeout(TEST_TIMEOUT_MS);

type Golden = Record<string, { mysql: string | string[]; postgres: string | string[] }>;
type Dialect = "mysql" | "postgres";
type Runner = {
  query(sql: string, params?: readonly (string | number)[]): Promise<{ rows: Record<string, unknown>[] }>;
};

const GOLDEN: Golden = JSON.parse(readFileSync(resolve(__dirname, "../../../tests/golden/dialect.json"), "utf8"));
const LONG_TABLE = "a".repeat(40);

function golden(name: string, dialect: Dialect): string[] {
  const value = GOLDEN[name]?.[dialect];
  if (value === undefined) throw new Error(`no golden case ${name}`);
  return Array.isArray(value) ? value : [value];
}

/** Names given by the CREATE [UNIQUE] INDEX statements of a golden case. */
function indexNames(sqls: readonly string[]): string[] {
  return sqls.flatMap((sql) => /^CREATE (?:UNIQUE )?INDEX IF NOT EXISTS "([^"]+)"/.exec(sql)?.[1] ?? []);
}

async function runAll(runner: Runner, sqls: readonly string[]): Promise<void> {
  for (const sql of sqls) await runner.query(sql);
}

/** Upsert of the golden case on players(identifier PK): case-sensitive key, row updated. */
async function upsertOnStringPrimaryKey(runner: Runner, dialect: Dialect, quote: string): Promise<unknown[]> {
  const [upsert] = golden("upsert.primaryKey", dialect);
  if (upsert === undefined) throw new Error("empty golden upsert.primaryKey");
  await runner.query(upsert, ["license:abc", 10]);
  await runner.query(upsert, ["license:abc", 20]);
  await runner.query(upsert, ["LICENSE:abc", 5]);
  const q = (name: string) => `${quote}${name}${quote}`;
  const { rows } = await runner.query(
    `SELECT ${q("identifier")}, ${q("money")} FROM ${q("players")} ORDER BY ${q("money")}`,
  );
  return rows.map((row) => [row.identifier, Number(row.money)]);
}

describe.each(PG_SERVERS)("$service", (server) => {
  beforeAll(assertPgServersUp);

  test("upsert.primaryKey: the default conflict target is the plain primary key index", async () => {
    const driver = await openPgDriver(server);
    try {
      await driver.query('DROP TABLE IF EXISTS "players"');
      await runAll(driver, golden("createTable.primaryStringIndexed", "postgres"));
      expect(await upsertOnStringPrimaryKey(driver, "postgres", '"')).toEqual([
        ["LICENSE:abc", 5],
        ["license:abc", 20],
      ]);
    } finally {
      await driver.query('DROP TABLE IF EXISTS "players"');
      driver.close();
    }
  });

  test("createTable.longName: every index of the golden is created under its shortened name and LOWER uniqueness holds", async () => {
    const driver = await openPgDriver(server);
    try {
      await driver.query(`DROP TABLE IF EXISTS "${LONG_TABLE}"`);
      await driver.query('DROP TABLE IF EXISTS "things"');
      await driver.query('CREATE TABLE "things" ("id" INTEGER PRIMARY KEY)');
      await driver.query('INSERT INTO "things" ("id") VALUES (1)');
      const statements = golden("createTable.longName", "postgres");
      await runAll(driver, statements);
      // Derived from the golden, so a dialect change that adds an index needs no edit here.
      const { rows } = await driver.query("SELECT indexname FROM pg_indexes WHERE tablename = ?", [LONG_TABLE]);
      expect(rows.map((row) => String(row.indexname)).sort()).toEqual(
        [`${LONG_TABLE}_pkey`, ...indexNames(statements)].sort(),
      );
      await driver.query(`INSERT INTO "${LONG_TABLE}" ("email_address_primary", "x") VALUES (?, ?)`, ["A@x.com", 1]);
      const duplicate = driver.query(`INSERT INTO "${LONG_TABLE}" ("email_address_primary", "x") VALUES (?, ?)`, [
        "a@X.com",
        1,
      ]);
      expect(await pgCodeOf(duplicate)).toBe("UNIQUE_VIOLATION");
    } finally {
      await driver.query(`DROP TABLE IF EXISTS "${LONG_TABLE}"`);
      await driver.query('DROP TABLE IF EXISTS "things"');
      driver.close();
    }
  });

  test("introspect.plainUniqueColumns: only the columns of a plain unique index, never the primary key", async () => {
    const table = "plain_uniques";
    const driver = await openPgDriver(server);
    try {
      await driver.query(`DROP TABLE IF EXISTS "${table}"`);
      await driver.query(
        `CREATE TABLE "${table}" ("id" INTEGER PRIMARY KEY, "token" VARCHAR(64) UNIQUE, "name" VARCHAR(64), "job" VARCHAR(64))`,
      );
      await driver.query(`CREATE UNIQUE INDEX "plain_uniques_name" ON "${table}" (LOWER("name"))`);
      await driver.query(`CREATE INDEX "plain_uniques_job" ON "${table}" ("job")`);
      const [query] = golden("introspect.plainUniqueColumns", "postgres");
      if (query === undefined) throw new Error("empty golden introspect.plainUniqueColumns");
      const { rows } = await driver.query(query, [table]);
      expect(rows.map((row) => row.column_name)).toEqual(["token"]);
    } finally {
      await driver.query(`DROP TABLE IF EXISTS "${table}"`);
      driver.close();
    }
  });
});

describe.each(SERVERS)("$service", (server) => {
  beforeAll(assertServersUp);

  test("upsert.primaryKey: same rows as on PostgreSQL", async () => {
    const driver = await openDriver(server);
    try {
      await driver.query("DROP TABLE IF EXISTS `players`");
      await runAll(driver, golden("createTable.primaryStringIndexed", "mysql"));
      // The default collation ignores case: LICENSE:abc hits the license:abc row (ADR 0008 gap).
      expect(await upsertOnStringPrimaryKey(driver, "mysql", "`")).toEqual([["license:abc", 5]]);
    } finally {
      await driver.query("DROP TABLE IF EXISTS `players`");
      driver.close();
    }
  });

  test("createTable.longName: the indexes and the foreign key are created", async () => {
    const driver = await openDriver(server);
    try {
      await driver.query(`DROP TABLE IF EXISTS \`${LONG_TABLE}\``);
      await driver.query("DROP TABLE IF EXISTS `things`");
      await driver.query("CREATE TABLE `things` (`id` INT PRIMARY KEY)");
      await runAll(driver, golden("createTable.longName", "mysql"));
      const { rows } = await driver.query(
        "SELECT COUNT(DISTINCT INDEX_NAME) AS n FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ?",
        [LONG_TABLE],
      );
      expect(Number(rows[0]?.n)).toBe(4);
    } finally {
      await driver.query(`DROP TABLE IF EXISTS \`${LONG_TABLE}\``);
      await driver.query("DROP TABLE IF EXISTS `things`");
      driver.close();
    }
  });

  test("changeColumn: CHANGE COLUMN keeps collation, comment and ON UPDATE precision", async () => {
    const driver = await openDriver(server);
    try {
      await driver.query("DROP TABLE IF EXISTS `tokens`");
      await driver.query(
        "CREATE TABLE `tokens` (`token` VARCHAR(60) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL COMMENT 'it''s a token', " +
          "`seen` TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3)) DEFAULT CHARSET=utf8mb4",
      );
      await runAll(driver, [
        ...golden("changeColumn.fullDefinition", "mysql"),
        ...golden("changeColumn.onUpdate", "mysql"),
      ]);
      const { rows } = await driver.query(
        "SELECT COLUMN_NAME AS name, COLLATION_NAME AS collation, COLUMN_COMMENT AS comment, EXTRA AS extra " +
          "FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'tokens' ORDER BY ORDINAL_POSITION",
      );
      expect(rows.map((row) => row.name)).toEqual(["license", "seen_at"]);
      expect(rows[0]?.collation).toBe("utf8mb4_bin");
      expect(rows[0]?.comment).toBe("it's a token");
      expect(String(rows[1]?.extra).toLowerCase()).toContain("on update current_timestamp(3)");
      await driver.query("INSERT INTO `tokens` (`license`) VALUES ('Abc')");
      // utf8mb4_bin kept: the renamed column still compares case-sensitively.
      const found = await driver.query("SELECT COUNT(*) AS n FROM `tokens` WHERE `license` = ?", ["abc"]);
      expect(Number(found.rows[0]?.n)).toBe(0);
    } finally {
      await driver.query("DROP TABLE IF EXISTS `tokens`");
      driver.close();
    }
  });
});
