// driver/tests/unit/postgres/connection-coalesced.test.ts
// ARGUS A-02 at the connection level (G2 review): the last answer of a write and a FATAL
// ErrorResponse in one TCP chunk. query() must report the applied write, then the connection
// is no longer open, so the pool drops it and the next call gets a new connection.

import { afterEach, describe, expect, test } from "bun:test";
import { connectPostgres, type PostgresConnection } from "../../../src/postgres/connection";
import { acceptStartup, type FakePgServer, pg, startFakePgServer } from "../../support/fake-pg-server";
import { pgParams } from "../../support/pg-connect-params";

let server: FakePgServer | undefined;
let connection: PostgresConnection | undefined;

afterEach(async () => {
  connection?.destroy();
  connection = undefined;
  await server?.close();
  server = undefined;
});

describe("PostgresConnection.query, last answer and FATAL in one chunk", () => {
  test("the write resolves with its affectedRows, then the connection is closed for the pool", async () => {
    server = await startFakePgServer(async (client) => {
      await acceptStartup(client);
      await client.readUntil("S");
      client.sendRaw(
        Buffer.concat([
          pg.parseComplete(),
          pg.bindComplete(),
          pg.noData(),
          pg.complete("UPDATE 3"),
          pg.ready("I"),
          pg.error("57P01", "terminating connection due to administrator command", "FATAL"),
        ]),
      );
      await new Promise((resolve) => client.socket.once("close", resolve));
    });
    connection = await connectPostgres(pgParams(server.port));
    const result = await connection.query("UPDATE t SET a = ?", [1]);
    expect(result.affectedRows).toBe(3);
    await Bun.sleep(5);
    expect(connection.isOpen).toBe(false);
    await expect(connection.query("SELECT 1", [])).rejects.toMatchObject({ code: "CONNECTION_LOST" });
  });
});
