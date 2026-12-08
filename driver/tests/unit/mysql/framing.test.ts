// driver/tests/unit/mysql/framing.test.ts

import { describe, expect, test } from "bun:test";
import { MAX_FRAME_PAYLOAD, MysqlFramer } from "../../../src/mysql/framing";
import { authSwitch, errPacket, greeting, moreData, okPacket } from "../../support/mysql-packets";

function frame(seq: number, payload: Buffer): Buffer {
  const header = Buffer.alloc(4);
  header.writeUIntLE(payload.length, 0, 3);
  header[3] = seq;
  return Buffer.concat([header, payload]);
}

function pushAll(framer: MysqlFramer, data: Buffer, step: number): Buffer[] {
  const out: Buffer[] = [];
  for (let offset = 0; offset < data.length; offset += step) {
    out.push(...framer.push(data.subarray(offset, offset + step)));
  }
  return out;
}

describe("MysqlFramer.push", () => {
  test("decodes one packet and expects the next sequence id", () => {
    const framer = new MysqlFramer();
    expect(framer.push(frame(0, Buffer.from("hello")))).toEqual([Buffer.from("hello")]);
    expect(framer.push(frame(1, Buffer.from("next")))).toEqual([Buffer.from("next")]);
  });

  test("decodes two packets delivered in one chunk", () => {
    const data = Buffer.concat([frame(0, Buffer.from("a")), frame(1, Buffer.from("bc"))]);
    expect(new MysqlFramer().push(data)).toEqual([Buffer.from("a"), Buffer.from("bc")]);
  });

  test("decodes the same packets whatever the chunk size, down to one byte", () => {
    const data = Buffer.concat([frame(0, Buffer.from("first")), frame(1, Buffer.alloc(0)), frame(2, Buffer.from("z"))]);
    for (let step = 1; step <= data.length; step += 1) {
      expect(pushAll(new MysqlFramer(), data, step)).toEqual([Buffer.from("first"), Buffer.alloc(0), Buffer.from("z")]);
    }
  });

  test("decodes real server packets whatever the chunk size, down to one byte", () => {
    const pem = Buffer.from(`-----BEGIN PUBLIC KEY-----\n${"A".repeat(392)}\n-----END PUBLIC KEY-----\n`);
    const payloads = [
      greeting(),
      authSwitch("mysql_native_password", Buffer.from("ABCDEFGHIJKLMNOPQRST")),
      moreData(Buffer.from([0x04])),
      moreData(pem),
      errPacket(1045, "28000", "Access denied"),
      okPacket(),
    ];
    const data = Buffer.concat(payloads.map((payload, seq) => frame(seq, payload)));
    for (let step = 1; step <= data.length; step += 1) {
      expect(pushAll(new MysqlFramer(), data, step)).toEqual(payloads);
    }
  });

  test("keeps a partial packet until it is complete", () => {
    const framer = new MysqlFramer();
    const data = frame(0, Buffer.from("partial"));
    expect(framer.push(data.subarray(0, 6))).toEqual([]);
    expect(framer.buffered).toBe(6);
    expect(framer.push(data.subarray(6))).toEqual([Buffer.from("partial")]);
    expect(framer.buffered).toBe(0);
  });

  test("a wrong sequence id stalls decoding; the channel decides (PROTOCOL_ERROR or a new sequence)", () => {
    const framer = new MysqlFramer();
    expect(framer.push(frame(3, Buffer.from("x")))).toEqual([]);
    expect(framer.stalled).toBe(true);
    expect(framer.buffered).toBe(5);
  });

  test("payloads before a frame out of sequence are returned, the frame decodes after a reset (A-02)", () => {
    const framer = new MysqlFramer();
    const data = Buffer.concat([frame(0, Buffer.from("ok")), frame(0, Buffer.from("idle"))]);
    expect(framer.push(data)).toEqual([Buffer.from("ok")]);
    expect(framer.stalled).toBe(true);
    framer.resetSequence();
    expect(framer.push(Buffer.alloc(0))).toEqual([Buffer.from("idle")]);
    expect(framer.stalled).toBe(false);
  });

  test("reassembles a payload split at 16 MiB - 1", () => {
    const big = Buffer.alloc(MAX_FRAME_PAYLOAD + 10, 0x61);
    const data = Buffer.concat([
      frame(0, big.subarray(0, MAX_FRAME_PAYLOAD)),
      frame(1, big.subarray(MAX_FRAME_PAYLOAD)),
    ]);
    const out = new MysqlFramer().push(data);
    expect(out).toHaveLength(1);
    expect(out[0]?.equals(big)).toBe(true);
  });

  test("a payload of exactly 16 MiB - 1 ends with an empty packet", () => {
    const big = Buffer.alloc(MAX_FRAME_PAYLOAD, 0x62);
    const framer = new MysqlFramer();
    expect(framer.push(frame(0, big))).toEqual([]);
    const out = framer.push(frame(1, Buffer.alloc(0)));
    expect(out[0]?.length).toBe(MAX_FRAME_PAYLOAD);
  });

  test("refuses a packet announced above maxPacketBytes before receiving it", () => {
    const framer = new MysqlFramer(1024);
    const header = Buffer.from([0x01, 0x04, 0x00, 0x00]);
    expect(() => framer.push(header)).toThrow(
      expect.objectContaining({ code: "PROTOCOL_ERROR", message: expect.stringContaining("(1024 bytes)") }),
    );
  });

  test("refuses split frames whose total exceeds maxPacketBytes", () => {
    const framer = new MysqlFramer(MAX_FRAME_PAYLOAD + 5);
    const first = frame(0, Buffer.alloc(MAX_FRAME_PAYLOAD));
    expect(framer.push(first)).toEqual([]);
    expect(() => framer.push(Buffer.from([0x10, 0x00, 0x00, 0x01]))).toThrow(
      expect.objectContaining({ code: "PROTOCOL_ERROR" }),
    );
  });
});

describe("MysqlFramer.encode", () => {
  test("frames a payload with the next sequence id", () => {
    const framer = new MysqlFramer();
    framer.push(frame(0, Buffer.from("greeting")));
    expect([...framer.encode(Buffer.from("ab"))]).toEqual([0x02, 0x00, 0x00, 0x01, 0x61, 0x62]);
    expect(framer.encode(Buffer.from("c"))[3]).toBe(2);
  });

  test("resetSequence starts a new command at 0", () => {
    const framer = new MysqlFramer();
    framer.encode(Buffer.from("x"));
    framer.resetSequence();
    expect(framer.encode(Buffer.from("y"))[3]).toBe(0);
  });

  test("splits a large payload and the reader reassembles it", () => {
    const big = Buffer.alloc(MAX_FRAME_PAYLOAD * 2 + 3, 0x63);
    const encoded = new MysqlFramer().encode(big);
    expect(encoded.length).toBe(big.length + 3 * 4);
    expect(encoded.readUIntLE(0, 3)).toBe(MAX_FRAME_PAYLOAD);
    const out = new MysqlFramer().push(encoded);
    expect(out[0]?.equals(big)).toBe(true);
  });

  test("adds an empty trailing frame after an exact multiple of 16 MiB - 1", () => {
    const encoded = new MysqlFramer().encode(Buffer.alloc(MAX_FRAME_PAYLOAD));
    expect(encoded.length).toBe(MAX_FRAME_PAYLOAD + 8);
    expect([...encoded.subarray(encoded.length - 4)]).toEqual([0, 0, 0, 1]);
  });

  test("sequence ids wrap at 256", () => {
    const framer = new MysqlFramer();
    for (let index = 0; index < 255; index += 1) framer.encode(Buffer.alloc(0));
    expect(framer.encode(Buffer.alloc(0))[3]).toBe(255);
    expect(framer.encode(Buffer.alloc(0))[3]).toBe(0);
  });
});
