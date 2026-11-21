// driver/src/postgres/reader.ts
// Bounds-checked big-endian cursor over one PostgreSQL message payload.
// Any read past the end is a PROTOCOL_ERROR, never a partial value.

import { protocolError } from "../transport/packet-reader";

export class MessageReader {
  private offset = 0;

  constructor(private readonly payload: Buffer) {}

  get remaining(): number {
    return this.payload.length - this.offset;
  }

  atEnd(): boolean {
    return this.remaining === 0;
  }

  private take(count: number): number {
    if (count < 0 || count > this.remaining) throw protocolError("truncated message");
    const start = this.offset;
    this.offset += count;
    return start;
  }

  u8(): number {
    return this.payload.readUInt8(this.take(1));
  }

  i16(): number {
    return this.payload.readInt16BE(this.take(2));
  }

  u16(): number {
    return this.payload.readUInt16BE(this.take(2));
  }

  i32(): number {
    return this.payload.readInt32BE(this.take(4));
  }

  bytes(count: number): Buffer {
    const start = this.take(count);
    return this.payload.subarray(start, start + count);
  }

  rest(): Buffer {
    return this.bytes(this.remaining);
  }

  /** NUL-terminated string. */
  cstring(): string {
    const end = this.payload.indexOf(0, this.offset);
    if (end < 0) throw protocolError("missing string terminator");
    const value = this.payload.toString("utf8", this.offset, end);
    this.offset = end + 1;
    return value;
  }
}
