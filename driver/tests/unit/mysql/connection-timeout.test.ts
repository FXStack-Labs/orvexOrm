// driver/tests/unit/mysql/connection-timeout.test.ts
// Query timeout (plan §3.6): QUERY_TIMEOUT at once, KILL QUERY through the canceller, the
// connection kept out of use until both the command and the kill are over, at most a grace
// period, else destroyed.

import { afterEach, describe, expect, test } from "bun:test";
import { connectMysql, type MysqlConnection, type QueryCanceller } from "../../../src/mysql/connection";
import { COLUMN_TYPE as T } from "../../../src/mysql/constants";
import { type FakeClient, type FakeServer, type Script, startFakeServer } from "../../support/fake-mysql-server";
import { tcpParams } from "../../support/mysql-connect-params";
import { errPacket, greeting, moreData, okPacket } from "../../support/mysql-packets";
import { columnDef, prepareOk } from "../../support/mysql-results";

const COM_PING = 0x0e;
const COM_STMT_PREPARE = 0x16;
const COM_STMT_EXECUTE = 0x17;
const COM_STMT_CLOSE = 0x19;

let server: FakeServer | undefined;
let connection: MysqlConnection | undefined;

afterEach(async () => {
  connection?.destroy();
  connection = undefined;
  await server?.close();
  server = undefined;
});

type Gate = { readonly promise: Promise<void>; open(): void };

function gate(): Gate {
  let open = (): void => undefined;
  const promise = new Promise<void>((resolve) => {
    open = resolve;
  });
  return { promise, open };
}

async function open(script: Script): Promise<MysqlConnection> {
  server = await startFakeServer(async (client: FakeClient) => {
    await client.send(greeting({ connectionId: 77 }), 0);
    await client.read();
    await client.reply(moreData(Buffer.from([0x03])));
    await client.reply(okPacket());
    await script(client);
  });
  connection = await connectMysql(tcpParams(server.port, { cancelGraceMs: 300 }));
  return connection;
}

describe("query timeout", () => {
  test("QUERY_TIMEOUT on time, KILL asked for the connection id, then reusable", async () => {
    const killed = gate();
    const killedIds: number[] = [];
    const canceller: QueryCanceller = {
      cancel(connectionId) {
        killedIds.push(connectionId);
        killed.open();
        return Promise.resolve();
      },
    };
    const conn = await open(async (client) => {
      await client.read();
      await killed.promise;
      await client.reply(errPacket(1317, "70100", "Query execution was interrupted"));
      await client.read();
      await client.reply(okPacket());
    });
    const started = Date.now();
    await expect(conn.query("SELECT SLEEP(5)", [], { timeoutMs: 100, canceller })).rejects.toMatchObject({
      code: "QUERY_TIMEOUT",
      message: "query timed out after 100 ms",
      details: { retryable: true },
    });
    expect(Date.now() - started).toBeLessThan(250);
    expect(killedIds).toEqual([77]);
    expect(conn.state).toBe("cancelling");
    await expect(conn.query("DO 1")).rejects.toMatchObject({ code: "INTERNAL_ERROR" });
    expect(await conn.idle()).toBe(true);
    await conn.ping();
  });

  test("the connection waits for the KILL to finish even when the query ended first", async () => {
    const killDone = gate();
    let killFinished = false;
    const canceller: QueryCanceller = {
      cancel: () =>
        killDone.promise.then(() => {
          killFinished = true;
        }),
    };
    const conn = await open(async (client) => {
      await client.read();
      await Bun.sleep(120);
      await client.reply(okPacket());
    });
    await expect(conn.query("DO SLEEP(1)", [], { timeoutMs: 50, canceller })).rejects.toMatchObject({
      code: "QUERY_TIMEOUT",
    });
    await Bun.sleep(150);
    expect(conn.state).toBe("cancelling");
    killDone.open();
    expect(await conn.idle()).toBe(true);
    expect(killFinished).toBe(true);
  });

  test("a timeout during PREPARE: the EXECUTE is never sent, the connection is reused", async () => {
    const prepareSeen = gate();
    const commands: number[] = [];
    const conn = await open(async (client) => {
      commands.push((await client.read()).payload[0] ?? -1);
      prepareSeen.open();
      await Bun.sleep(120);
      await client.reply(prepareOk(1, 0, 1));
      await client.reply(columnDef({ name: "?", type: T.VAR_STRING }));
      const next = (await client.read()).payload;
      commands.push(next[0] ?? -1);
      await client.reply(okPacket());
    });
    const canceller: QueryCanceller = { cancel: () => Promise.resolve() };
    await expect(conn.query("UPDATE t SET a = ?", [1], { timeoutMs: 50, canceller })).rejects.toMatchObject({
      code: "QUERY_TIMEOUT",
    });
    await prepareSeen.promise;
    expect(await conn.idle()).toBe(true);
    await conn.ping();
    expect(commands).toEqual([COM_STMT_PREPARE, COM_PING]);
  });

  test("error 1615 after the timeout: the statement is closed at the start of the next query", async () => {
    const killed = gate();
    const commands: string[] = [];
    const record = (payload: Buffer): void => {
      const kind = payload[0];
      commands.push(kind === COM_STMT_CLOSE ? `close ${payload.readUInt32LE(1)}` : `command ${kind}`);
    };
    const conn = await open(async (client) => {
      record((await client.read()).payload);
      await client.reply(prepareOk(1, 0, 1));
      await client.reply(columnDef({ name: "?", type: T.VAR_STRING }));
      record((await client.read()).payload);
      await killed.promise;
      await client.reply(errPacket(1615, "HY000", "Prepared statement needs to be re-prepared"));
      // The next query, whatever the order of its commands: COM_STMT_CLOSE has no answer.
      for (;;) {
        const { payload } = await client.read();
        record(payload);
        if (payload[0] === COM_STMT_PREPARE) {
          await client.reply(prepareOk(2, 0, 1));
          await client.reply(columnDef({ name: "?", type: T.VAR_STRING }));
        }
        if (payload[0] === COM_STMT_EXECUTE) break;
      }
      await client.reply(okPacket());
    });
    const canceller: QueryCanceller = {
      cancel: () => {
        killed.open();
        return Promise.resolve();
      },
    };
    await expect(conn.query("UPDATE t SET a = ?", [1], { timeoutMs: 50, canceller })).rejects.toMatchObject({
      code: "QUERY_TIMEOUT",
    });
    expect(await conn.idle()).toBe(true);
    await conn.query("DO ?", [2]);
    expect(commands).toEqual([
      `command ${COM_STMT_PREPARE}`,
      `command ${COM_STMT_EXECUTE}`,
      "close 1",
      `command ${COM_STMT_PREPARE}`,
      `command ${COM_STMT_EXECUTE}`,
    ]);
  });

  test("no canceller: the connection is destroyed", async () => {
    const conn = await open(async (client) => {
      await client.read();
    });
    await expect(conn.query("DO SLEEP(1)", [], { timeoutMs: 50 })).rejects.toMatchObject({ code: "QUERY_TIMEOUT" });
    expect(await conn.idle()).toBe(false);
    expect(conn.state).toBe("closed");
  });

  test("the canceller refuses (queue full): the connection is destroyed", async () => {
    const conn = await open(async (client) => {
      await client.read();
    });
    const canceller: QueryCanceller = { cancel: () => null };
    await expect(conn.query("DO SLEEP(1)", [], { timeoutMs: 50, canceller })).rejects.toMatchObject({
      code: "QUERY_TIMEOUT",
    });
    expect(await conn.idle()).toBe(false);
  });

  test("the server never finishes after the KILL: destroyed after the grace period", async () => {
    const conn = await open(async (client) => {
      await client.read();
    });
    const canceller: QueryCanceller = { cancel: () => Promise.resolve() };
    await expect(conn.query("DO SLEEP(1)", [], { timeoutMs: 50, canceller })).rejects.toMatchObject({
      code: "QUERY_TIMEOUT",
    });
    const started = Date.now();
    expect(await conn.idle()).toBe(false);
    expect(Date.now() - started).toBeGreaterThanOrEqual(200);
  });

  test("a query that ends in time is not cancelled", async () => {
    let asked = false;
    const conn = await open(async (client) => {
      await client.read();
      await client.reply(okPacket());
    });
    const canceller: QueryCanceller = {
      cancel: () => {
        asked = true;
        return Promise.resolve();
      },
    };
    await conn.query("DO 1", [], { timeoutMs: 1000, canceller });
    expect(asked).toBe(false);
    expect(conn.state).toBe("idle");
  });
});
