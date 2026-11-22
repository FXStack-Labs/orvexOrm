// driver/tests/unit/mysql/statement-counters.test.ts
// Hit rate of the prepared statement cache (plan 2.0 R9, J12): every connection adds its
// lookups to the counters the driver shares with it, so stats() survives pool churn.

import { afterEach, expect, test } from "bun:test";
import { connectMysql, type MysqlConnection } from "../../../src/mysql/connection";
import { COLUMN_TYPE as T } from "../../../src/mysql/constants";
import { StatementCounters } from "../../../src/mysql/statements";
import { type FakeClient, type FakeServer, startFakeServer } from "../../support/fake-mysql-server";
import { tcpParams } from "../../support/mysql-connect-params";
import { greeting, moreData, okPacket } from "../../support/mysql-packets";
import { columnCount, columnDef, eof, prepareOk } from "../../support/mysql-results";

let server: FakeServer | undefined;
let connection: MysqlConnection | undefined;

afterEach(async () => {
  connection?.destroy();
  connection = undefined;
  await server?.close();
  server = undefined;
});

const ID = { name: "id", type: T.LONG };

async function authenticateFast(client: FakeClient): Promise<void> {
  await client.send(greeting(), 0);
  await client.read();
  await client.reply(moreData(Buffer.from([0x03])));
  await client.reply(okPacket());
}

async function answerPrepare(client: FakeClient, id: number): Promise<void> {
  await client.read();
  for (const packet of [prepareOk(id, 1, 1), columnDef({ name: "?", type: T.VAR_STRING }), columnDef(ID)]) {
    await client.reply(packet);
  }
}

async function answerEmptyRows(client: FakeClient): Promise<void> {
  await client.read();
  for (const packet of [columnCount(1), columnDef(ID), eof()]) await client.reply(packet);
}

test("counts a miss for each prepare and a hit for each reuse", async () => {
  const counters = new StatementCounters();
  server = await startFakeServer(async (client) => {
    await authenticateFast(client);
    await answerPrepare(client, 1);
    await answerEmptyRows(client);
    await answerEmptyRows(client);
    await answerPrepare(client, 2);
    await answerEmptyRows(client);
  });
  connection = await connectMysql(tcpParams(server.port, { statementCounters: counters }));
  await connection.query("SELECT id FROM t WHERE id = ?", [1]);
  await connection.query("SELECT id FROM t WHERE id = ?", [2]);
  await connection.query("SELECT id FROM u WHERE id = ?", [3]);
  expect(counters.snapshot()).toEqual({ hits: 1, misses: 2 });
});

test("a query without params does not touch the cache", async () => {
  const counters = new StatementCounters();
  server = await startFakeServer(async (client) => {
    await authenticateFast(client);
    await client.read();
    await client.reply(okPacket());
  });
  connection = await connectMysql(tcpParams(server.port, { statementCounters: counters }));
  await connection.query("DO 1");
  expect(counters.snapshot()).toEqual({ hits: 0, misses: 0 });
});
