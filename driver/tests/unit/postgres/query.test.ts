// driver/tests/unit/postgres/query.test.ts
// Queries on a PostgreSQL connection against a scripted server: the extended protocol
// messages, decoding, errors, COPY, limits, transaction status, timeout with CancelRequest,
// session parameters changed under the driver, asynchronous messages.

import { afterEach, describe, expect, setDefaultTimeout, test } from "bun:test";
import type { LookupAddress } from "node:dns";
import { createServer } from "node:net";
import { connectPostgres, type PostgresConnection } from "../../../src/postgres/connection";
import { OID } from "../../../src/postgres/constants";
import { MessageReader } from "../../../src/postgres/reader";
import { DriverError } from "../../../src/protocol/envelope";
import {
  acceptStartup,
  answerQuery,
  type FakePgClient,
  type FakePgServer,
  type PgScript,
  PROCESS_ID,
  pg,
  SECRET_KEY,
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

async function open(script: (client: FakePgClient) => Promise<void>, rows = 1000): Promise<PostgresConnection> {
  const wrapped: PgScript = async (client) => {
    await acceptStartup(client);
    await script(client);
  };
  server = await startFakePgServer(wrapped);
  connection = await connectPostgres(
    pgParams(server.port, { results: { timezone: "utc", maxRows: rows, maxResultBytes: 1024 * 1024 } }),
  );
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

function parsedSql(payload: Buffer): { sql: string; types: number[] } {
  const reader = new MessageReader(payload);
  reader.cstring();
  const sql = reader.cstring();
  const count = reader.i16();
  return { sql, types: Array.from({ length: count }, () => reader.i32()) };
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

describe("extended query", () => {
  test("sends Parse, Bind, Describe, Execute, Sync in order with ? numbered", async () => {
    let seen: Array<{ type: string; payload: Buffer }> = [];
    const subject = await open(async (client) => {
      seen = await answerQuery(client, [["id", OID.INT4]], [["7"]], "SELECT 1");
    });
    const result = await subject.query("SELECT id FROM t WHERE a = ? AND b = '?'", ["x"]);
    expect(seen.map((message) => message.type)).toEqual(["P", "B", "D", "E", "S"]);
    expect(parsedSql(seen[0]?.payload as Buffer)).toEqual({
      sql: "SELECT id FROM t WHERE a = $1 AND b = '?'",
      types: [0],
    });
    expect(result.rows).toEqual([{ id: 7 }]);
    expect(result.affectedRows).toBe(0);
    expect(result.changedRows).toBeNull();
    expect(result.insertId).toBeNull();
    expect(subject.state).toBe("idle");
  });

  test("decodes NULL as an absent key and keeps the last of duplicate names", async () => {
    const subject = await open(async (client) => {
      await answerQuery(
        client,
        [
          ["a", OID.TEXT],
          ["b", OID.BOOL],
          ["a", OID.INT8],
        ],
        [[null, "t", "9007199254740993"]],
        "SELECT 1",
      );
    });
    expect((await subject.query("SELECT 1")).rows).toEqual([{ b: true, a: "9007199254740993" }]);
  });

  test("affectedRows from the tag and insertId from the insertIdColumn (RETURNING)", async () => {
    const subject = await open(async (client) => {
      await answerQuery(client, [["id", OID.INT8]], [["41"], ["42"]], "INSERT 0 2");
    });
    const result = await subject.query("INSERT INTO t (a) VALUES (?), (?) RETURNING id", [1, 2], {
      insertIdColumn: "id",
    });
    expect(result.affectedRows).toBe(2);
    expect(result.insertId).toBe(41);
  });

  test("column names on request", async () => {
    const subject = await open(async (client) => {
      await answerQuery(
        client,
        [
          ["x", OID.INT4],
          ["y", OID.TEXT],
        ],
        [],
        "SELECT 0",
      );
    });
    expect((await subject.query("SELECT 1", [], { columns: true })).columns).toEqual(["x", "y"]);
  });

  test("binds text with OID 0, Buffers as binary bytea, null as -1", async () => {
    let bindPayload: Buffer = Buffer.alloc(0);
    let types: number[] = [];
    const subject = await open(async (client) => {
      const seen = await answerQuery(client, [], [], "UPDATE 1");
      types = parsedSql(seen[0]?.payload as Buffer).types;
      bindPayload = seen[1]?.payload as Buffer;
    });
    await subject.query("UPDATE t SET a = ?, b = ?, c = ?, d = ?, e = ?", [
      12.5,
      true,
      null,
      Buffer.from([0xff, 0]),
      10n,
    ]);
    expect(types).toEqual([0, 0, 0, OID.BYTEA, 0]);
    const reader = new MessageReader(bindPayload);
    reader.cstring();
    reader.cstring();
    expect(Array.from({ length: reader.i16() }, () => reader.i16())).toEqual([0, 0, 0, 1, 0]);
    expect(reader.i16()).toBe(5);
    const values: Array<string | null> = [];
    for (let index = 0; index < 5; index += 1) {
      const length = reader.i32();
      values.push(length === -1 ? null : reader.bytes(length).toString("latin1"));
    }
    expect(values).toEqual(["12.5", "true", null, "\xff\0", "10"]);
  });

  test("a wrong param count or NaN fails before anything is sent", async () => {
    let messages = 0;
    const subject = await open(async (client) => {
      client.socket.on("data", () => {
        messages += 1;
      });
    });
    expect((await failure(subject.query("SELECT ?", [1, 2]))).code).toBe("PARAMS_INVALID");
    expect((await failure(subject.query("SELECT ?", [Number.NaN]))).code).toBe("PARAMS_INVALID");
    await sleep(20);
    expect(messages).toBe(0);
    expect(subject.state).toBe("idle");
  });
});

describe("errors and transaction status", () => {
  test("a server error is mapped and the connection stays usable", async () => {
    const subject = await open(async (client) => {
      await client.readUntil("S");
      client.sendRaw(Buffer.concat([pg.error("23505", "dup", "ERROR", { n: "t_a_key" }), pg.ready()]));
      await answerQuery(client, [["v", OID.INT4]], [["1"]], "SELECT 1");
    });
    const error = await failure(subject.query("INSERT INTO t VALUES (1)"));
    expect(error).toMatchObject({ code: "UNIQUE_VIOLATION", details: { constraint: "t_a_key", sqlState: "23505" } });
    expect((await subject.query("SELECT 1")).rows).toEqual([{ v: 1 }]);
  });

  test("ReadyForQuery E: holdsTransaction, and 25P02 is TX_ABORTED", async () => {
    const subject = await open(async (client) => {
      await client.readUntil("S");
      client.sendRaw(Buffer.concat([pg.error("22012", "division by zero"), pg.ready("E")]));
      await client.readUntil("S");
      client.sendRaw(Buffer.concat([pg.error("25P02", "current transaction is aborted"), pg.ready("E")]));
    });
    expect((await failure(subject.query("SELECT 1/0"))).code).toBe("INVALID_VALUE");
    expect(subject.txStatus).toBe("E");
    expect(subject.holdsTransaction).toBe(true);
    expect((await failure(subject.query("SELECT 1"))).code).toBe("TX_ABORTED");
  });

  test("COPY FROM STDIN: CopyFail is sent, STATEMENT_UNSUPPORTED, connection usable", async () => {
    let copyFailed = false;
    const subject = await open(async (client) => {
      await client.readUntil("S");
      client.sendRaw(Buffer.concat([pg.parseComplete(), pg.bindComplete(), pg.noData(), pg.copyIn()]));
      copyFailed = (await client.read()).type === "f";
      expect((await client.read()).type).toBe("S");
      client.sendRaw(Buffer.concat([pg.error("57014", "COPY from stdin failed"), pg.ready()]));
      await answerQuery(client, [], [], "SELECT 0");
    });
    expect((await failure(subject.query("COPY t FROM STDIN"))).code).toBe("STATEMENT_UNSUPPORTED");
    expect(copyFailed).toBe(true);
    await subject.query("SELECT 1");
  });

  test("more rows than maxRows: RESULT_TOO_LARGE, the answer is read to its end", async () => {
    const subject = await open(async (client) => {
      await answerQuery(client, [["v", OID.INT4]], [["1"], ["2"], ["3"]], "SELECT 3");
      await answerQuery(client, [["v", OID.INT4]], [["1"]], "SELECT 1");
    }, 2);
    expect((await failure(subject.query("SELECT v FROM t"))).code).toBe("RESULT_TOO_LARGE");
    expect((await subject.query("SELECT 1")).rows).toEqual([{ v: 1 }]);
  });

  test("WARNING notices are counted, other notices and notifications absorbed", async () => {
    const subject = await open(async (client) => {
      await client.readUntil("S");
      client.sendRaw(
        Buffer.concat([
          pg.parseComplete(),
          pg.notice("WARNING"),
          pg.notice("NOTICE"),
          pg.notification(),
          pg.bindComplete(),
          pg.noData(),
          pg.complete("UPDATE 0"),
          pg.ready(),
        ]),
      );
    });
    expect((await subject.query("UPDATE t SET a = 1")).warnings).toBe(1);
  });
});

describe("session parameters and idle messages", () => {
  test("standard_conforming_strings turned off by a query: the query fails and the connection closes", async () => {
    const subject = await open(async (client) => {
      await client.readUntil("S");
      client.sendRaw(
        Buffer.concat([
          pg.parseComplete(),
          pg.bindComplete(),
          pg.noData(),
          pg.parameter("standard_conforming_strings", "off"),
          pg.complete("SELECT 1"),
          pg.ready(),
        ]),
      );
    });
    const error = await failure(subject.query("SELECT set_config('standard_conforming_strings', 'off', false)"));
    expect(error.code).toBe("STATEMENT_UNSUPPORTED");
    expect(subject.isOpen).toBe(false);
    expect(await subject.idle()).toBe(false);
  });

  test("notices and notifications while idle are absorbed", async () => {
    const subject = await open(async (client) => {
      client.sendRaw(Buffer.concat([pg.notice("NOTICE"), pg.notification(), pg.parameter("TimeZone", "UTC")]));
      await answerQuery(client, [], [], "SELECT 0");
    });
    await waitUntil(() => subject.parameter("TimeZone") === "UTC");
    expect(subject.isOpen).toBe(true);
    expect(subject.parameter("TimeZone")).toBe("UTC");
    await subject.query("SELECT 1");
  });

  test("a FATAL error while idle (server shutdown) closes the connection", async () => {
    const subject = await open(async (client) => {
      client.sendRaw(pg.error("57P01", "terminating connection due to administrator command", "FATAL"));
      // A real server closes the socket after a FATAL; the driver must not rely on it (A-02).
      client.close();
    });
    await waitUntil(() => !subject.isOpen);
    expect(subject.isOpen).toBe(false);
  });

  test("ping is a Sync answered by ReadyForQuery", async () => {
    let type = "";
    const subject = await open(async (client) => {
      type = (await client.read()).type;
      client.sendRaw(pg.ready("I"));
    });
    await subject.ping();
    expect(type).toBe("S");
  });
});

describe("query timeout", () => {
  test("QUERY_TIMEOUT on time, CancelRequest with the backend key, connection reused after 57014", async () => {
    let release: () => void = () => undefined;
    const canceled = new Promise<void>((resolve) => {
      release = resolve;
    });
    const subject = await open(async (client) => {
      await client.readUntil("S");
      await canceled;
      client.sendRaw(
        Buffer.concat([
          pg.parseComplete(),
          pg.bindComplete(),
          pg.error("57014", "canceling statement due to user request"),
          pg.ready(),
        ]),
      );
      await answerQuery(client, [["v", OID.INT4]], [["5"]], "SELECT 1");
    });
    const started = performance.now();
    const error = await failure(subject.query("SELECT pg_sleep(5)", [], { timeoutMs: 100 }));
    expect(error.code).toBe("QUERY_TIMEOUT");
    expect(performance.now() - started).toBeLessThan(400);
    expect(subject.state).toBe("cancelling");
    await waitUntil(() => (server?.cancels.length ?? 0) > 0);
    expect(server?.cancels).toEqual([{ processId: PROCESS_ID, secretKey: SECRET_KEY }]);
    release();
    expect(await subject.idle()).toBe(true);
    expect((await subject.query("SELECT 1")).rows).toEqual([{ v: 5 }]);
  });

  test("the CancelRequest goes to the address of the connection, not to a new resolution of the name", async () => {
    server = await startFakePgServer(async (client) => {
      await acceptStartup(client);
      await client.readUntil("S");
    });
    const port = server.port;
    // Another server behind the same name: a second resolution of "localhost" now lists it first.
    let decoyConnections = 0;
    const decoy = createServer((socket) => {
      decoyConnections += 1;
      socket.destroy();
    });
    await new Promise<void>((resolve) => decoy.listen(port, "127.0.0.2", resolve));
    let lookups = 0;
    const lookup = (
      _host: string,
      _options: unknown,
      callback: (error: NodeJS.ErrnoException | null, addresses: LookupAddress[]) => void,
    ) => {
      lookups += 1;
      const first = { address: "127.0.0.1", family: 4 };
      callback(null, lookups === 1 ? [first] : [{ address: "127.0.0.2", family: 4 }, first]);
    };
    try {
      connection = await connectPostgres(
        pgParams(port, { endpoint: { kind: "tcp", host: "localhost", port }, lookup }),
      );
      expect((await failure(connection.query("SELECT pg_sleep(60)", [], { timeoutMs: 50 }))).code).toBe(
        "QUERY_TIMEOUT",
      );
      expect(await waitUntil(() => (server?.cancels.length ?? 0) + decoyConnections > 0)).toBe(true);
      expect(decoyConnections).toBe(0);
      expect(server.cancels).toEqual([{ processId: PROCESS_ID, secretKey: SECRET_KEY }]);
    } finally {
      await new Promise<void>((resolve) => decoy.close(() => resolve()));
    }
  });

  test("a query that never ends after the cancel: the socket is destroyed after the grace period", async () => {
    const subject = await open(async (client) => {
      await client.readUntil("S");
    });
    expect((await failure(subject.query("SELECT pg_sleep(60)", [], { timeoutMs: 50 }))).code).toBe("QUERY_TIMEOUT");
    expect(await subject.idle()).toBe(false);
    expect(subject.state).toBe("closed");
  });
});
