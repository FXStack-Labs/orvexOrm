// driver/tests/conformance/timezone-session.test.ts
// ARGUS A-14 (ADR 0007, amended): a server whose time_zone is not UTC, with no SET issued by
// the caller. With timezone=utc or an offset, the driver sets the session time_zone when it
// opens the connection, as it sends TimeZone to PostgreSQL, so a TIMESTAMP reads as its true
// instant. With timezone=local (the default, oxmysql compatible) the session keeps the
// server's time_zone.

import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { join } from "node:path";
import type { MysqlConnection } from "../../src/mysql/connection";
import { DOCKER_DIR, type Server } from "../integration/servers";
import { assertServersUp, type Oracle, openDriver, openOracle, SERVERS, setup } from "./support";

beforeAll(assertServersUp);

const SERVER_TIME_ZONE = "-05:00";

/** Sets the global time_zone as root (test setup only; the test user cannot). */
function setGlobalTimeZone(server: Server, zone: string): void {
  const client = server.flavor === "mariadb" ? "mariadb" : "mysql";
  const run = Bun.spawnSync([
    "docker",
    "compose",
    "-f",
    join(DOCKER_DIR, "compose.yml"),
    "exec",
    "-T",
    server.service,
    client,
    "-uroot",
    "-porvex-root",
    "-e",
    `SET GLOBAL time_zone = '${zone}'`,
  ]);
  if (run.exitCode !== 0) throw new Error(`SET GLOBAL time_zone failed on ${server.service}: ${run.stderr}`);
}

describe.each(SERVERS)("$service, server time_zone -05:00", (server) => {
  const opened: MysqlConnection[] = [];
  let oracle: Oracle;

  beforeAll(async () => {
    oracle = await openOracle(server);
    await setup(
      oracle,
      "SET time_zone = '+00:00'",
      "DROP TABLE IF EXISTS conf_tz_session",
      "CREATE TABLE conf_tz_session (id INT PRIMARY KEY, ts TIMESTAMP(3) NULL)",
      "INSERT INTO conf_tz_session VALUES (1, '2024-07-01 12:00:00.250')",
    );
    setGlobalTimeZone(server, SERVER_TIME_ZONE);
    for (const query of ["timezone=utc", "timezone=+02:00", ""]) opened.push(await openDriver(server, query));
    // New sessions take the global value from now on; put it back before other suites run.
    setGlobalTimeZone(server, "SYSTEM");
  });

  afterAll(async () => {
    for (const connection of opened) connection.close();
    await oracle?.query("DROP TABLE IF EXISTS conf_tz_session");
    await oracle?.end();
  });

  async function sessionZone(connection: MysqlConnection): Promise<unknown> {
    return (await connection.query("SELECT @@session.time_zone AS tz")).rows[0]?.tz;
  }

  test("timezone=utc: session time_zone +00:00 and the true instant of TIMESTAMP, without a manual SET", async () => {
    const utc = opened[0] as MysqlConnection;
    expect(await sessionZone(utc)).toBe("+00:00");
    for (const params of [[], [1]]) {
      const sql =
        params.length === 0
          ? "SELECT ts FROM conf_tz_session WHERE id = 1"
          : "SELECT ts FROM conf_tz_session WHERE id = ?";
      expect((await utc.query(sql, params)).rows).toEqual([{ ts: Date.UTC(2024, 6, 1, 12, 0, 0, 250) }]);
    }
  });

  test("timezone=+02:00: session time_zone +02:00, same instant", async () => {
    const offset = opened[1] as MysqlConnection;
    expect(await sessionZone(offset)).toBe("+02:00");
    expect((await offset.query("SELECT ts FROM conf_tz_session WHERE id = ?", [1])).rows).toEqual([
      { ts: Date.UTC(2024, 6, 1, 12, 0, 0, 250) },
    ]);
  });

  test("timezone=local: the session keeps the server time_zone (oxmysql behaviour)", async () => {
    expect(await sessionZone(opened[2] as MysqlConnection)).toBe(SERVER_TIME_ZONE);
  });
});
