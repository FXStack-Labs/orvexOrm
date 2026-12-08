// driver/src/transport/packet-reader.ts
// Bounds-checked little-endian cursor over one received packet payload.
// Any read past the end is a PROTOCOL_ERROR, never a partial value.

import { DriverError } from "../protocol/envelope";

const LENENC_2_BYTES = 0xfc;
const LENENC_3_BYTES = 0xfd;
const LENENC_8_BYTES = 0xfe;
const LENENC_NULL = 0xfb;
const LENENC_ONE_BYTE_MAX = 0xfa;
const MAX_SAFE_HIGH_WORD = 0x1fffff;

export function protocolError(detail: string): DriverError {
  return new DriverError("PROTOCOL_ERROR", `unexpected data from the database server: ${detail}`);
}

export class PacketReader {
  private offset = 0;

  constructor(private readonly payload: Buffer) {}

  get remaining(): number {
    return this.payload.length - this.offset;
  }

  atEnd(): boolean {
    return this.remaining === 0;
  }

  private take(count: number): number {
    // Also refuses a negative or NaN count, which would move the cursor back.
    if (!(count >= 0 && count <= this.remaining)) throw protocolError("truncated packet");
    const start = this.offset;
    this.offset += count;
    return start;
  }

  u8(): number {
    return this.payload.readUInt8(this.take(1));
  }

  u16(): number {
    return this.payload.readUInt16LE(this.take(2));
  }

  u24(): number {
    return this.payload.readUIntLE(this.take(3), 3);
  }

  u32(): number {
    return this.payload.readUInt32LE(this.take(4));
  }

  /** Next byte without consuming it. */
  peekU8(): number {
    if (this.remaining < 1) throw protocolError("truncated packet");
    return this.payload.readUInt8(this.offset);
  }

  i8(): number {
    return this.payload.readInt8(this.take(1));
  }

  i16(): number {
    return this.payload.readInt16LE(this.take(2));
  }

  i32(): number {
    return this.payload.readInt32LE(this.take(4));
  }

  u64(): bigint {
    return this.payload.readBigUInt64LE(this.take(8));
  }

  i64(): bigint {
    return this.payload.readBigInt64LE(this.take(8));
  }

  f32(): number {
    return this.payload.readFloatLE(this.take(4));
  }

  f64(): number {
    return this.payload.readDoubleLE(this.take(8));
  }

  /** Length-encoded integer over the whole 64-bit range (insert ids). */
  lenencBigInt(): bigint {
    if (this.peekU8() !== LENENC_8_BYTES) return BigInt(this.lenencInt());
    this.u8();
    return this.u64();
  }

  bytes(count: number): Buffer {
    const start = this.take(count);
    return this.payload.subarray(start, start + count);
  }

  skip(count: number): void {
    this.take(count);
  }

  rest(): Buffer {
    return this.bytes(this.remaining);
  }

  /** Length-encoded integer; above 2^53 is refused here (64-bit values get their own reader in J3). */
  lenencInt(): number {
    const first = this.u8();
    if (first <= LENENC_ONE_BYTE_MAX) return first;
    if (first === LENENC_2_BYTES) return this.u16();
    if (first === LENENC_3_BYTES) return this.u24();
    if (first !== LENENC_8_BYTES) {
      throw protocolError(first === LENENC_NULL ? "NULL where an integer was expected" : "invalid integer marker");
    }
    const low = this.u32();
    const high = this.u32();
    if (high > MAX_SAFE_HIGH_WORD) throw protocolError("integer above 2^53");
    return high * 0x100000000 + low;
  }

  lenencBytes(): Buffer {
    return this.bytes(this.lenencInt());
  }

  nulBytes(): Buffer {
    const end = this.payload.indexOf(0, this.offset);
    if (end < 0) throw protocolError("missing string terminator");
    const value = this.payload.subarray(this.offset, end);
    this.offset = end + 1;
    return value;
  }

  /** NUL-terminated, or running to the end of the packet (some servers omit the last NUL). */
  nulBytesOrRest(): Buffer {
    return this.payload.indexOf(0, this.offset) < 0 ? this.rest() : this.nulBytes();
  }

  nulString(): string {
    return this.nulBytes().toString("utf8");
  }
}
