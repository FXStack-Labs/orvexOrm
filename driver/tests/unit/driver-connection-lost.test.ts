// driver/tests/unit/driver-connection-lost.test.ts
// Plan J4: with orvex_query_timeout=0 a query has no time limit, so a server that goes away
// mid-query (what TCP keepalive detects on a half-open connection) must end the query with
// CONNECTION_LOST and the pool must drop that connection, not keep it busy forever.
// A mute peer (half-open connection: the server host vanished, packets dropped) only ends
// through TCP keepalive: the kernel then fails the socket with ETIMEDOUT. A real mute peer
// needs dropped packets (root); here the keepalive outcome is injected on a server that
// keeps its socket open and stops answering. Real detection time (Node 22.23, Linux, packets
// dropped by iptables): 39.6 s with the 30 s delay, libuv probing every 1 s, 10 times.

import { afterEach, describe, expect, spyOn, test } from "bun:test";
import { Socket } from "node:net";
import { loadDriverConfig } from "../../src/config/load";
import { Driver } from "../../src/driver";
import { connectMysql } from "../../src/mysql/connection";
import type { DriverError } from "../../src/protocol/envelope";
import { type FakeClient, type FakeServer, startFakeServer } from "../support/fake-mysql-server";
import { silentLogger } from "../support/fake-pool-connection";
import { tcpParams } from "../support/mysql-connect-params";
import { greeting, moreData, okPacket } from "../support/mysql-packets";

let server: FakeServer | undefined;
let driver: Driver | undefined;

afterEach(async () => {
  driver?.shutdown();
  driver = undefined;
  await server?.close();
  server = undefined;
});

async function authenticateFast(client: FakeClient): Promise<void> {
  await client.send(greeting(), 0);
  await client.read();
  await client.reply(moreData(Buffer.from([0x03])));
  await client.reply(okPacket());
}

describe("Driver: connection lost without a query timeout", () => {
  test("the query fails with CONNECTION_LOST and the connection leaves the pool", async () => {
    server = await startFakeServer(async (client) => {
      await authenticateFast(client);
      await client.read();
      client.socket.destroy();
    });
    const port = server.port;
    const values: Record<string, string> = {
      orvex_connection_string: "mysql://orvex@127.0.0.1/game",
      orvex_query_timeout: "0",
      orvex_boot_wait_ms: "0",
    };
    driver = new Driver(
      loadDriverConfig((name) => values[name] ?? ""),
      {
        logger: silentLogger,
        connector: async () => {
          const connection = await connectMysql(tcpParams(port));
          return connection;
        },
      },
    );

    const error = (await driver.query("res", "SELECT 1", [], 0, undefined).catch((caught) => caught)) as DriverError;

    expect(error.code).toBe("CONNECTION_LOST");
    expect(driver.stats().pool).toMatchObject({ open: 0, busy: 0 });
  });

  test("a mute server (socket open, no answer) ends in CONNECTION_LOST once keepalive gives up", async () => {
    let received = 0;
    server = await startFakeServer(async (client) => {
      await authenticateFast(client);
      await client.read();
      received += 1;
      await new Promise(() => undefined);
    });
    const port = server.port;
    const sockets: Socket[] = [];
    const keepAlive = spyOn(Socket.prototype, "setKeepAlive").mockImplementation(function (this: Socket) {
      sockets.push(this);
      return this;
    });
    const values: Record<string, string> = {
      orvex_connection_string: "mysql://orvex@127.0.0.1/game",
      orvex_query_timeout: "0",
      orvex_boot_wait_ms: "0",
    };
    driver = new Driver(
      loadDriverConfig((name) => values[name] ?? ""),
      { logger: silentLogger, connector: () => connectMysql(tcpParams(port)) },
    );

    const pending = driver.query("res", "SELECT SLEEP(3600)", [], 0, undefined).catch((caught) => caught);
    while (received === 0) await Bun.sleep(5);
    await Bun.sleep(20);
    expect(driver.stats().pool).toMatchObject({ busy: 1 });
    const timedOut = Object.assign(new Error("read ETIMEDOUT"), { code: "ETIMEDOUT" });
    sockets[0]?.destroy(timedOut);
    const error = (await pending) as DriverError;
    keepAlive.mockRestore();

    expect(error.code).toBe("CONNECTION_LOST");
    expect(driver.stats().pool).toMatchObject({ open: 0, busy: 0 });
  });
});
