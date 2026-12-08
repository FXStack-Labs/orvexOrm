// driver/tests/unit/mysql/connection-session.test.ts
// What a hostile or misbehaving server can do around the authentication: old versions,
// forged clear-text greetings, oversized handshake packets, unsolicited packets once the
// connection is idle, and a server that stops answering a command.

import { afterEach, describe, expect, test } from "bun:test";
import { connectMysql, type MysqlConnection } from "../../../src/mysql/connection";
import { type FakeClient, type FakeServer, type Script, startFakeServer } from "../../support/fake-mysql-server";
import { REMOTE_VERIFY_FULL, tcpParams } from "../../support/mysql-connect-params";
import { authSwitch, errPacket, greeting, moreData, okPacket } from "../../support/mysql-packets";

let server: FakeServer | undefined;
let connection: MysqlConnection | undefined;

afterEach(async () => {
  connection?.destroy();
  connection = undefined;
  await server?.close();
  server = undefined;
});

async function serve(script: Script): Promise<FakeServer> {
  server = await startFakeServer(script);
  return server;
}

async function authenticateFast(client: FakeClient): Promise<void> {
  await client.send(greeting(), 0);
  await client.read();
  await client.reply(moreData(Buffer.from([0x03])));
  await client.reply(okPacket());
}

describe("connectMysql: server version", () => {
  test.each(["5.7.44", "5.5.5-10.3.39-MariaDB"])("%s is refused before any credential is sent", async (version) => {
    let responded = false;
    const fake = await serve(async (client) => {
      await client.send(greeting({ version }), 0);
      await client.read();
      responded = true;
    });
    await expect(connectMysql(tcpParams(fake.port))).rejects.toMatchObject({
      code: "CONNECT_FAILED",
      message: expect.stringContaining("MySQL 8.0 or MariaDB 10.4"),
    });
    await Bun.sleep(20);
    expect(responded).toBe(false);
    expect(fake.bytesReceived()).toBe(0);
  });
});

describe("connectMysql: forged or oversized handshake packets", () => {
  test("an ERR greeting before TLS keeps the errno but drops the server text", async () => {
    const fake = await serve(async (client) => {
      await client.send(errPacket(1045, "28000", "Access denied (forged by a man in the middle)"), 0);
    });
    const error = await connectMysql(tcpParams(fake.port, { tls: REMOTE_VERIFY_FULL })).catch((caught) => caught);
    expect(error).toMatchObject({ code: "CONNECT_FAILED", details: { dbCode: 1045 } });
    expect((error as { details: { dbMessage?: string } }).details.dbMessage).toBeUndefined();
  });

  test("an AuthSwitchRequest with a short scramble is a protocol error, nothing answered", async () => {
    let answered = false;
    const fake = await serve(async (client) => {
      await client.send(greeting(), 0);
      await client.read();
      await client.reply(authSwitch("mysql_native_password", Buffer.from("short")));
      await client.read();
      answered = true;
    });
    await expect(connectMysql(tcpParams(fake.port))).rejects.toMatchObject({ code: "PROTOCOL_ERROR" });
    await Bun.sleep(20);
    expect(answered).toBe(false);
  });

  test("a packet announced above 64 KiB during the handshake is refused before it arrives", async () => {
    const fake = await serve(async (client) => {
      await client.send(greeting(), 0);
      await client.read();
      client.sendRaw(Buffer.from([0x00, 0x00, 0x02, 0x02]));
    });
    await expect(connectMysql(tcpParams(fake.port, { connectTimeoutMs: 1000 }))).rejects.toMatchObject({
      code: "PROTOCOL_ERROR",
    });
  });
});

describe("MysqlConnection: idle connection", () => {
  test("an unsolicited ERR (4031, idle timeout) fails the connection as CONNECTION_LOST", async () => {
    const fake = await serve(async (client) => {
      await authenticateFast(client);
      await Bun.sleep(20);
      await client.send(errPacket(4031, "HY000", "The client was disconnected by the server"), 0);
    });
    connection = await connectMysql(tcpParams(fake.port));
    await Bun.sleep(80);
    await expect(connection.ping()).rejects.toMatchObject({
      code: "CONNECTION_LOST",
      details: { dbCode: 4031, retryable: true },
    });
    expect(fake.scriptErrors()).toEqual([]);
  });

  test("an unsolicited OK is never taken as the answer of the next command", async () => {
    const fake = await serve(async (client) => {
      await authenticateFast(client);
      await Bun.sleep(20);
      // The sequence id that would follow the authentication: framing alone accepts it.
      await client.reply(okPacket());
    });
    connection = await connectMysql(tcpParams(fake.port));
    await Bun.sleep(80);
    await expect(connection.ping()).rejects.toMatchObject({ code: "PROTOCOL_ERROR" });
  });

  test("COM_PING without an answer fails after the command timeout and closes the socket", async () => {
    const fake = await serve(async (client) => {
      await authenticateFast(client);
      await client.read();
    });
    connection = await connectMysql(tcpParams(fake.port, { commandTimeoutMs: 150 }));
    const started = Date.now();
    await expect(connection.ping()).rejects.toMatchObject({
      code: "CONNECTION_LOST",
      details: { retryable: true },
    });
    expect(Date.now() - started).toBeLessThan(1500);
    await expect(connection.ping()).rejects.toMatchObject({ code: "CONNECTION_LOST" });
  });

  test.each([
    ["an unknown packet", [0x01]],
    ["a truncated ERR", [0xff]],
    ["a truncated OK", [0x00]],
  ])("COM_PING answered by %s is PROTOCOL_ERROR and the connection is not reused", async (_name, bytes) => {
    const fake = await serve(async (client) => {
      await authenticateFast(client);
      await client.read();
      await client.reply(Buffer.from(bytes));
    });
    connection = await connectMysql(tcpParams(fake.port));
    await expect(connection.ping()).rejects.toMatchObject({ code: "PROTOCOL_ERROR" });
    expect(connection.isOpen).toBe(false);
  });

  test("COM_PING answered by a well-formed ERR is DB_ERROR and the connection stays usable", async () => {
    const fake = await serve(async (client) => {
      await authenticateFast(client);
      await client.read();
      await client.reply(errPacket(1053, "08S01", "Server shutdown in progress"));
      await client.read();
      await client.reply(okPacket());
    });
    connection = await connectMysql(tcpParams(fake.port));
    await expect(connection.ping()).rejects.toMatchObject({ code: "DB_ERROR", details: { dbCode: 1053 } });
    expect(connection.isOpen).toBe(true);
    await connection.ping();
  });

  test("two pings in a row reuse the connection", async () => {
    const fake = await serve(async (client) => {
      await authenticateFast(client);
      for (let index = 0; index < 2; index += 1) {
        await client.read();
        await client.reply(okPacket());
      }
    });
    connection = await connectMysql(tcpParams(fake.port));
    await connection.ping();
    await connection.ping();
  });
});

describe("MysqlConnection.isOpen (pool health)", () => {
  test("turns false once the server closes an idle connection", async () => {
    const fake = await serve(async (client) => {
      await authenticateFast(client);
      await Bun.sleep(10);
      client.close();
    });
    connection = await connectMysql(tcpParams(fake.port));
    expect(connection.isOpen).toBe(true);
    await Bun.sleep(60);
    expect(connection.isOpen).toBe(false);
  });

  test("is false after destroy", async () => {
    const fake = await serve(authenticateFast);
    connection = await connectMysql(tcpParams(fake.port));
    connection.destroy();
    expect(connection.isOpen).toBe(false);
  });
});
