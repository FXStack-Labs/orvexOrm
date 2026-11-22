// driver/tests/unit/mysql/connection-coalesced.test.ts
// ARGUS A-02 at the connection level (G2 review): a write's OK (seq 1) and an idle ERR (seq 0)
// in one TCP chunk. query() must report the applied write, then the connection is no longer
// open, so the pool drops it and the next call gets a new connection.

import { afterEach, describe, expect, test } from "bun:test";
import { connectMysql, type MysqlConnection } from "../../../src/mysql/connection";
import { type FakeClient, type FakeServer, startFakeServer } from "../../support/fake-mysql-server";
import { tcpParams } from "../../support/mysql-connect-params";
import { errPacket, greeting, moreData, okPacket } from "../../support/mysql-packets";
import { ok } from "../../support/mysql-results";

let server: FakeServer | undefined;
let connection: MysqlConnection | undefined;

afterEach(async () => {
  connection?.destroy();
  connection = undefined;
  await server?.close();
  server = undefined;
});

function frame(seq: number, payload: Buffer): Buffer {
  const header = Buffer.alloc(4);
  header.writeUIntLE(payload.length, 0, 3);
  header[3] = seq;
  return Buffer.concat([header, payload]);
}

async function authenticateFast(client: FakeClient): Promise<void> {
  await client.send(greeting(), 0);
  await client.read();
  await client.reply(moreData(Buffer.from([0x03])));
  await client.reply(okPacket());
}

describe("MysqlConnection.query, OK and idle ERR in one chunk", () => {
  test("the write resolves with its affectedRows, then the connection is closed for the pool", async () => {
    server = await startFakeServer(async (client) => {
      await authenticateFast(client);
      await client.read();
      client.sendRaw(
        Buffer.concat([frame(1, ok({ affectedRows: 3 })), frame(0, errPacket(4031, "HY000", "idle timeout"))]),
      );
      await new Promise((resolve) => client.socket.once("close", resolve));
    });
    connection = await connectMysql(tcpParams(server.port));
    const result = await connection.query("UPDATE t SET a = 1", []);
    expect(result.affectedRows).toBe(3);
    await Bun.sleep(5);
    expect(connection.isOpen).toBe(false);
    await expect(connection.query("SELECT 1", [])).rejects.toMatchObject({ code: "CONNECTION_LOST" });
  });
});
