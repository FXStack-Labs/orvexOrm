// driver/src/transport/packet-writer.ts
// Little-endian payload builder. The payload is assembled once, by toBuffer().

import { DriverError } from "../protocol/envelope";

const LENENC_ONE_BYTE_MAX = 0xfa;
const TWO_BYTES_MAX = 0xffff;
const THREE_BYTES_MAX = 0xffffff;
const WORD = 0x100000000;

export class PacketWriter {
  private readonly parts: Buffer[] = [];

  private push(part: Buffer): this {
    this.parts.push(part);
    return this;
  }

  u8(value: number): this {
    return this.push(Buffer.from([value & 0xff]));
  }

  u16(value: number): this {
    const part = Buffer.alloc(2);
    part.writeUInt16LE(value);
    return this.push(part);
  }

  u32(value: number): this {
    const part = Buffer.alloc(4);
    part.writeUInt32LE(value >>> 0);
    return this.push(part);
  }

  bytes(value: Buffer): this {
    return this.push(value);
  }

  zeros(count: number): this {
    return this.push(Buffer.alloc(count));
  }

  /** NUL-terminated UTF-8 string; an inner NUL would cut the field, so it is refused. */
  nulString(value: string): this {
    if (value.includes("\0")) throw new DriverError("PARAMS_INVALID", "a protocol string field contains a NUL byte");
    return this.push(Buffer.from(`${value}\0`, "utf8"));
  }

  lenencInt(value: number): this {
    if (value <= LENENC_ONE_BYTE_MAX) return this.u8(value);
    if (value <= TWO_BYTES_MAX) return this.u8(0xfc).u16(value);
    if (value <= THREE_BYTES_MAX) {
      const part = Buffer.alloc(4);
      part[0] = 0xfd;
      part.writeUIntLE(value, 1, 3);
      return this.push(part);
    }
    return this.u8(0xfe)
      .u32(value % WORD)
      .u32(Math.floor(value / WORD));
  }

  lenencBytes(value: Buffer): this {
    return this.lenencInt(value.length).bytes(value);
  }

  toBuffer(): Buffer {
    return Buffer.concat(this.parts);
  }
}
