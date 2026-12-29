// driver/tests/unit/pool-connectors.test.ts
// Openers of pooled connections, from the loaded configuration to a connection ready for
// the pool: MySQL applies the isolation level and shares the statement counters, PostgreSQL
// carries everything in its startup message.

import { afterEach, describe, expect, test } from "bun:test";
import { loadDriverConfig, requireConfig } from "../../src/config/load";
import { mysqlOpeners } from "../../src/mysql/pool-connector";
import { StatementCounters } from "../../src/mysql/statements";
import { postgresOpener } from "../../src/postgres/pool-connector";
import { DriverError } from "../../src/protocol/envelope";
import { type FakeClient, type FakeServer, startFakeServer } from "../support/fake-mysql-server";
import { acceptStartup, type FakePgServer, startFakePgServer, startupFields } from "../support/fake-pg-server";
import { errPacket, greeting, moreData, okPacket } from "../support/mysql-packets";

let mysqlServer: FakeServer | undefined;
let pgServer: FakePgServer | undefined;

afterEach(async () => {
  await mysqlServer?.close();
  await pgServer?.close();
  mysqlServer = undefined;
  pgServer = undefined;
});

function config(url: string, convars: Record<string, string> = {}) {
  const values: Record<string, string> = { orvex_connection_string: url, ...convars };
  return requireConfig(loadDriverConfig((name) => values[name] ?? ""));
}

async function authenticateFast(client: FakeClient): Promise<void> {
  await client.send(greeting(), 0);
  await client.read();
  await client.reply(moreData(Buffer.from([0x03])));
  await client.reply(okPacket());
}

describe("mysqlOpeners", () => {
  test("a pooled connection gets the configured isolation level", async () => {
    const sent: string[] = [];
    mysqlServer = await startFakeServer(async (client) => {
      await authenticateFast(client);
      for (let count = 0; count < 2; count++) {
        sent.push((await client.read()).payload.subarray(1).toString());
        await client.reply(okPacket());
      }
    });
    const url = `mysql://app:p@127.0.0.1:${mysqlServer.port}/game`;
    const openers = mysqlOpeners(
      config(url, { orvex_transaction_isolation_level: "SERIALIZABLE" }),
      ".",
      new StatementCounters(),
    );
    const connection = await openers.pooled();
    connection.destroy();
    expect(sent[0]).toBe("SET SESSION TRANSACTION ISOLATION LEVEL SERIALIZABLE");
  });

  test("a refused isolation level closes the connection and keeps the typed error", async () => {
    mysqlServer = await startFakeServer(async (client) => {
      await authenticateFast(client);
      await client.read();
      await client.reply(errPacket(1227, "42000", "Access denied; you need the SUPER privilege"));
    });
    const openers = mysqlOpeners(config(`mysql://app:p@127.0.0.1:${mysqlServer.port}/game`), ".");
    const failure = await openers.pooled().catch((error: unknown) => error);
    expect(failure).toBeInstanceOf(DriverError);
  });

  test("a plain connection runs no statement", async () => {
    let commands = 0;
    mysqlServer = await startFakeServer(async (client) => {
      await authenticateFast(client);
      await client.read().then(
        () => {
          commands += 1;
        },
        () => undefined,
      );
    });
    const openers = mysqlOpeners(config(`mysql://app:p@127.0.0.1:${mysqlServer.port}/game`), ".");
    const connection = await openers.plain();
    connection.destroy();
    expect(commands).toBe(0);
  });
});

describe("postgresOpener", () => {
  test("opens a connection with the configured user and database", async () => {
    let fields = new Map<string, string>();
    pgServer = await startFakePgServer(async (client) => {
      fields = startupFields(await acceptStartup(client));
    });
    const open = postgresOpener(config(`postgres://app:p@127.0.0.1:${pgServer.port}/game`), ".");
    const connection = await open();
    connection.destroy();
    expect(fields.get("user")).toBe("app");
    expect(fields.get("database")).toBe("game");
  });
});
