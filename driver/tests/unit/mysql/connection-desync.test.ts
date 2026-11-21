// driver/tests/unit/mysql/connection-desync.test.ts
// A command that fails while its result is still arriving closes the connection: the rest
// of that result must never be read as the answer of the next command (J5 review, MySQL
// side of the PostgreSQL desync finding).

import { afterEach, describe, expect, test } from "bun:test";
import { connectMysql, type MysqlConnection } from "../../../src/mysql/connection";
import { COLUMN_TYPE as T } from "../../../src/mysql/constants";
import { type FakeClient, type FakeServer, startFakeServer } from "../../support/fake-mysql-server";
import { tcpParams } from "../../support/mysql-connect-params";
import { greeting, moreData, okPacket } from "../../support/mysql-packets";
import { type ColumnSpec, columnCount, columnDef, eof, textRow } from "../../support/mysql-results";

let server: FakeServer | undefined;
let connection: MysqlConnection | undefined;

afterEach(async () => {
  connection?.destroy();
  connection = undefined;
  await server?.close();
  server = undefined;
});

const ID: ColumnSpec = { name: "id", type: T.LONG };

async function authenticateFast(client: FakeClient): Promise<void> {
  await client.send(greeting(), 0);
  await client.read();
  await client.reply(moreData(Buffer.from([0x03])));
  await client.reply(okPacket());
}

describe("an error in the middle of a result", () => {
  test("a malformed value: PROTOCOL_ERROR, the connection closes and is never reused", async () => {
    server = await startFakeServer(async (client) => {
      await authenticateFast(client);
      await client.read();
      for (const packet of [columnCount(1), columnDef(ID), textRow(["not a number"]), textRow(["2"]), eof()]) {
        await client.reply(packet);
      }
    });
    connection = await connectMysql(tcpParams(server.port));
    await expect(connection.query("SELECT id FROM t")).rejects.toMatchObject({ code: "PROTOCOL_ERROR" });
    expect(connection.isOpen).toBe(false);
    expect(connection.state).toBe("closed");
    await expect(connection.query("SELECT 1")).rejects.toMatchObject({ code: "CONNECTION_LOST" });
  });
});
