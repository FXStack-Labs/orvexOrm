// driver/tests/unit/mysql/connect-abort.test.ts
// Plan §3.5: on resource stop every socket is destroyed at once, including the one of a
// connection still opening (no TCP or authentication finishing after the stop).

import { afterEach, describe, expect, test } from "bun:test";
import { connectMysql } from "../../../src/mysql/connection";
import { type FakeServer, startFakeServer } from "../../support/fake-mysql-server";
import { tcpParams } from "../../support/mysql-connect-params";

let server: FakeServer | undefined;

afterEach(async () => {
  await server?.close();
  server = undefined;
});

describe("connectMysql: abort signal", () => {
  test("aborting while the server has not greeted yet destroys the socket at once", async () => {
    let peerClosedAt = 0;
    server = await startFakeServer(async (client) => {
      client.socket.on("close", () => {
        peerClosedAt = Date.now();
      });
      await new Promise(() => undefined);
    });
    const abort = new AbortController();
    const opening = connectMysql(tcpParams(server.port, { connectTimeoutMs: 10_000 }), abort.signal);
    await Bun.sleep(30);
    const abortedAt = Date.now();
    abort.abort();

    await expect(opening).rejects.toMatchObject({ code: "POOL_CLOSED" });
    await Bun.sleep(50);
    expect(peerClosedAt).toBeGreaterThan(0);
    expect(peerClosedAt - abortedAt).toBeLessThan(200);
  });

  test("an already aborted signal never opens a socket", async () => {
    let connected = false;
    server = await startFakeServer(async () => {
      connected = true;
    });
    const abort = new AbortController();
    abort.abort();
    await expect(connectMysql(tcpParams(server.port), abort.signal)).rejects.toMatchObject({ code: "POOL_CLOSED" });
    await Bun.sleep(30);
    expect(connected).toBe(false);
  });
});
