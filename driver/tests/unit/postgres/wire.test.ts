// driver/tests/unit/postgres/wire.test.ts
// PostgreSQL v3 wire format: frontend messages, backend framing (split at every byte),
// big-endian reader.

import { describe, expect, test } from "bun:test";
import { OID } from "../../../src/postgres/constants";
import { readFields } from "../../../src/postgres/extended-query";
import { PgFramer } from "../../../src/postgres/framing";
import {
  bind,
  cancelRequest,
  copyFail,
  describePortal,
  execute,
  parse,
  passwordMessage,
  saslInitialResponse,
  saslResponse,
  sslRequest,
  startupMessage,
  sync,
  terminate,
} from "../../../src/postgres/messages";
import { MessageReader } from "../../../src/postgres/reader";
import { DriverError } from "../../../src/protocol/envelope";
import { pg } from "../../support/fake-pg-server";

function backend(type: string, payload: Buffer): Buffer {
  const header = Buffer.alloc(5);
  header.write(type, 0, "latin1");
  header.writeInt32BE(payload.length + 4, 1);
  return Buffer.concat([header, payload]);
}

describe("frontend messages", () => {
  test("StartupMessage: length, protocol 3.0, key/value pairs, final NUL", () => {
    const message = startupMessage([
      ["user", "app"],
      ["database", "game"],
    ]);
    expect(message.readInt32BE(0)).toBe(message.length);
    expect(message.readInt32BE(4)).toBe(196608);
    expect(message.subarray(8).toString("utf8")).toBe("user\0app\0database\0game\0\0");
  });

  test("SSLRequest is the 8-byte magic", () => {
    expect([...sslRequest()]).toEqual([0, 0, 0, 8, 0x04, 0xd2, 0x16, 0x2f]);
  });

  test("CancelRequest carries the process id and the secret key", () => {
    const message = cancelRequest(1234, Buffer.from([1, 2, 3, 4]));
    expect(message.length).toBe(16);
    expect(message.readInt32BE(0)).toBe(16);
    expect(message.readInt32BE(4)).toBe(80877102);
    expect(message.readInt32BE(8)).toBe(1234);
    expect([...message.subarray(12)]).toEqual([1, 2, 3, 4]);
  });

  test("PasswordMessage is 'p' with a NUL-terminated text", () => {
    const message = passwordMessage("md5abc");
    expect(message.toString("latin1", 0, 1)).toBe("p");
    expect(message.readInt32BE(1)).toBe(message.length - 1);
    expect(message.subarray(5).toString("utf8")).toBe("md5abc\0");
  });

  test("SASLInitialResponse names the mechanism and sizes the data", () => {
    const message = saslInitialResponse("SCRAM-SHA-256", Buffer.from("n,,n=,r=x"));
    const reader = new MessageReader(message.subarray(5));
    expect(reader.cstring()).toBe("SCRAM-SHA-256");
    expect(reader.i32()).toBe(9);
    expect(reader.rest().toString()).toBe("n,,n=,r=x");
    expect(saslResponse(Buffer.from("c=biws")).subarray(5).toString()).toBe("c=biws");
  });

  test("Parse: unnamed statement, SQL, parameter type OIDs", () => {
    const message = parse("SELECT $1", [0, 17]);
    expect(message.toString("latin1", 0, 1)).toBe("P");
    const reader = new MessageReader(message.subarray(5));
    expect(reader.cstring()).toBe("");
    expect(reader.cstring()).toBe("SELECT $1");
    expect(reader.i16()).toBe(2);
    expect(reader.i32()).toBe(0);
    expect(reader.i32()).toBe(17);
    expect(reader.atEnd()).toBe(true);
  });

  test("Bind: unnamed portal, per-parameter formats, NULL as -1, every result in text", () => {
    const message = bind([Buffer.from("42"), null, Buffer.from([0xff])], [0, 0, 1]);
    expect(message.toString("latin1", 0, 1)).toBe("B");
    const reader = new MessageReader(message.subarray(5));
    expect(reader.cstring()).toBe("");
    expect(reader.cstring()).toBe("");
    expect(reader.i16()).toBe(3);
    expect([reader.i16(), reader.i16(), reader.i16()]).toEqual([0, 0, 1]);
    expect(reader.i16()).toBe(3);
    expect(reader.i32()).toBe(2);
    expect(reader.bytes(2).toString()).toBe("42");
    expect(reader.i32()).toBe(-1);
    expect(reader.i32()).toBe(1);
    expect([...reader.bytes(1)]).toEqual([0xff]);
    expect(reader.i16()).toBe(1);
    expect(reader.i16()).toBe(0);
    expect(reader.atEnd()).toBe(true);
  });

  test("Parse and Bind carry 40000 params as unsigned 16-bit counts", () => {
    const count = 40_000;
    const parsed = new MessageReader(parse("SELECT 1", new Array(count).fill(0)).subarray(5));
    parsed.cstring();
    parsed.cstring();
    expect(parsed.bytes(2).readUInt16BE()).toBe(count);
    const bound = new MessageReader(bind(new Array(count).fill(null), new Array(count).fill(0)).subarray(5));
    bound.cstring();
    bound.cstring();
    expect(bound.bytes(2).readUInt16BE()).toBe(count);
    bound.bytes(2 * count);
    expect(bound.bytes(2).readUInt16BE()).toBe(count);
  });

  test("Describe portal, Execute without row limit, Sync, Terminate, CopyFail", () => {
    expect([...describePortal()]).toEqual([0x44, 0, 0, 0, 6, 0x50, 0]);
    expect([...execute()]).toEqual([0x45, 0, 0, 0, 9, 0, 0, 0, 0, 0]);
    expect([...sync()]).toEqual([0x53, 0, 0, 0, 4]);
    expect([...terminate()]).toEqual([0x58, 0, 0, 0, 4]);
    expect(copyFail("no COPY").subarray(5).toString()).toBe("no COPY\0");
  });
});

describe("PgFramer", () => {
  const stream = Buffer.concat([
    backend("R", Buffer.from([0, 0, 0, 0])),
    backend("S", Buffer.from("client_encoding\0UTF8\0")),
    backend("Z", Buffer.from("I")),
  ]);

  test("splits a stream into typed messages", () => {
    const messages = new PgFramer().push(stream);
    expect(messages.map((message) => message.type)).toEqual(["R", "S", "Z"]);
    expect(messages[2]?.payload.toString()).toBe("I");
  });

  test("gives the same messages when fed one byte at a time", () => {
    const framer = new PgFramer();
    const types: string[] = [];
    for (const byte of stream) {
      for (const message of framer.push(Buffer.from([byte]))) types.push(message.type);
    }
    expect(types).toEqual(["R", "S", "Z"]);
    expect(framer.buffered).toBe(0);
  });

  test("a length below 4 is a PROTOCOL_ERROR", () => {
    const bad = Buffer.from([0x5a, 0, 0, 0, 3]);
    expect(() => new PgFramer().push(bad)).toThrow(DriverError);
  });

  test("a message above the size limit is refused before it is received", () => {
    const header = Buffer.from([0x44, 0x7f, 0, 0, 0]);
    expect(() => new PgFramer(1024).push(header)).toThrow("larger");
    // The limit is named: a row above it fails in PROTOCOL_ERROR, not RESULT_TOO_LARGE.
    expect(() => new PgFramer(1024).push(header)).toThrow("(1024 bytes)");
  });
});

describe("MessageReader", () => {
  test("reads big-endian integers and C strings, refuses reads past the end", () => {
    const reader = new MessageReader(Buffer.from([0xff, 0xfe, 0, 0, 1, 0, 0x61, 0]));
    expect(reader.i16()).toBe(-2);
    expect(reader.i32()).toBe(256);
    expect(reader.cstring()).toBe("a");
    expect(() => reader.u8()).toThrow("truncated");
  });
});

describe("readFields (RowDescription)", () => {
  const payloadOf = (message: Buffer): Buffer => message.subarray(5);

  test("reads the name and type of each column", () => {
    const payload = payloadOf(
      pg.rowDescription([
        ["n", OID.INT4],
        ["s", OID.TEXT],
      ]),
    );
    expect(readFields(payload)).toEqual([
      { name: "n", typeOid: OID.INT4 },
      { name: "s", typeOid: OID.TEXT },
    ]);
  });

  test("a negative column count is a PROTOCOL_ERROR", () => {
    expect(() => readFields(Buffer.from([0xff, 0xff, 0x41, 0x42, 0x43]))).toThrow(
      expect.objectContaining({ code: "PROTOCOL_ERROR" }),
    );
  });

  test("bytes after the last column description are a PROTOCOL_ERROR", () => {
    const payload = Buffer.concat([payloadOf(pg.rowDescription([["n", OID.INT4]])), Buffer.from([0x00])]);
    expect(() => readFields(payload)).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
  });
});
