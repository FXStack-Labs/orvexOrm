// driver/src/mysql/text-row.ts
// Text protocol row (COM_QUERY): every value a length-encoded string, NULL as 0xfb.

import { PacketReader, protocolError } from "../transport/packet-reader";
import type { Column } from "./column";
import { COLUMN_TYPE as T } from "./constants";
import { parseDateText, partsToMs } from "./temporal";
import {
  bitValue,
  type DecodeSettings,
  integerValue,
  isBooleanColumn,
  MAX_INTEGER_TEXT_LENGTH,
  stringValue,
  type WireValue,
} from "./values";

const NULL_MARKER = 0xfb;

function numberText(bytes: Buffer): number {
  const value = Number(bytes.toString("latin1"));
  if (Number.isNaN(value)) throw protocolError("malformed numeric value");
  return value;
}

function integerText(bytes: Buffer): bigint {
  if (bytes.length > MAX_INTEGER_TEXT_LENGTH) throw protocolError("integer value too long");
  try {
    return BigInt(bytes.toString("latin1"));
  } catch {
    throw protocolError("malformed integer value");
  }
}

/** Decodes one non-NULL text value by its column type (plan §3.4). */
export function decodeTextValue(bytes: Buffer, column: Column, settings: DecodeSettings): WireValue | null {
  switch (column.type) {
    case T.TINY:
      return isBooleanColumn(column) ? numberText(bytes) !== 0 : numberText(bytes);
    case T.SHORT:
    case T.INT24:
    case T.LONG:
    case T.YEAR:
    case T.FLOAT:
    case T.DOUBLE:
      return numberText(bytes);
    case T.LONGLONG:
      return integerValue(integerText(bytes));
    case T.DECIMAL:
    case T.NEWDECIMAL:
    case T.TIME:
    case T.JSON:
      return bytes.toString("utf8");
    case T.DATE:
    case T.NEWDATE:
    case T.DATETIME:
    case T.TIMESTAMP:
      return partsToMs(parseDateText(bytes.toString("latin1")), settings.timezone);
    case T.BIT:
      return bitValue(bytes, column);
    case T.NULL:
      return null;
    default:
      return stringValue(bytes, column);
  }
}

export function decodeTextRow(
  payload: Buffer,
  columns: readonly Column[],
  settings: DecodeSettings,
): Array<WireValue | null> {
  const reader = new PacketReader(payload);
  const values = columns.map((column) => {
    if (reader.peekU8() === NULL_MARKER) {
      reader.u8();
      return null;
    }
    return decodeTextValue(reader.lenencBytes(), column, settings);
  });
  if (!reader.atEnd()) throw protocolError("extra data after the last column of a row");
  return values;
}
