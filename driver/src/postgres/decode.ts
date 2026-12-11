// driver/src/postgres/decode.ts
// Text-format column values → values that cross the FiveM bridge intact (plan §3.4, S1):
// the same Lua-facing shapes as MySQL. No BigInt, Date or Buffer: int8 beyond 2^53 and
// numeric are strings, dates milliseconds, bytea a tagged base64 string.

import type { DecodeSettings } from "../mysql/values";
import { binaryValue, integerValue, MAX_INTEGER_TEXT_LENGTH, type WireValue } from "../mysql/values";
import { protocolError } from "../transport/packet-reader";
import { OID } from "./constants";
import { dateToMs, timestampToMs, timestamptzToMs } from "./temporal";

const HEX_PREFIX = "\\x";
const INTEGER = /^-?[0-9]+$/;
const OCTAL_ESCAPE = /^[0-3][0-7]{2}$/;
const BACKSLASH = 0x5c;
const TRUE_TEXT = 0x74;
const FALSE_TEXT = 0x66;

function integer(text: string): number | string {
  if (text.length > MAX_INTEGER_TEXT_LENGTH) throw protocolError("integer value too long");
  if (!INTEGER.test(text)) throw protocolError("malformed integer value");
  return integerValue(BigInt(text));
}

/** bytea "escape" output: \\ is a backslash, \ooo an octal byte, anything else as is. */
function unescapeBytea(bytes: Buffer): Buffer {
  const out: number[] = [];
  let index = 0;
  while (index < bytes.length) {
    const byte = bytes[index] as number;
    if (byte !== BACKSLASH) {
      out.push(byte);
      index += 1;
    } else if (bytes[index + 1] === BACKSLASH) {
      out.push(BACKSLASH);
      index += 2;
    } else {
      const octal = bytes.toString("latin1", index + 1, index + 4);
      if (!OCTAL_ESCAPE.test(octal)) throw protocolError("malformed bytea value");
      out.push(Number.parseInt(octal, 8));
      index += 4;
    }
  }
  return Buffer.from(out);
}

/** The server sends exactly "t" or "f"; anything else is not a boolean answer. */
function bool(bytes: Buffer): boolean {
  const byte = bytes[0];
  if (bytes.length !== 1 || (byte !== TRUE_TEXT && byte !== FALSE_TEXT)) throw protocolError("malformed boolean value");
  return byte === TRUE_TEXT;
}

function bytea(bytes: Buffer): WireValue {
  if (bytes.toString("latin1", 0, 2) !== HEX_PREFIX) return binaryValue(unescapeBytea(bytes));
  const hex = bytes.toString("latin1", 2);
  if (hex.length % 2 !== 0 || !/^[0-9a-fA-F]*$/.test(hex)) throw protocolError("malformed bytea value");
  return binaryValue(Buffer.from(hex, "hex"));
}

/** One non-NULL column value in text format. Unknown types stay text (UTF-8, invalid bytes replaced). */
export function decodeValue(oid: number, bytes: Buffer, settings: DecodeSettings): WireValue {
  switch (oid) {
    case OID.INT2:
    case OID.INT4:
    case OID.OID:
    case OID.INT8:
      return integer(bytes.toString("latin1"));
    case OID.BOOL:
      return bool(bytes);
    case OID.FLOAT4:
    case OID.FLOAT8:
      return Number(bytes.toString("latin1"));
    case OID.BYTEA:
      return bytea(bytes);
    case OID.DATE:
      return dateToMs(bytes.toString("latin1"), settings.timezone);
    case OID.TIMESTAMP:
      return timestampToMs(bytes.toString("latin1"), settings.timezone);
    case OID.TIMESTAMPTZ:
      return timestamptzToMs(bytes.toString("latin1"));
    default:
      return bytes.toString("utf8");
  }
}
