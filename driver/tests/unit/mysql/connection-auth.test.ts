// driver/tests/unit/mysql/connection-auth.test.ts
// Handshake and authentication against the scripted fake server.

import { afterEach, describe, expect, test } from "bun:test";
import { constants, generateKeyPairSync, privateDecrypt } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { connectMysql, type MysqlConnection } from "../../../src/mysql/connection";
import { CAPABILITIES as C, COLUMN_FLAG, COLUMN_TYPE } from "../../../src/mysql/constants";
import { PacketReader } from "../../../src/transport/packet-reader";
import {
  type FakeClient,
  type FakeServer,
  type Script,
  startFakeServer,
  startFakeSocketServer,
} from "../../support/fake-mysql-server";
import { PASSWORD, SOCKET_CLEAR, tcpParams } from "../../support/mysql-connect-params";
import {
  authSwitch,
  errPacket,
  greeting,
  MYSQL_SERVER_CAPS,
  moreData,
  NONCE,
  nativeMatches,
  okPacket,
  sha2Matches,
} from "../../support/mysql-packets";
import { textResult } from "../../support/mysql-results";

type HandshakeResponse = {
  caps: number;
  charset: number;
  user: string;
  auth: Buffer;
  database: string | null;
  plugin: string;
};

function parseResponse(payload: Buffer): HandshakeResponse {
  const reader = new PacketReader(payload);
  const caps = reader.u32();
  reader.u32();
  const charset = reader.u8();
  reader.bytes(23);
  const user = reader.nulString();
  const auth = reader.lenencBytes();
  const database = caps & C.CONNECT_WITH_DB ? reader.nulString() : null;
  return { caps, charset, user, auth, database, plugin: reader.nulString() };
}

let server: FakeServer | undefined;
let connection: MysqlConnection | undefined;

afterEach(async () => {
  connection?.destroy();
  connection = undefined;
  // A failed expect inside a script only blocks its reply: report it instead of a bare timeout.
  const errors = server?.scriptErrors() ?? [];
  await server?.close();
  server = undefined;
  expect(errors).toEqual([]);
});

async function serve(script: Script): Promise<FakeServer> {
  server = await startFakeServer(script);
  return server;
}

async function handshake(client: FakeClient, plugin = "caching_sha2_password", version = "8.4.13") {
  await client.send(greeting({ plugin, version }), 0);
  return parseResponse((await client.read()).payload);
}

async function answerPing(client: FakeClient): Promise<void> {
  const ping = await client.read();
  expect(ping.seq).toBe(0);
  expect([...ping.payload]).toEqual([0x0e]);
  await client.reply(okPacket());
}

/** MariaDB only: the 64-bit thread id, read once after authentication. */
async function answerConnectionId(client: FakeClient, id: string): Promise<void> {
  const query = await client.read();
  expect(query.payload.subarray(1).toString()).toBe("SELECT CONNECTION_ID()");
  const column = { name: "CONNECTION_ID()", type: COLUMN_TYPE.LONGLONG, flags: COLUMN_FLAG.UNSIGNED };
  for (const packet of textResult([column], [[id]])) await client.reply(packet);
}

describe("connectMysql: MariaDB connection id", () => {
  test("read with CONNECTION_ID(): the 32-bit greeting field may be truncated", async () => {
    const fake = await serve(async (client) => {
      await handshake(client, "mysql_native_password", "5.5.5-11.4.8-MariaDB");
      await client.reply(okPacket());
      await answerConnectionId(client, "4294967338");
      await answerPing(client);
    });
    connection = await connectMysql(tcpParams(fake.port));
    expect(connection.connectionId).toBe(4294967338);
    await connection.ping();
  });

  test("an id beyond 2^53 cannot be bound exactly: timed-out queries close the connection", async () => {
    const fake = await serve(async (client) => {
      await handshake(client, "mysql_native_password", "5.5.5-11.4.8-MariaDB");
      await client.reply(okPacket());
      await answerConnectionId(client, "18446744073709551615");
      await client.read();
    });
    connection = await connectMysql(tcpParams(fake.port));
    let asked = false;
    const canceller = {
      cancel: () => {
        asked = true;
        return Promise.resolve();
      },
    };
    await expect(connection.query("DO SLEEP(1)", [], { timeoutMs: 30, canceller })).rejects.toMatchObject({
      code: "QUERY_TIMEOUT",
    });
    expect(await connection.idle()).toBe(false);
    expect(asked).toBe(false);
  });
});

describe("connectMysql: authentication", () => {
  test("mysql_native_password on MariaDB, then COM_PING works", async () => {
    const seen: HandshakeResponse[] = [];
    const fake = await serve(async (client) => {
      const response = await handshake(client, "mysql_native_password", "5.5.5-10.4.34-MariaDB");
      seen.push(response);
      expect(nativeMatches(response.auth, PASSWORD, NONCE)).toBe(true);
      await client.reply(okPacket());
      await answerConnectionId(client, "42");
      await answerPing(client);
    });
    connection = await connectMysql(tcpParams(fake.port));
    expect(connection.flavor).toBe("mariadb");
    expect(connection.serverVersion).toBe("10.4.34-MariaDB");
    expect(connection.connectionId).toBe(42);
    expect(connection.tls).toBe(false);
    expect(connection.authMethod).toBe("mysql_native_password");
    await connection.ping();
    expect(seen[0]).toMatchObject({ user: "orvex", database: "game", plugin: "mysql_native_password", charset: 45 });
  });

  test("the capability mask sent has FOUND_ROWS and none of the forbidden flags", async () => {
    let caps = 0;
    const fake = await serve(async (client) => {
      caps = (await handshake(client)).caps;
      await client.reply(moreData(Buffer.from([0x03])));
      await client.reply(okPacket());
    });
    connection = await connectMysql(tcpParams(fake.port));
    expect(caps & C.FOUND_ROWS).toBe(C.FOUND_ROWS);
    expect(
      caps & (C.MULTI_STATEMENTS | C.MULTI_RESULTS | C.LOCAL_FILES | C.COMPRESS | C.SSL | C.QUERY_ATTRIBUTES),
    ).toBe(0);
  });

  test("caching_sha2_password fast path", async () => {
    const fake = await serve(async (client) => {
      const response = await handshake(client);
      expect(sha2Matches(response.auth, PASSWORD, NONCE)).toBe(true);
      expect(response.charset).toBe(255);
      await client.reply(moreData(Buffer.from([0x03])));
      await client.reply(okPacket());
    });
    connection = await connectMysql(tcpParams(fake.port));
    expect(connection.authMethod).toBe("caching_sha2_password/fast");
  });

  test("caching_sha2_password full auth on local TCP goes through RSA OAEP", async () => {
    const keys = generateKeyPairSync("rsa", {
      modulusLength: 2048,
      publicKeyEncoding: { type: "spki", format: "pem" },
      privateKeyEncoding: { type: "pkcs8", format: "pem" },
    });
    let decrypted = "";
    const fake = await serve(async (client) => {
      await handshake(client);
      await client.reply(moreData(Buffer.from([0x04])));
      expect([...(await client.read()).payload]).toEqual([0x02]);
      await client.reply(moreData(Buffer.from(keys.publicKey)));
      const encrypted = (await client.read()).payload;
      const xored = privateDecrypt(
        { key: keys.privateKey, padding: constants.RSA_PKCS1_OAEP_PADDING, oaepHash: "sha1" },
        encrypted,
      );
      decrypted = Buffer.from(xored.map((byte, index) => byte ^ (NONCE[index % NONCE.length] ?? 0))).toString();
      await client.reply(okPacket());
    });
    connection = await connectMysql(tcpParams(fake.port));
    expect(decrypted).toBe(`${PASSWORD}\0`);
    expect(connection.authMethod).toBe("caching_sha2_password/full-rsa");
  });

  test("caching_sha2_password full auth over a Unix socket sends the password in clear", async () => {
    const dir = await mkdtemp(join(tmpdir(), "orvex-sock-"));
    const path = join(dir, "mysqld.sock");
    let clearPassword = "";
    server = await startFakeSocketServer(async (client) => {
      await handshake(client);
      await client.reply(moreData(Buffer.from([0x04])));
      clearPassword = (await client.read()).payload.toString();
      await client.reply(okPacket());
    }, path);
    try {
      connection = await connectMysql(
        tcpParams(0, { endpoint: { kind: "socket", path, port: 3306 }, tls: SOCKET_CLEAR }),
      );
      expect(clearPassword).toBe(`${PASSWORD}\0`);
      expect(connection.authMethod).toBe("caching_sha2_password/full-clear");
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });

  test("AuthSwitchRequest to mysql_native_password uses the new nonce", async () => {
    const switchNonce = Buffer.from("ABCDEFGHIJKLMNOPQRST");
    const fake = await serve(async (client) => {
      await handshake(client);
      await client.reply(authSwitch("mysql_native_password", switchNonce));
      const answer = (await client.read()).payload;
      expect(nativeMatches(answer, PASSWORD, switchNonce)).toBe(true);
      await client.reply(okPacket());
    });
    connection = await connectMysql(tcpParams(fake.port));
    expect(connection.authMethod).toBe("mysql_native_password");
  });

  test("an unsupported plugin in the greeting falls back to mysql_native_password, then follows the switch", async () => {
    let plugin = "";
    const fake = await serve(async (client) => {
      plugin = (await handshake(client, "client_ed25519")).plugin;
      await client.reply(authSwitch("caching_sha2_password", NONCE));
      await client.read();
      await client.reply(moreData(Buffer.from([0x03])));
      await client.reply(okPacket());
    });
    connection = await connectMysql(tcpParams(fake.port));
    expect(plugin).toBe("mysql_native_password");
    expect(connection.authMethod).toBe("caching_sha2_password/fast");
  });

  test("a switch to an unsupported plugin is AUTH_UNSUPPORTED with the hint", async () => {
    const fake = await serve(async (client) => {
      await handshake(client);
      await client.reply(authSwitch("client_ed25519", NONCE));
    });
    await expect(connectMysql(tcpParams(fake.port))).rejects.toMatchObject({
      code: "AUTH_UNSUPPORTED",
      message: expect.stringContaining("ALTER USER"),
    });
  });

  test("the old one-byte switch (mysql_old_password) is AUTH_UNSUPPORTED", async () => {
    const fake = await serve(async (client) => {
      await handshake(client);
      await client.reply(Buffer.from([0xfe]));
    });
    await expect(connectMysql(tcpParams(fake.port))).rejects.toMatchObject({ code: "AUTH_UNSUPPORTED" });
  });

  test("a second AuthSwitchRequest is a protocol error", async () => {
    const fake = await serve(async (client) => {
      await handshake(client);
      await client.reply(authSwitch("mysql_native_password", NONCE));
      await client.read();
      await client.reply(authSwitch("mysql_native_password", NONCE));
    });
    await expect(connectMysql(tcpParams(fake.port))).rejects.toMatchObject({ code: "PROTOCOL_ERROR" });
  });

  test("a wrong password is AUTH_FAILED; neither the password nor the server text is in the message", async () => {
    const fake = await serve(async (client) => {
      await handshake(client);
      await client.reply(errPacket(1045, "28000", "Access denied for user 'orvex'@'10.0.0.1' (using password: YES)"));
    });
    const error = await connectMysql(tcpParams(fake.port)).catch((caught: unknown) => caught);
    expect(error).toMatchObject({ code: "AUTH_FAILED", details: { dbCode: 1045, sqlState: "28000" } });
    expect(JSON.stringify({ message: (error as Error).message })).not.toContain(PASSWORD);
    expect((error as Error).message).not.toContain("10.0.0.1");
  });

  test.each([
    ["LOCAL INFILE request", Buffer.from([0xfb, 0x2f, 0x65, 0x74, 0x63])],
    ["unknown status byte", Buffer.from([0x7a])],
    ["empty packet", Buffer.alloc(0)],
  ])("%s during authentication is a protocol error", async (_name, packet) => {
    const fake = await serve(async (client) => {
      await handshake(client);
      await client.reply(packet);
    });
    await expect(connectMysql(tcpParams(fake.port))).rejects.toMatchObject({ code: "PROTOCOL_ERROR" });
  });

  test("an ERR greeting is CONNECT_FAILED", async () => {
    const fake = await serve(async (client) => {
      await client.send(errPacket(1040, "08004", "Too many connections"), 0);
    });
    await expect(connectMysql(tcpParams(fake.port))).rejects.toMatchObject({ code: "CONNECT_FAILED" });
  });

  test("a server without DEPRECATE_EOF is refused before any credential is sent", async () => {
    let responded = false;
    const fake = await serve(async (client) => {
      await client.send(greeting({ capabilities: MYSQL_SERVER_CAPS & ~C.DEPRECATE_EOF }), 0);
      await client.read();
      responded = true;
    });
    await expect(connectMysql(tcpParams(fake.port))).rejects.toMatchObject({ code: "PROTOCOL_ERROR" });
    expect(responded).toBe(false);
  });
});
