// driver/tests/unit/mysql/packets.test.ts

import { describe, expect, test } from "bun:test";
import { connectError, parseErrPacket } from "../../../src/mysql/err-packet";
import { parseOkPacket } from "../../../src/mysql/ok-packet";
import { errPacket } from "../../support/mysql-packets";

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
    expect(parseOkPacket(payload)).toEqual({ affectedRows: 300, insertId: 7, statusFlags: 2, warnings: 3 });
  });

  test("refuses a packet that is not OK", () => {
    expect(() => parseOkPacket(Buffer.from([0x01]))).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
  });
});
