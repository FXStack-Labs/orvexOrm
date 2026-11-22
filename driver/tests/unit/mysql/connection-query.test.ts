// driver/tests/unit/mysql/connection-query.test.ts
// Query path against the scripted server: text protocol without params, prepared statements
// with their LRU cache and re-preparation, OK packets, errors and result limits.

import { afterEach, describe, expect, test } from "bun:test";
import { connectMysql, type MysqlConnection } from "../../../src/mysql/connection";
import { COLUMN_TYPE as T } from "../../../src/mysql/constants";
import { type FakeClient, type FakeServer, type Script, startFakeServer } from "../../support/fake-mysql-server";
import { tcpParams } from "../../support/mysql-connect-params";
import { errPacket, greeting, moreData, okPacket } from "../../support/mysql-packets";
import {
  binaryRow,
  type ColumnSpec,
  columnCount,
  columnDef,
  eof,
  ok,
  prepareOk,
  textResult,
  textRow,
} from "../../support/mysql-results";

let server: FakeServer | undefined;
let connection: MysqlConnection | undefined;

afterEach(async () => {
  connection?.destroy();
  connection = undefined;
  await server?.close();
  server = undefined;
});

const COM_QUERY = 0x03;
const COM_STMT_PREPARE = 0x16;
const COM_STMT_EXECUTE = 0x17;
const COM_STMT_CLOSE = 0x19;

const ID: ColumnSpec = { name: "id", type: T.LONG };

async function authenticateFast(client: FakeClient): Promise<void> {
  await client.send(greeting(), 0);
  await client.read();
  await client.reply(moreData(Buffer.from([0x03])));
  await client.reply(okPacket());
}

async function replyAll(client: FakeClient, packets: readonly Buffer[]): Promise<void> {
  for (const packet of packets) await client.reply(packet);
}

/** Answers one prepare of `columns` result columns and `params` placeholders, as statement `id`. */
async function answerPrepare(client: FakeClient, id: number, params: number, columns: readonly ColumnSpec[]) {
  const paramDefs = Array.from({ length: params }, () => columnDef({ name: "?", type: T.VAR_STRING }));
  await replyAll(client, [prepareOk(id, columns.length, params), ...paramDefs, ...columns.map(columnDef)]);
}

async function answerRows(client: FakeClient, columns: readonly ColumnSpec[], rows: Buffer[]) {
  await replyAll(client, [columnCount(columns.length), ...columns.map(columnDef), ...rows, eof()]);
}

/** timezone=utc: the session time zone is set once, right after authentication (A-14). */
const sessionSetups: string[] = [];

async function open(script: Script, overrides = {}): Promise<void> {
  server = await startFakeServer(async (client) => {
    await authenticateFast(client);
    sessionSetups.push((await client.read()).payload.subarray(1).toString());
    await client.reply(okPacket());
    await script(client);
  });
  connection = await connectMysql(
    tcpParams(server.port, { results: { timezone: "utc", maxRows: 3, maxResultBytes: 1 << 20 }, ...overrides }),
  );
}

function conn(): MysqlConnection {
  if (connection === undefined) throw new Error("no connection");
  return connection;
}

async function readCommand(client: FakeClient): Promise<Buffer> {
  return (await client.read()).payload;
}

describe("session setup", () => {
  test("timezone=utc sends SET time_zone = '+00:00' once, as a text query", async () => {
    sessionSetups.length = 0;
    await open(async () => undefined);
    expect(sessionSetups).toEqual(["SET time_zone = '+00:00'"]);
  });
});

describe("query without params: text protocol", () => {
  test("COM_QUERY, rows as objects, NULL left out", async () => {
    let request: Buffer | undefined;
    await open(async (client) => {
      request = await readCommand(client);
      await replyAll(
        client,
        textResult(
          [ID, { name: "name", type: T.VAR_STRING }],
          [
            ["1", "ann"],
            ["2", null],
          ],
        ),
      );
    });
    const result = await conn().query("SELECT id, name FROM users");
    expect(request?.[0]).toBe(COM_QUERY);
    expect(request?.subarray(1).toString()).toBe("SELECT id, name FROM users");
    expect(result).toEqual({
      rows: [{ id: 1, name: "ann" }, { id: 2 }],
      affectedRows: 0,
      changedRows: 0,
      insertId: null,
      warnings: 0,
    });
  });

  test("columns on request, and a __proto__ column is an own property", async () => {
    await open(async (client) => {
      await readCommand(client);
      await replyAll(client, textResult([{ name: "__proto__", type: T.VAR_STRING }], [["x"]]));
    });
    const result = await conn().query("SELECT 1", [], { columns: true });
    expect(result.columns).toEqual(["__proto__"]);
    const row = result.rows[0] ?? {};
    expect(Object.getPrototypeOf(row)).toBe(Object.prototype);
    expect(Object.keys(row)).toEqual(["__proto__"]);
  });

  test("OK packet: found rows, changed rows from the UPDATE info, insert id", async () => {
    await open(async (client) => {
      await readCommand(client);
      await client.reply(ok({ affectedRows: 3, info: "Rows matched: 3  Changed: 1  Warnings: 0", warnings: 1 }));
      await readCommand(client);
      await client.reply(ok({ affectedRows: 1, insertId: 2n ** 60n }));
    });
    expect(await conn().query("UPDATE t SET a = 1")).toEqual({
      rows: [],
      affectedRows: 3,
      changedRows: 1,
      insertId: null,
      warnings: 1,
    });
    expect((await conn().query("INSERT INTO t () VALUES ()")).insertId).toBe("1152921504606846976");
  });

  test("a server error is mapped, and the connection stays usable", async () => {
    await open(async (client) => {
      await readCommand(client);
      await client.reply(errPacket(1064, "42000", "You have an error near 'SELECT 2'"));
      await readCommand(client);
      await client.reply(okPacket());
    });
    await expect(conn().query("SELECT 1; SELECT 2")).rejects.toMatchObject({ code: "SYNTAX_ERROR" });
    await conn().ping();
  });

  test("an error in the middle of the rows is mapped, the connection stays usable", async () => {
    await open(async (client) => {
      await readCommand(client);
      await replyAll(client, [columnCount(1), columnDef(ID), textRow(["1"]), errPacket(1317, "70100", "interrupted")]);
      await readCommand(client);
      await client.reply(okPacket());
    });
    await expect(conn().query("SELECT id FROM t")).rejects.toMatchObject({ code: "QUERY_TIMEOUT" });
    await conn().ping();
  });

  test("LOCAL INFILE: an empty packet is sent back, then PROTOCOL_ERROR", async () => {
    let answer: Buffer | undefined;
    await open(async (client) => {
      await readCommand(client);
      await client.reply(Buffer.concat([Buffer.from([0xfb]), Buffer.from("/etc/passwd")]));
      answer = await readCommand(client);
      await client.reply(errPacket(1083, "42000", "aborted"));
    });
    await expect(conn().query("LOAD DATA LOCAL INFILE 'x' INTO TABLE t")).rejects.toMatchObject({
      code: "PROTOCOL_ERROR",
    });
    await Bun.sleep(20);
    expect(answer).toEqual(Buffer.alloc(0));
  });

  test("more results announced by the server: STATEMENT_UNSUPPORTED, connection closed", async () => {
    await open(async (client) => {
      await readCommand(client);
      await client.reply(ok({ status: 0x0002 | 0x0008 }));
    });
    await expect(conn().query("CALL p()")).rejects.toMatchObject({ code: "STATEMENT_UNSUPPORTED" });
    expect(await conn().idle()).toBe(false);
  });

  test("more rows than maxRows: RESULT_TOO_LARGE once the result is drained", async () => {
    await open(async (client) => {
      await readCommand(client);
      await replyAll(client, textResult([ID], [["1"], ["2"], ["3"], ["4"], ["5"]]));
      await readCommand(client);
      await client.reply(okPacket());
    });
    await expect(conn().query("SELECT id FROM t")).rejects.toMatchObject({ code: "RESULT_TOO_LARGE" });
    await conn().ping();
  });

  test("more bytes than maxResultBytes: RESULT_TOO_LARGE", async () => {
    const big = "x".repeat(700_000);
    await open(async (client) => {
      await readCommand(client);
      await replyAll(client, textResult([{ name: "s", type: T.VAR_STRING }], [[big], [big]]));
    });
    await expect(conn().query("SELECT s FROM t")).rejects.toMatchObject({ code: "RESULT_TOO_LARGE" });
  });

  test("column definitions count toward maxResultBytes: RESULT_TOO_LARGE, connection usable", async () => {
    const wide = Array.from({ length: 50 }, (_, index) => ({ name: `c${index}`, type: T.LONG }));
    await open(
      async (client) => {
        await readCommand(client);
        await replyAll(client, textResult(wide, [wide.map(() => "1")]));
        await readCommand(client);
        await client.reply(okPacket());
      },
      { results: { timezone: "utc", maxRows: 10, maxResultBytes: 500 } },
    );
    await expect(conn().query("SELECT * FROM wide")).rejects.toMatchObject({ code: "RESULT_TOO_LARGE" });
    await conn().ping();
  });

  test("a second query while one runs is refused", async () => {
    await open(async (client) => {
      await readCommand(client);
      await Bun.sleep(30);
      await client.reply(okPacket());
    });
    const first = conn().query("DO 1");
    await expect(conn().query("DO 2")).rejects.toMatchObject({ code: "INTERNAL_ERROR" });
    await first;
  });
});

describe("query with params: prepared statements", () => {
  test("prepared once, executed twice with binary rows decoded from the EXECUTE metadata", async () => {
    const commands: number[] = [];
    await open(async (client) => {
      const prepare = await readCommand(client);
      commands.push(prepare[0] ?? -1);
      await answerPrepare(client, 9, 1, [ID]);
      for (const value of [1, 2]) {
        const execute = await readCommand(client);
        commands.push(execute[0] ?? -1);
        const wide = { name: "id", type: T.LONGLONG };
        const bytes = Buffer.alloc(8);
        bytes.writeBigInt64LE(BigInt(value));
        await answerRows(
          client,
          [wide, { name: "added", type: T.TINY, length: 1 }],
          [binaryRow([bytes, Buffer.from([1])])],
        );
      }
    });
    expect((await conn().query("SELECT * FROM t WHERE id = ?", [1])).rows).toEqual([{ id: 1, added: true }]);
    expect((await conn().query("SELECT * FROM t WHERE id = ?", [2])).rows).toEqual([{ id: 2, added: true }]);
    expect(commands).toEqual([COM_STMT_PREPARE, COM_STMT_EXECUTE, COM_STMT_EXECUTE]);
  });

  test("the least recently used statement is closed once the new one is prepared", async () => {
    const commands: string[] = [];
    await open(
      async (client) => {
        for (const id of [1, 2]) {
          const prepare = await readCommand(client);
          commands.push(`prepare ${prepare.subarray(1).toString()}`);
          await answerPrepare(client, id, 1, []);
          if (id === 2) {
            const close = await readCommand(client);
            commands.push(`close ${close[0] === COM_STMT_CLOSE ? close.readUInt32LE(1) : -1}`);
          }
          await readCommand(client);
          commands.push("execute");
          await client.reply(ok());
        }
      },
      { statementCacheSize: 1 },
    );
    await conn().query("DO ?", [1]);
    await conn().query("DO ? + 1", [1]);
    expect(commands).toEqual(["prepare DO ?", "execute", "prepare DO ? + 1", "close 1", "execute"]);
  });

  test("a failed prepare evicts nothing: the cached statement is still executed", async () => {
    const commands: string[] = [];
    await open(
      async (client) => {
        commands.push(`prepare ${(await readCommand(client)).subarray(1).toString()}`);
        await answerPrepare(client, 1, 1, []);
        await readCommand(client);
        commands.push("execute 1");
        await client.reply(ok());
        commands.push(`prepare ${(await readCommand(client)).subarray(1).toString()}`);
        await client.reply(errPacket(1146, "42S02", "Table 'game.nope' doesn't exist"));
        const next = await readCommand(client);
        commands.push(next[0] === COM_STMT_EXECUTE ? `execute ${next.readUInt32LE(1)}` : `other ${next[0]}`);
        await client.reply(ok());
      },
      { statementCacheSize: 1 },
    );
    await conn().query("DO ?", [1]);
    await expect(conn().query("SELECT * FROM nope WHERE id = ?", [1])).rejects.toMatchObject({
      code: "UNDEFINED_TABLE",
    });
    await conn().query("DO ?", [2]);
    expect(commands).toEqual(["prepare DO ?", "execute 1", "prepare SELECT * FROM nope WHERE id = ?", "execute 1"]);
  });

  test("error 1615 on EXECUTE: closed, prepared again and executed once more", async () => {
    const commands: number[] = [];
    await open(async (client) => {
      for (const id of [1, 2]) {
        commands.push((await readCommand(client))[0] ?? -1);
        await answerPrepare(client, id, 1, []);
        commands.push((await readCommand(client))[0] ?? -1);
        if (id === 1) {
          await client.reply(errPacket(1615, "HY000", "Prepared statement needs to be re-prepared"));
          commands.push((await readCommand(client))[0] ?? -1);
        } else {
          await client.reply(ok({ affectedRows: 1 }));
        }
      }
    });
    expect((await conn().query("UPDATE t SET a = ?", [1])).affectedRows).toBe(1);
    expect(commands).toEqual([COM_STMT_PREPARE, COM_STMT_EXECUTE, COM_STMT_CLOSE, COM_STMT_PREPARE, COM_STMT_EXECUTE]);
  });

  test("a placeholder count that differs from the params is PARAMS_INVALID, nothing executed", async () => {
    let executed = false;
    await open(async (client) => {
      await readCommand(client);
      await answerPrepare(client, 1, 2, []);
      await readCommand(client);
      executed = true;
    });
    await expect(conn().query("SELECT ?, ?", [1])).rejects.toMatchObject({ code: "PARAMS_INVALID" });
    await Bun.sleep(20);
    expect(executed).toBe(false);
  });

  test("a statement the server cannot prepare is STATEMENT_UNSUPPORTED", async () => {
    await open(async (client) => {
      await readCommand(client);
      await client.reply(
        errPacket(1295, "HY000", "This command is not supported in the prepared statement protocol yet"),
      );
    });
    await expect(conn().query("LOCK TABLES t WRITE", [1])).rejects.toMatchObject({ code: "STATEMENT_UNSUPPORTED" });
  });
});

describe("session state and per-call limits", () => {
  const IN_TRANSACTION = 0x0003;
  const AUTOCOMMIT_OFF = 0x0000;

  test("holdsTransaction follows the status flags of the last OK or end-of-rows packet", async () => {
    await open(async (client) => {
      await readCommand(client);
      await client.reply(ok({ status: IN_TRANSACTION }));
      await readCommand(client);
      await client.reply(ok());
      await readCommand(client);
      await client.reply(ok({ status: AUTOCOMMIT_OFF }));
      await readCommand(client);
      await replyAll(client, [columnCount(1), columnDef(ID), textRow(["1"]), eof({ status: 0x0002 })]);
    });
    expect(conn().holdsTransaction).toBe(false);
    await conn().query("START TRANSACTION");
    expect(conn().holdsTransaction).toBe(true);
    await conn().query("COMMIT");
    expect(conn().holdsTransaction).toBe(false);
    await conn().query("SET autocommit = 0");
    expect(conn().holdsTransaction).toBe(true);
    await conn().query("SELECT 1");
    expect(conn().holdsTransaction).toBe(false);
  });

  test("options.limits replaces the result limits for one call, and lastResultBytes counts what was read", async () => {
    await open(async (client) => {
      await readCommand(client);
      await answerRows(client, [ID], [textRow(["1"]), textRow(["2"])]);
      await readCommand(client);
      await answerRows(client, [ID], [textRow(["1"]), textRow(["2"])]);
    });
    const first = await conn().query("SELECT id FROM t");
    expect(first.rows).toHaveLength(2);
    expect(conn().lastResultBytes).toBeGreaterThan(0);
    await expect(
      conn().query("SELECT id FROM t", [], { limits: { maxRows: 1, maxResultBytes: 1 << 20 } }),
    ).rejects.toMatchObject({ code: "RESULT_TOO_LARGE" });
  });
});
