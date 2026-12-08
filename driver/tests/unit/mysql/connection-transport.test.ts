// driver/tests/unit/mysql/connection-transport.test.ts
// Framing, timeouts, TLS negotiation and peer checks against the scripted fake server.

import { afterEach, describe, expect, setDefaultTimeout, test } from "bun:test";
import type { LookupAddress } from "node:dns";
import { createServer, type Server } from "node:net";
import { networkInterfaces } from "node:os";
import type { EncryptedPolicy } from "../../../src/config/tls-policy";
import { connectMysql, type MysqlConnection } from "../../../src/mysql/connection";
import { CAPABILITIES as C } from "../../../src/mysql/constants";
import { type FakeServer, type Script, startFakeServer } from "../../support/fake-mysql-server";
import { LOOPBACK_CLEAR, REMOTE_VERIFY_FULL, tcpParams } from "../../support/mysql-connect-params";
import { greeting, MYSQL_SERVER_CAPS, moreData, okPacket } from "../../support/mysql-packets";
import { TEST_TIMEOUT_MS, waitUntil } from "../../support/wait";

setDefaultTimeout(TEST_TIMEOUT_MS);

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

async function serve(script: Script, host?: string): Promise<FakeServer> {
  server = await startFakeServer(script, host);
  return server;
}

const LOCAL_REQUIRE: EncryptedPolicy = {
  mode: "require",
  local: true,
  verified: false,
  peerCheck: "loopback",
  rootCert: null,
};

describe("connectMysql: framing", () => {
  test("greeting and OK delivered one byte at a time", async () => {
    const fake = await serve(async (client) => {
      await client.send(greeting(), 0, { byteByByte: true });
      await client.read();
      await client.send(moreData(Buffer.from([0x03])), 2, { byteByByte: true });
      await client.send(okPacket(), 3, { byteByByte: true });
    });
    connection = await connectMysql(tcpParams(fake.port));
    expect(connection.serverVersion).toBe("8.4.13");
  });

  test("a truncated greeting followed by a close is CONNECT_FAILED", async () => {
    const fake = await serve(async (client) => {
      const full = Buffer.concat([Buffer.from([0x50, 0x00, 0x00, 0x00]), greeting().subarray(0, 20)]);
      client.sendRaw(full);
      setTimeout(() => client.close(), 20);
    });
    await expect(connectMysql(tcpParams(fake.port))).rejects.toMatchObject({
      code: "CONNECT_FAILED",
      details: { retryable: true },
    });
  });

  test("a wrong sequence id is a protocol error", async () => {
    const fake = await serve(async (client) => {
      await client.send(greeting(), 0);
      await client.read();
      await client.send(okPacket(), 7);
    });
    await expect(connectMysql(tcpParams(fake.port))).rejects.toMatchObject({ code: "PROTOCOL_ERROR" });
  });

  test("close() sends COM_QUIT and ends the socket", async () => {
    const quit: number[][] = [];
    let ended = false;
    const fake = await serve(async (client) => {
      // Listening from the start: the end of the stream can arrive with the COM_QUIT itself.
      client.socket.once("end", () => {
        ended = true;
      });
      await client.send(greeting(), 0);
      await client.read();
      await client.reply(moreData(Buffer.from([0x03])));
      await client.reply(okPacket());
      quit.push([...(await client.read()).payload]);
    });
    connection = await connectMysql(tcpParams(fake.port));
    connection.close();
    expect(await waitUntil(() => ended)).toBe(true);
    expect(quit).toEqual([[0x01]]);
  });
});

describe("connectMysql: timeouts and network errors", () => {
  test("a mute server is CONNECT_TIMEOUT", async () => {
    const fake = await serve(async () => undefined);
    const started = Date.now();
    await expect(connectMysql(tcpParams(fake.port, { connectTimeoutMs: 300 }))).rejects.toMatchObject({
      code: "CONNECT_TIMEOUT",
      details: { retryable: true },
    });
    expect(Date.now() - started).toBeLessThan(2000);
  });

  test("a server that stops answering during authentication is CONNECT_TIMEOUT", async () => {
    const fake = await serve(async (client) => {
      await client.send(greeting(), 0);
      await client.read();
    });
    await expect(connectMysql(tcpParams(fake.port, { connectTimeoutMs: 300 }))).rejects.toMatchObject({
      code: "CONNECT_TIMEOUT",
    });
  });

  test("a socket opened after the deadline (slow lookup) is destroyed before it authenticates", async () => {
    const fake = await serve(async (client) => {
      await client.send(greeting(), 0);
    });
    const slowLookup = (
      _host: string,
      _options: unknown,
      callback: (error: NodeJS.ErrnoException | null, addresses: LookupAddress[]) => void,
    ) => setTimeout(() => callback(null, [{ address: "127.0.0.1", family: 4 }]), 250);
    const endpoint = { kind: "tcp" as const, host: "localhost", port: fake.port };
    await expect(
      connectMysql(tcpParams(fake.port, { endpoint, lookup: slowLookup, connectTimeoutMs: 50 })),
    ).rejects.toMatchObject({ code: "CONNECT_TIMEOUT" });
    await Bun.sleep(400);
    expect(fake.bytesReceived()).toBe(0);
  });

  test("a refused port is CONNECT_FAILED", async () => {
    const probe = createServer();
    await new Promise<void>((resolve) => probe.listen(0, "127.0.0.1", resolve));
    const address = probe.address();
    const port = typeof address === "object" && address !== null ? address.port : 0;
    await new Promise<void>((resolve) => probe.close(() => resolve()));
    await expect(connectMysql(tcpParams(port))).rejects.toMatchObject({
      code: "CONNECT_FAILED",
      details: { retryable: true },
    });
  });
});

describe("connectMysql: TLS negotiation", () => {
  test("a remote server without TLS is TLS_UNAVAILABLE and receives nothing", async () => {
    const fake = await serve(async (client) => {
      await client.send(greeting({ capabilities: MYSQL_SERVER_CAPS & ~C.SSL }), 0);
    });
    await expect(connectMysql(tcpParams(fake.port, { tls: REMOTE_VERIFY_FULL }))).rejects.toMatchObject({
      code: "TLS_UNAVAILABLE",
    });
    await Bun.sleep(20);
    expect(fake.bytesReceived()).toBe(0);
  });

  test("clear-text bytes queued after the greeting are refused once TLS is requested", async () => {
    const fake = await serve(async (client) => {
      const injected = Buffer.from([0x07, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00]);
      const header = Buffer.from([0, 0, 0, 0]);
      const hello = greeting();
      header.writeUIntLE(hello.length, 0, 3);
      client.sendRaw(Buffer.concat([header, hello, injected]));
      await client.read();
    });
    await expect(connectMysql(tcpParams(fake.port, { tls: LOCAL_REQUIRE }))).rejects.toMatchObject({
      code: "PROTOCOL_ERROR",
    });
  });

  test("the server closing during the TLS handshake is CONNECT_FAILED", async () => {
    let sslRequest: Buffer | undefined;
    const fake = await serve(async (client) => {
      await client.send(greeting(), 0);
      const packet = await client.read();
      sslRequest = packet.payload;
      expect(packet.seq).toBe(1);
      client.close();
    });
    await expect(connectMysql(tcpParams(fake.port, { tls: LOCAL_REQUIRE }))).rejects.toMatchObject({
      code: "CONNECT_FAILED",
    });
    expect(sslRequest?.length).toBe(32);
    expect((sslRequest?.readUInt32LE(0) ?? 0) & C.SSL).toBe(C.SSL);
  });
});

describe("connectMysql: local peer checks (ADR 0003)", () => {
  test("localhost resolved outside the loopback is TLS_REQUIRED before connecting", async () => {
    const fake = await serve(async (client) => {
      await client.send(greeting(), 0);
    });
    const lookup = (
      _host: string,
      _options: unknown,
      callback: (error: NodeJS.ErrnoException | null, addresses: LookupAddress[]) => void,
    ) => callback(null, [{ address: "192.0.2.10", family: 4 }]);
    await expect(
      connectMysql(tcpParams(fake.port, { endpoint: { kind: "tcp", host: "localhost", port: fake.port }, lookup })),
    ).rejects.toMatchObject({ code: "TLS_REQUIRED" });
    expect(fake.connections()).toBe(0);
  });

  test("localhost resolved to the loopback connects", async () => {
    const fake = await serve(async (client) => {
      await client.send(greeting(), 0);
      await client.read();
      await client.reply(moreData(Buffer.from([0x03])));
      await client.reply(okPacket());
    });
    const lookup = (
      _host: string,
      _options: unknown,
      callback: (error: NodeJS.ErrnoException | null, addresses: LookupAddress[]) => void,
    ) => callback(null, [{ address: "127.0.0.1", family: 4 }]);
    connection = await connectMysql(
      tcpParams(fake.port, { endpoint: { kind: "tcp", host: "localhost", port: fake.port }, lookup }),
    );
    expect(connection.tls).toBe(false);
  });

  test("localhost tries every loopback address until one accepts", async () => {
    const fake = await serve(async (client) => {
      await client.send(greeting(), 0);
      await client.read();
      await client.reply(moreData(Buffer.from([0x03])));
      await client.reply(okPacket());
    });
    // Same family, so the order is kept: 127.0.0.2 refuses (the fake server listens on 127.0.0.1 only).
    const lookup = (
      _host: string,
      _options: unknown,
      callback: (error: NodeJS.ErrnoException | null, addresses: LookupAddress[]) => void,
    ) =>
      callback(null, [
        { address: "127.0.0.2", family: 4 },
        { address: "127.0.0.1", family: 4 },
      ]);
    connection = await connectMysql(
      tcpParams(fake.port, { endpoint: { kind: "tcp", host: "localhost", port: fake.port }, lookup }),
    );
    expect(connection.serverVersion).toBe("8.4.13");
  });

  const ipv6Loopback = Object.values(networkInterfaces())
    .flat()
    .some((entry) => entry?.internal === true && entry.family === "IPv6" && entry.address === "::1");

  test.skipIf(!ipv6Loopback)("localhost tries the IPv4 loopback before ::1", async () => {
    const fake = await serve(async (client) => {
      await client.send(greeting(), 0);
      await client.read();
      await client.reply(moreData(Buffer.from([0x03])));
      await client.reply(okPacket());
    });
    let ipv6Connections = 0;
    const ipv6: Server = createServer((socket) => {
      ipv6Connections += 1;
      socket.destroy();
    });
    await new Promise<void>((resolve, reject) => {
      ipv6.once("error", reject);
      ipv6.listen(fake.port, "::1", resolve);
    });
    try {
      const lookup = (
        _host: string,
        _options: unknown,
        callback: (error: NodeJS.ErrnoException | null, addresses: LookupAddress[]) => void,
      ) =>
        callback(null, [
          { address: "::1", family: 6 },
          { address: "127.0.0.1", family: 4 },
        ]);
      connection = await connectMysql(
        tcpParams(fake.port, { endpoint: { kind: "tcp", host: "localhost", port: fake.port }, lookup }),
      );
      expect(connection.serverVersion).toBe("8.4.13");
      expect(ipv6Connections).toBe(0);
    } finally {
      await new Promise<void>((resolve) => ipv6.close(() => resolve()));
    }
  });

  const external = Object.values(networkInterfaces())
    .flat()
    .find((entry) => entry !== undefined && entry.family === "IPv4" && !entry.internal);

  test.skipIf(external === undefined)(
    "a clear-text local policy on a non-loopback peer is TLS_REQUIRED, nothing sent",
    async () => {
      const fake = await serve(async (client) => {
        await client.send(greeting(), 0);
      }, "0.0.0.0");
      const host = external?.address ?? "";
      await expect(
        connectMysql(tcpParams(fake.port, { endpoint: { kind: "tcp", host, port: fake.port }, tls: LOOPBACK_CLEAR })),
      ).rejects.toMatchObject({ code: "TLS_REQUIRED" });
      await Bun.sleep(20);
      expect(fake.bytesReceived()).toBe(0);
    },
  );
});
