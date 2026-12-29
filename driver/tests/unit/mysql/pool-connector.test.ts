// driver/tests/unit/mysql/pool-connector.test.ts
// The isolation level of a pooled connection is set within the opening deadline: a server
// that authenticates and then stops answering cannot keep the pool's opening slot forever.

import { afterEach, describe, expect, setDefaultTimeout, test } from "bun:test";
import { loadDriverConfig, requireConfig } from "../../../src/config/load";
import { mysqlOpeners } from "../../../src/mysql/pool-connector";
import { type FakeServer, startFakeServer } from "../../support/fake-mysql-server";
import { greeting, moreData, okPacket } from "../../support/mysql-packets";
import { ok } from "../../support/mysql-results";
import { TEST_TIMEOUT_MS, waitUntil } from "../../support/wait";

setDefaultTimeout(TEST_TIMEOUT_MS);

/** Far above the 1 s connectTimeout under test: a CI margin, not the contract. */
const STILL_PENDING_AFTER_MS = 10_000;

let server: FakeServer | undefined;

afterEach(async () => {
  const errors = server?.scriptErrors() ?? [];
  await server?.close();
  server = undefined;
  expect(errors).toEqual([]);
});

function config(url: string) {
  return requireConfig(loadDriverConfig((name) => (name === "orvex_connection_string" ? url : "")));
}

/** Answers the login, then OK to each statement; the statements are kept in `sent`. */
async function answeringServer(sent: string[]): Promise<FakeServer> {
  return startFakeServer(async (client) => {
    await client.send(greeting(), 0);
    await client.read();
    await client.reply(moreData(Buffer.from([0x03])));
    await client.reply(okPacket());
    for (;;) {
      const { payload } = await client.read();
      if (payload[0] !== 0x03) return;
      sent.push(payload.subarray(1).toString());
      await client.reply(ok());
    }
  });
}

describe("mysqlOpeners.pooled", () => {
  test("sets the isolation level, then autocommit whatever the default of the server", async () => {
    const sent: string[] = [];
    server = await answeringServer(sent);
    const connection = await mysqlOpeners(config(`mysql://app:p@127.0.0.1:${server.port}/game`), ".").pooled();
    expect(sent).toEqual(["SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED", "SET autocommit = 1"]);
    connection.close();
  });

  test("a server mute after authentication is CONNECT_TIMEOUT, and the connection is closed", async () => {
    let isolationSql = "";
    let closed = false;
    server = await startFakeServer(async (client) => {
      client.socket.once("close", () => {
        closed = true;
      });
      await client.send(greeting(), 0);
      await client.read();
      await client.reply(moreData(Buffer.from([0x03])));
      await client.reply(okPacket());
      isolationSql = (await client.read()).payload.subarray(1).toString();
    });
    const openers = mysqlOpeners(config(`mysql://app:p@127.0.0.1:${server.port}/game?connectTimeout=1000`), ".");
    const outcome = await Promise.race([
      openers.pooled().catch((error: unknown) => error),
      Bun.sleep(STILL_PENDING_AFTER_MS).then(() => "still pending"),
    ]);
    expect(outcome).toMatchObject({ code: "CONNECT_TIMEOUT", details: { retryable: true } });
    expect(isolationSql).toBe("SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED");
    expect(await waitUntil(() => closed)).toBe(true);
  });
});
