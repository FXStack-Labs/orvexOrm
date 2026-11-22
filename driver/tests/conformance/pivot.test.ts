// driver/tests/conformance/pivot.test.ts
// attach() / detach() on a composite-key pivot (ARGUS A-01), on every server: the pivot SQL
// the Lua core sends (tests/golden/query.json, pivot.attach / pivot.detach) answers no insert
// id (null: MySQL's 0 and PostgreSQL's missing RETURNING), which the core must not take for
// a failure; a second attach is a UNIQUE_VIOLATION; detach deletes the link. The pivot is a
// temporary table of the test connection: nothing outlives the run.

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import type { BindValue } from "../../src/fivem/params";
import { assertPgServersUp, PG_SERVERS } from "../integration/pg-servers";
import { NO_TLS_SERVER } from "../integration/servers";
import { openPgDriver } from "./pg-support";
import { assertServersUp, codeOf, openDriver, SERVERS } from "./support";

type Dialect = "mysql" | "postgres";
type GoldenCase = { mysql: string; postgres: string; params: BindValue[] };
type WriteResult = { affectedRows: number; insertId?: unknown; rows: unknown[] };
type Runner = { query(sql: string, params?: readonly BindValue[]): Promise<unknown>; close(): void };

const GOLDEN: Record<string, GoldenCase> = JSON.parse(
  readFileSync(resolve(__dirname, "../../../tests/golden/query.json"), "utf8"),
);

const PIVOT_TABLE: Record<Dialect, string> = {
  mysql:
    "CREATE TEMPORARY TABLE `user_roles` (`user_id` INT NOT NULL, `role_id` INT NOT NULL, PRIMARY KEY (`user_id`, `role_id`))",
  postgres:
    'CREATE TEMPORARY TABLE "user_roles" ("user_id" INTEGER NOT NULL, "role_id" INTEGER NOT NULL, PRIMARY KEY ("user_id", "role_id"))',
};

function pivotCase(name: "pivot.attach" | "pivot.detach", dialect: Dialect): { sql: string; params: BindValue[] } {
  const entry = GOLDEN[name];
  if (!entry) throw new Error(`tests/golden/query.json has no ${name} case`);
  return { sql: entry[dialect], params: entry.params };
}

function pivotSuite(dialect: Dialect, label: string, open: () => Promise<Runner>): void {
  describe(label, () => {
    let runner: Runner;
    beforeAll(async () => {
      runner = await open();
      await runner.query(PIVOT_TABLE[dialect]);
    });
    afterAll(() => runner?.close());

    test("attach writes the link and answers no insert id", async () => {
      const attach = pivotCase("pivot.attach", dialect);
      const result = (await runner.query(attach.sql, attach.params)) as WriteResult;
      expect(result.affectedRows).toBe(1);
      expect(result.insertId ?? null).toBeNull();
      expect(result.rows).toEqual([]);
    });

    test("a second attach of the same link is a UNIQUE_VIOLATION", async () => {
      const attach = pivotCase("pivot.attach", dialect);
      expect(await codeOf(runner.query(attach.sql, attach.params))).toBe("UNIQUE_VIOLATION");
    });

    test("detach deletes the link, then finds nothing", async () => {
      const detach = pivotCase("pivot.detach", dialect);
      expect(((await runner.query(detach.sql, detach.params)) as WriteResult).affectedRows).toBe(1);
      expect(((await runner.query(detach.sql, detach.params)) as WriteResult).affectedRows).toBe(0);
    });
  });
}

describe("composite-key pivot", () => {
  beforeAll(async () => {
    await assertServersUp();
    await assertPgServersUp();
  });
  for (const server of [...SERVERS, NO_TLS_SERVER]) pivotSuite("mysql", server.service, () => openDriver(server));
  for (const server of PG_SERVERS) pivotSuite("postgres", server.service, () => openPgDriver(server));
});
