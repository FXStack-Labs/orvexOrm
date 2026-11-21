// driver/tests/unit/mysql/connection-split.test.ts
// Main authentication scenarios with every server packet delivered one byte per TCP write:
// no parser or state machine may assume that a packet arrives in one chunk.

import { afterEach, describe, expect, test } from "bun:test";
import { generateKeyPairSync } from "node:crypto";
import { connectMysql, type MysqlConnection } from "../../../src/mysql/connection";
import { type FakeServer, type Script, startFakeServer } from "../../support/fake-mysql-server";
import { tcpParams } from "../../support/mysql-connect-params";
import { authSwitch, errPacket, greeting, moreData, okPacket } from "../../support/mysql-packets";

const SLOW_TIMEOUT_MS = 15_000;

let server: FakeServer | undefined;
let connection: MysqlConnection | undefined;

afterEach(async () => {
  connection?.destroy();
  connection = undefined;
  await server?.close();
  server = undefined;
});

async function connectByteByByte(script: Script): Promise<MysqlConnection> {
  server = await startFakeServer(script, "127.0.0.1", { byteByByte: true });
  return connectMysql(tcpParams(server.port, { connectTimeoutMs: SLOW_TIMEOUT_MS }));
}

async function handshake(client: Parameters<Script>[0], plugin = "caching_sha2_password"): Promise<void> {
  await client.send(greeting({ plugin }), 0);
  await client.read();
}

describe("connectMysql: every server packet split byte by byte", () => {
  test("AuthSwitchRequest to mysql_native_password", async () => {
    connection = await connectByteByByte(async (client) => {
      await handshake(client);
      await client.reply(authSwitch("mysql_native_password", Buffer.from("ABCDEFGHIJKLMNOPQRST")));
      await client.read();
      await client.reply(okPacket());
    });
    expect(connection.authMethod).toBe("mysql_native_password");
  });

  test("caching_sha2_password fast path", async () => {
    connection = await connectByteByByte(async (client) => {
      await handshake(client);
      await client.reply(moreData(Buffer.from([0x03])));
      await client.reply(okPacket());
    });
    expect(connection.authMethod).toBe("caching_sha2_password/fast");
  });

  test(
    "caching_sha2_password full authentication through RSA (PEM key split)",
    async () => {
      const keys = generateKeyPairSync("rsa", {
        modulusLength: 2048,
        publicKeyEncoding: { type: "spki", format: "pem" },
        privateKeyEncoding: { type: "pkcs8", format: "pem" },
      });
      connection = await connectByteByByte(async (client) => {
        await handshake(client);
        await client.reply(moreData(Buffer.from([0x04])));
        await client.read();
        await client.reply(moreData(Buffer.from(keys.publicKey)));
        await client.read();
        await client.reply(okPacket());
      });
      expect(connection.authMethod).toBe("caching_sha2_password/full-rsa");
    },
    SLOW_TIMEOUT_MS,
  );

  test("ERR 1045 is AUTH_FAILED", async () => {
    await expect(
      connectByteByByte(async (client) => {
        await handshake(client);
        await client.reply(errPacket(1045, "28000", "Access denied for user 'orvex'@'localhost'"));
      }),
    ).rejects.toMatchObject({ code: "AUTH_FAILED", details: { dbCode: 1045, sqlState: "28000" } });
  });
});
