// driver/tests/unit/transport/byte-queue.test.ts

import { describe, expect, spyOn, test } from "bun:test";
import { MysqlFramer } from "../../../src/mysql/framing";
import { ByteQueue } from "../../../src/transport/byte-queue";

const CHUNK_BYTES = 64 * 1024;

/** Counts the bytes copied by Buffer.concat while `run` executes. */
function concatenatedBytes(run: () => void): number {
  let copied = 0;
  const original = Buffer.concat;
  const spy = spyOn(Buffer, "concat").mockImplementation((list, totalLength) => {
    const result = original(list, totalLength);
    copied += result.length;
    return result;
  });
  try {
    run();
  } finally {
    spy.mockRestore();
  }
  return copied;
}

describe("ByteQueue", () => {
  test("peek reads across chunks without consuming them", () => {
    const queue = new ByteQueue();
    queue.push(Buffer.from([1]));
    queue.push(Buffer.from([2, 3]));
    queue.push(Buffer.from([4, 5, 6]));
    expect([...queue.peek(4)]).toEqual([1, 2, 3, 4]);
    expect(queue.length).toBe(6);
    expect([...queue.take(6)]).toEqual([1, 2, 3, 4, 5, 6]);
    expect(queue.length).toBe(0);
  });

  test("take consumes partial chunks in order", () => {
    const queue = new ByteQueue();
    queue.push(Buffer.from([1, 2, 3]));
    queue.push(Buffer.from([4, 5]));
    expect([...queue.take(2)]).toEqual([1, 2]);
    expect([...queue.take(2)]).toEqual([3, 4]);
    expect([...queue.peek(1)]).toEqual([5]);
    expect(queue.length).toBe(1);
  });

  test("peek merges only the leading chunks it needs, once, not the whole queue", () => {
    const queue = new ByteQueue();
    queue.push(Buffer.from([1, 2]));
    queue.push(Buffer.from([3, 4]));
    for (let index = 0; index < 64; index += 1) queue.push(Buffer.alloc(CHUNK_BYTES));
    const copied = concatenatedBytes(() => {
      for (let index = 0; index < 100; index += 1) queue.peek(4);
    });
    expect(copied).toBeLessThanOrEqual(4);
  });

  test("many takes keep working once the consumed head grows", () => {
    const queue = new ByteQueue();
    for (let index = 0; index < 5000; index += 1) queue.push(Buffer.from([index & 0xff]));
    for (let index = 0; index < 5000; index += 1) expect(queue.take(1)[0]).toBe(index & 0xff);
    expect(queue.length).toBe(0);
  });
});

describe("MysqlFramer: header split across reads", () => {
  test("a large frame whose header arrives in pieces is copied a linear number of times", () => {
    const length = 4 * 1024 * 1024;
    const header = Buffer.alloc(4);
    header.writeUIntLE(length, 0, 3);
    const body = Buffer.alloc(length, 0x61);
    const framer = new MysqlFramer();
    let payloads: Buffer[] = [];
    const copied = concatenatedBytes(() => {
      framer.push(header.subarray(0, 2));
      framer.push(header.subarray(2));
      for (let offset = 0; offset < length; offset += CHUNK_BYTES) {
        payloads = payloads.concat(framer.push(body.subarray(offset, offset + CHUNK_BYTES)));
      }
    });
    expect(payloads).toHaveLength(1);
    expect(payloads[0]?.length).toBe(length);
    expect(copied).toBeLessThanOrEqual(2 * length);
  });
});
