// driver/tests/unit/mysql/packets.test.ts

import { describe, expect, test } from "bun:test";
import { connectError, parseErrPacket } from "../../../src/mysql/err-packet";
import { changedRows, parseEofPacket, parseOkPacket } from "../../../src/mysql/ok-packet";
import { errPacket } from "../../support/mysql-packets";
import { eof, ok } from "../../support/mysql-results";
import { checkScaling } from "../../support/scaling";

/** Small enough that a quadratic regression fails on its ratio well before Bun's 5 s timeout. */
const LINEAR_CHECK_SIZE = 4096;

describe("parseErrPacket", () => {
  test("reads errno, SQL state and message", () => {
    expect(parseErrPacket(errPacket(1045, "28000", "Access denied for user 'x'@'y'"))).toEqual({
      errno: 1045,
      sqlState: "28000",
      message: "Access denied for user 'x'@'y'",
    });
  });

  test("accepts an ERR packet without SQL state marker", () => {
    expect(parseErrPacket(Buffer.from([0xff, 0x10, 0x04, 0x41]))).toEqual({
      errno: 1040,
      sqlState: null,
      message: "A",
    });
  });
});

describe("connectError", () => {
  test.each([
    [1045, "AUTH_FAILED", false],
    [1698, "AUTH_FAILED", false],
    [1862, "AUTH_FAILED", false],
    [1251, "AUTH_UNSUPPORTED", false],
    [1044, "PERMISSION_DENIED", false],
    [3159, "TLS_REQUIRED", false],
    [1040, "CONNECT_FAILED", true],
    [1129, "CONNECT_FAILED", false],
    [1049, "CONNECT_FAILED", false],
  ])("errno %d → %s (retryable %s)", (errno, code, retryable) => {
    const error = connectError({ errno, sqlState: "HY000", message: "server text with 'value'" });
    expect(error.code).toBe(code as never);
    expect(error.details).toMatchObject({
      dbCode: errno,
      sqlState: "HY000",
      dbMessage: "server text with 'value'",
      retryable,
    });
    expect(error.message).not.toContain("value");
  });
});

describe("parseOkPacket", () => {
  test("reads affected rows, insert id, status and warnings", () => {
    const payload = Buffer.from([0x00, 0xfc, 0x2c, 0x01, 0x07, 0x02, 0x00, 0x03, 0x00]);
    expect(parseOkPacket(payload)).toEqual({ affectedRows: 300, insertId: 7, statusFlags: 2, warnings: 3, info: "" });
  });

  test("refuses a packet that is not OK", () => {
    expect(() => parseOkPacket(Buffer.from([0x01]))).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
  });

  test("a 64-bit insert id above 2^53 - 1 is a string", () => {
    expect(parseOkPacket(ok({ insertId: 2n ** 60n })).insertId).toBe("1152921504606846976");
    expect(parseOkPacket(ok({ insertId: 2n ** 53n - 1n })).insertId).toBe(9007199254740991);
  });

  test("keeps the info text", () => {
    expect(parseOkPacket(ok({ info: "Rows matched: 3  Changed: 1  Warnings: 0" })).info).toBe(
      "Rows matched: 3  Changed: 1  Warnings: 0",
    );
  });

  test("keeps an info text sent without its length", () => {
    const text = "Rows matched: 3  Changed: 1  Warnings: 0";
    expect(parseOkPacket(Buffer.concat([ok(), Buffer.from(text)])).info).toBe(text);
  });

  test("the end of a result set (0xfe header) only through parseEofPacket", () => {
    expect(parseEofPacket(eof({ warnings: 2 })).warnings).toBe(2);
    expect(() => parseOkPacket(eof())).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
    expect(() => parseEofPacket(ok())).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
  });
});

describe("changedRows", () => {
  const info = "Rows matched: 3  Changed: 1  Warnings: 0";

  test.each([
    ["UPDATE users SET a = ?", info, 3, 1],
    ["  /* tag */ update users SET a = 1", info, 3, 1],
    ["-- note\nUPDATE users SET a = 1", info, 3, 1],
    ["UPDATE users SET a = 1", "Lignes trouvées : 3  Changées : 2  Avertissements : 0", 3, 2],
    ["DELETE FROM users", "", 4, 4],
    ["INSERT INTO t VALUES (1),(2)", "Records: 2  Duplicates: 0  Warnings: 0", 2, 2],
    // 48 bytes long: the length byte sent before the text is the digit "0".
    ["UPDATE users SET a = 1", "Rows matched: 50000  Changed: 12345  Warnings: 0", 50000, 12345],
    ["UPDATE users SET a = 1", "", 5, 5],
    ["WITH c AS (SELECT 1 AS id) UPDATE users JOIN c USING (id) SET a = 1", info, 3, 1],
    ["# note\n with c AS (SELECT 1) DELETE FROM users", "", 2, 2],
    ["/* unterminated update", info, 3, 3],
    ["updated_at_reset()", info, 3, 3],
    ["", "", 0, 0],
  ])("%s", (sql, text, affectedRows, expected) => {
    const packet = parseOkPacket(ok({ affectedRows, info: text }));
    expect(changedRows(sql, packet)).toBe(expected);
  });

  // The statement text comes from the caller: reading its first keyword must stay linear. The
  // cost at 2n over the cost at n tells it whatever the speed of the runner (A-13).
  test.each([
    ["spaces before an INSERT", (n: number) => `\n${" ".repeat(n)}INSERT INTO t VALUES (?)`],
    ["an unterminated comment", (n: number) => `/*${" ".repeat(n)}`],
    ["many empty comments", (n: number) => `${"/**/ ".repeat(n)}INSERT INTO t VALUES (1)`],
    ["many line comments", (n: number) => `${"--\n".repeat(n)}INSERT INTO t VALUES (1)`],
  ])("linear time on %s", (_name, build) => {
    const packet = parseOkPacket(ok({ affectedRows: 1 }));
    expect(changedRows(build(10_000), packet)).toBe(1);
    const result = checkScaling(build, (sql) => changedRows(sql, packet), LINEAR_CHECK_SIZE);
    expect(result.ok ? "linear" : result.detail).toBe("linear");
  });
});
