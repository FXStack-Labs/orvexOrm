// driver/tests/unit/transport/packet-reader.test.ts

import { describe, expect, test } from "bun:test";
import { PacketReader } from "../../../src/transport/packet-reader";
import { PacketWriter } from "../../../src/transport/packet-writer";

function protocolError(run: () => unknown): void {
  expect(run).toThrow(expect.objectContaining({ code: "PROTOCOL_ERROR" }));
}

describe("PacketReader", () => {
  test("reads little-endian fixed-size integers", () => {
    const reader = new PacketReader(Buffer.from([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a]));
    expect(reader.u8()).toBe(0x01);
    expect(reader.u16()).toBe(0x0302);
    expect(reader.u24()).toBe(0x060504);
    expect(reader.u32()).toBe(0x0a090807);
    expect(reader.atEnd()).toBe(true);
  });

  test("reads u32 values above 2^31 as positive numbers", () => {
    expect(new PacketReader(Buffer.from([0xff, 0xff, 0xff, 0xff])).u32()).toBe(0xffffffff);
  });

  test.each([
    [[0x00], 0],
    [[0xfa], 250],
    [[0xfc, 0xfb, 0x00], 251],
    [[0xfc, 0xff, 0xff], 0xffff],
    [[0xfd, 0x00, 0x00, 0x01], 0x010000],
    [[0xfe, 0x01, 0, 0, 0, 0, 0, 0, 0], 1],
    [[0xfe, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x1f, 0x00], Number.MAX_SAFE_INTEGER],
  ])("length-encoded integer %j → %d", (bytes, expected) => {
    expect(new PacketReader(Buffer.from(bytes)).lenencInt()).toBe(expected);
  });

  test("refuses a length-encoded integer above 2^53", () => {
    protocolError(() => new PacketReader(Buffer.from([0xfe, 0, 0, 0, 0, 0, 0, 0x20, 0])).lenencInt());
  });

  test("refuses the 0xfb and 0xff markers as integers", () => {
    protocolError(() => new PacketReader(Buffer.from([0xfb])).lenencInt());
    protocolError(() => new PacketReader(Buffer.from([0xff])).lenencInt());
  });

  test("reads NUL-terminated and length-encoded strings", () => {
    const reader = new PacketReader(Buffer.from([0x61, 0x62, 0x00, 0x02, 0x63, 0x64, 0x65]));
    expect(reader.nulString()).toBe("ab");
    expect(reader.lenencBytes().toString()).toBe("cd");
    expect(reader.rest().toString()).toBe("e");
    expect(reader.remaining).toBe(0);
  });

  test("nulBytesOrRest accepts a missing terminator at the end of the packet", () => {
    expect(new PacketReader(Buffer.from("plugin")).nulBytesOrRest().toString()).toBe("plugin");
  });

  test("a missing NUL terminator is a protocol error", () => {
    protocolError(() => new PacketReader(Buffer.from("abc")).nulString());
  });

  test("reading past the end is a protocol error, never a partial value", () => {
    protocolError(() => new PacketReader(Buffer.from([0x01])).u16());
    protocolError(() => new PacketReader(Buffer.from([0x05, 0x61])).lenencBytes());
    protocolError(() => new PacketReader(Buffer.from([0x01])).bytes(2));
    protocolError(() => new PacketReader(Buffer.alloc(0)).u8());
  });

  test("a negative or NaN length is a protocol error and never moves the cursor back", () => {
    const reader = new PacketReader(Buffer.from([1, 2, 3, 4]));
    reader.u16();
    protocolError(() => reader.bytes(-1));
    protocolError(() => reader.bytes(Number.NaN));
    expect(reader.remaining).toBe(2);
    expect(reader.u16()).toBe(0x0403);
  });
});

describe("PacketWriter", () => {
  test("round-trips through PacketReader", () => {
    const payload = new PacketWriter()
      .u8(0xab)
      .u16(0x1234)
      .u32(0xfedcba98)
      .zeros(3)
      .nulString("root")
      .lenencInt(300)
      .lenencBytes(Buffer.from("xyz"))
      .bytes(Buffer.from([0x09]))
      .toBuffer();
    const reader = new PacketReader(payload);
    expect(reader.u8()).toBe(0xab);
    expect(reader.u16()).toBe(0x1234);
    expect(reader.u32()).toBe(0xfedcba98);
    expect([...reader.bytes(3)]).toEqual([0, 0, 0]);
    expect(reader.nulString()).toBe("root");
    expect(reader.lenencInt()).toBe(300);
    expect(reader.lenencBytes().toString()).toBe("xyz");
    expect(reader.u8()).toBe(0x09);
    expect(reader.atEnd()).toBe(true);
  });

  test.each([
    [250, [0xfa]],
    [251, [0xfc, 0xfb, 0x00]],
    [0x10000, [0xfd, 0x00, 0x00, 0x01]],
    [0x1000000, [0xfe, 0, 0, 0, 1, 0, 0, 0, 0]],
  ])("length-encodes %d", (value, expected) => {
    expect([...new PacketWriter().lenencInt(value).toBuffer()]).toEqual(expected);
  });

  test("refuses a NUL byte inside a NUL-terminated string", () => {
    expect(() => new PacketWriter().nulString("a\0b")).toThrow(expect.objectContaining({ code: "PARAMS_INVALID" }));
  });
});
