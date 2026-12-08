// driver/tests/unit/postgres/stream-integrity.test.ts
// A command that fails while its answer is still arriving must never hand the rest of
// that answer to the next command: the connection is closed instead of going back idle.
// Session parameters the decoder relies on (DateStyle, TimeZone) are watched the same way
// as standard_conforming_strings, and only the parameters the driver reads are kept.

import { afterEach, describe, expect, setDefaultTimeout, test } from "bun:test";
import { connectPostgres, type PostgresConnection } from "../../../src/postgres/connection";
import { OID } from "../../../src/postgres/constants";
import { DriverError } from "../../../src/protocol/envelope";
import {
  acceptStartup,
  answerQuery,
  type FakePgClient,
  type FakePgServer,
  type PgScript,
  pg,
  startFakePgServer,
} from "../../support/fake-pg-server";
import { pgParams } from "../../support/pg-connect-params";
import { TEST_TIMEOUT_MS, waitUntil } from "../../support/wait";

// Polling file: the deadline of waitUntil must end before the test does (support/wait.ts).
setDefaultTimeout(TEST_TIMEOUT_MS);

let server: FakePgServer | undefined;
let connection: PostgresConnection | undefined;

afterEach(async () => {
  connection?.destroy();
  connection = undefined;
  await server?.close();
  server = undefined;
});

async function open(script: (client: FakePgClient) => Promise<void>): Promise<PostgresConnection> {
  const wrapped: PgScript = async (client) => {
    await acceptStartup(client, { TimeZone: "UTC" });
    await script(client);
  };
  server = await startFakePgServer(wrapped);
  connection = await connectPostgres(pgParams(server.port));
  return connection;
}

async function failure(promise: Promise<unknown>): Promise<DriverError> {
  try {
    await promise;
  } catch (error) {
    if (error instanceof DriverError) return error;
    throw error;
  }
  throw new Error("expected a DriverError");
}

const HEAD = () => Buffer.concat([pg.parseComplete(), pg.bindComplete(), pg.rowDescription([["n", OID.INT4]])]);
const TAIL = () => Buffer.concat([pg.dataRow(["2"]), pg.complete("SELECT 2"), pg.ready()]);

describe("an error in the middle of an answer", () => {
  test("a malformed value: PROTOCOL_ERROR, the connection closes, the tail never reaches a later query", async () => {
    let sendTail: () => void = () => undefined;
    const subject = await open(async (client) => {
      await client.readUntil("S");
      client.sendRaw(Buffer.concat([HEAD(), pg.dataRow(["not a number"])]));
      sendTail = () => client.sendRaw(TAIL());
      await answerQuery(client, [["n", OID.INT4]], [["99"]], "SELECT 1");
    });
    const error = await failure(subject.query("SELECT n FROM t"));
    expect(error.code).toBe("PROTOCOL_ERROR");
    sendTail();
    expect(subject.isOpen).toBe(false);
    expect(subject.state).toBe("closed");
    expect(await subject.idle()).toBe(false);
    expect((await failure(subject.query("SELECT 1"))).code).toBe("CONNECTION_LOST");
  });

  test("an unexpected message type: PROTOCOL_ERROR and the connection closes", async () => {
    const subject = await open(async (client) => {
      await client.readUntil("S");
      client.sendRaw(Buffer.concat([HEAD(), pg.keyData(1, Buffer.alloc(4)), TAIL()]));
    });
    expect((await failure(subject.query("SELECT n FROM t"))).code).toBe("PROTOCOL_ERROR");
    expect(subject.isOpen).toBe(false);
  });

  test("a row that does not match its description closes the connection", async () => {
    const subject = await open(async (client) => {
      await client.readUntil("S");
      client.sendRaw(Buffer.concat([HEAD(), pg.dataRow(["1", "2"]), TAIL()]));
    });
    expect((await failure(subject.query("SELECT n FROM t"))).code).toBe("PROTOCOL_ERROR");
    expect(subject.isOpen).toBe(false);
  });

  test("a FATAL in the middle of an answer is CONNECTION_LOST with its SQLSTATE, without waiting for the close", async () => {
    const subject = await open(async (client) => {
      await client.readUntil("S");
      client.sendRaw(Buffer.concat([pg.parseComplete(), pg.error("57P01", "terminating connection", "FATAL")]));
    });
    const error = await failure(subject.query("SELECT 1"));
    expect(error.code).toBe("CONNECTION_LOST");
    expect(error.details).toMatchObject({ sqlState: "57P01", retryable: true });
    expect(subject.isOpen).toBe(false);
  });

  test("a FATAL answering a ping is CONNECTION_LOST with its SQLSTATE", async () => {
    const subject = await open(async (client) => {
      await client.read();
      client.sendRaw(pg.error("57P01", "terminating connection", "FATAL"));
    });
    const error = await failure(subject.ping());
    expect(error.code).toBe("CONNECTION_LOST");
    expect(error.details).toMatchObject({ sqlState: "57P01", retryable: true });
    expect(subject.isOpen).toBe(false);
  });

  test("a server error is not a desync: the answer is read to ReadyForQuery and the connection is reused", async () => {
    const subject = await open(async (client) => {
      await client.readUntil("S");
      client.sendRaw(Buffer.concat([pg.parseComplete(), pg.error("42P01"), pg.ready()]));
      await answerQuery(client, [["n", OID.INT4]], [["5"]], "SELECT 1");
    });
    expect((await failure(subject.query("SELECT * FROM missing"))).code).toBe("UNDEFINED_TABLE");
    expect(subject.isOpen).toBe(true);
    expect((await subject.query("SELECT 5 AS n")).rows).toEqual([{ n: 5 }]);
  });
});

describe("ping", () => {
  test("an ErrorResponse before ReadyForQuery fails the ping and keeps the connection usable", async () => {
    const subject = await open(async (client) => {
      await client.read();
      client.sendRaw(Buffer.concat([pg.error("XX000", "internal"), pg.ready()]));
      await answerQuery(client, [], [], "SELECT 0");
    });
    expect((await failure(subject.ping())).code).toBe("DB_ERROR");
    expect(subject.isOpen).toBe(true);
    await subject.query("SELECT 1");
  });

  test("an unexpected message closes the connection", async () => {
    const subject = await open(async (client) => {
      await client.read();
      client.sendRaw(Buffer.concat([pg.complete("SELECT 1"), pg.ready()]));
    });
    expect((await failure(subject.ping())).code).toBe("PROTOCOL_ERROR");
    expect(subject.isOpen).toBe(false);
  });
});

describe("parameter counts", () => {
  test("more than 65535 params is PARAMS_INVALID before anything is sent", async () => {
    let first = "";
    const subject = await open(async (client) => {
      first = (await client.read()).type;
      await client.readUntil("S");
      client.sendRaw(Buffer.concat([pg.parseComplete(), pg.bindComplete(), pg.noData(), pg.complete("SELECT 0")]));
      client.sendRaw(pg.ready());
    });
    const sql = `SELECT ${Array.from({ length: 65536 }, (_, index) => `$${index + 1}`).join(",")}`;
    const error = await failure(subject.query(sql, new Array(65536).fill(1)));
    expect(error.code).toBe("PARAMS_INVALID");
    expect(error.message).not.toContain("$1");
    expect(subject.isOpen).toBe(true);
    await subject.query("SELECT 1");
    expect(first).toBe("P");
  });
});

describe("session parameters the decoder relies on", () => {
  test("DateStyle changed by a function mid-command: STATEMENT_UNSUPPORTED and the connection closes", async () => {
    const subject = await open(async (client) => {
      await client.readUntil("S");
      client.sendRaw(
        Buffer.concat([
          pg.parseComplete(),
          pg.bindComplete(),
          pg.rowDescription([["d", OID.DATE]]),
          pg.parameter("DateStyle", "German, DMY"),
          pg.dataRow(["02.01.2020"]),
          pg.complete("SELECT 1"),
          pg.ready(),
        ]),
      );
    });
    const error = await failure(subject.query("SELECT f()"));
    expect(error.code).toBe("STATEMENT_UNSUPPORTED");
    expect(error.message).toContain("DateStyle");
    expect(subject.isOpen).toBe(false);
  });

  test("DateStyle ISO with another field order is accepted", async () => {
    const subject = await open(async (client) => {
      await client.readUntil("S");
      client.sendRaw(
        Buffer.concat([
          pg.parseComplete(),
          pg.bindComplete(),
          pg.noData(),
          pg.parameter("DateStyle", "ISO, DMY"),
          pg.complete("SELECT 1"),
          pg.ready(),
        ]),
      );
    });
    await subject.query("SELECT f()");
    expect(subject.isOpen).toBe(true);
  });

  test("TimeZone changed after startup closes the connection", async () => {
    const subject = await open(async (client) => {
      await client.readUntil("S");
      client.sendRaw(
        Buffer.concat([
          pg.parseComplete(),
          pg.bindComplete(),
          pg.noData(),
          pg.parameter("TimeZone", "America/New_York"),
          pg.complete("SELECT 1"),
          pg.ready(),
        ]),
      );
    });
    expect((await failure(subject.query("SELECT f()"))).code).toBe("STATEMENT_UNSUPPORTED");
    expect(subject.isOpen).toBe(false);
  });

  test("a server that reports a non-ISO DateStyle at startup is refused", async () => {
    server = await startFakePgServer(async (client) => {
      await acceptStartup(client, { DateStyle: "Postgres, MDY" });
    });
    const error = await failure(connectPostgres(pgParams(server.port)));
    expect(error.code).toBe("CONNECT_FAILED");
  });

  test("parameters the driver does not read are dropped, long values are cut", async () => {
    const subject = await open(async (client) => {
      client.sendRaw(
        Buffer.concat([
          pg.parameter("custom.flood", "x".repeat(1000)),
          pg.parameter("application_name", "y".repeat(1000)),
        ]),
      );
    });
    await waitUntil(() => subject.parameter("application_name")?.length === 256);
    expect(subject.parameter("custom.flood")).toBeUndefined();
    expect(subject.parameter("application_name")?.length).toBe(256);
    expect(subject.parameter("server_version")).toBe("17.2");
  });
});

describe("asynchronous messages while idle (S15)", () => {
  const IDLE_FLOOD = 5000;

  test("a NoticeResponse flood on an idle connection closes it", async () => {
    const subject = await open(async (client) => {
      await Bun.sleep(10);
      client.sendRaw(Buffer.concat(Array.from({ length: IDLE_FLOOD }, () => pg.notice("NOTICE"))));
    });
    await waitUntil(() => !subject.isOpen);
    expect(subject.isOpen).toBe(false);
  });

  test("a ParameterStatus flood on an idle connection closes it", async () => {
    const subject = await open(async (client) => {
      await Bun.sleep(10);
      client.sendRaw(Buffer.concat(Array.from({ length: IDLE_FLOOD }, () => pg.parameter("application_name", "x"))));
    });
    await waitUntil(() => !subject.isOpen);
    expect(subject.isOpen).toBe(false);
  });

  test("a few asynchronous messages while idle are still absorbed", async () => {
    const subject = await open(async (client) => {
      await Bun.sleep(10);
      client.sendRaw(Buffer.concat([pg.notice("WARNING"), pg.notification(), pg.parameter("application_name", "x")]));
    });
    // The last message is read once the earlier ones were absorbed.
    expect(await waitUntil(() => subject.parameter("application_name") === "x")).toBe(true);
    expect(subject.isOpen).toBe(true);
  });
});
