// driver/src/mysql/binary-row.ts
// Binary protocol row (COM_STMT_EXECUTE): 0x00, NULL bitmap with a 2-bit offset, then the
// non-NULL values in their binary form. Decoded with the metadata EXECUTE sent back.

import { PacketReader, protocolError } from "../transport/packet-reader";
import type { Column } from "./column";
import { COLUMN_FLAG, COLUMN_TYPE as T } from "./constants";
import { formatTime, partsToMs, type TimeParts } from "./temporal";
import { decodeTextValue } from "./text-row";
import { type DecodeSettings, float32Value, integerValue, isBooleanColumn, type WireValue } from "./values";

const ROW_HEADER = 0x00;
const NULL_BITMAP_OFFSET = 2;
const ZERO_TIME: TimeParts = { negative: false, days: 0, hours: 0, minutes: 0, seconds: 0, microsecond: 0 };
// The only lengths the protocol allows (Binary Protocol Value): any other would shift the next column.
const DATE_LENGTHS: ReadonlySet<number> = new Set([0, 4, 7, 11]);
const TIME_LENGTHS: ReadonlySet<number> = new Set([0, 8, 12]);

function unsigned(column: Column): boolean {
  return (column.flags & COLUMN_FLAG.UNSIGNED) !== 0;
}

function readDate(reader: PacketReader, settings: DecodeSettings): number | null {
  const length = reader.u8();
  if (!DATE_LENGTHS.has(length)) throw protocolError(`binary date of ${length} bytes`);
  if (length === 0) return null;
  const year = reader.u16();
  const month = reader.u8();
  const day = reader.u8();
  const withTime = length >= 7;
  const hour = withTime ? reader.u8() : 0;
  const minute = withTime ? reader.u8() : 0;
  const second = withTime ? reader.u8() : 0;
  const microsecond = length >= 11 ? reader.u32() : 0;
  return partsToMs({ year, month, day, hour, minute, second, microsecond }, settings.timezone);
}

function readTime(reader: PacketReader, column: Column): string {
  const length = reader.u8();
  if (!TIME_LENGTHS.has(length)) throw protocolError(`binary TIME of ${length} bytes`);
  if (length === 0) return formatTime(ZERO_TIME, column.decimals);
  const negative = reader.u8() === 1;
  const days = reader.u32();
  const hours = reader.u8();
  const minutes = reader.u8();
  const seconds = reader.u8();
  const microsecond = length >= 12 ? reader.u32() : 0;
  return formatTime({ negative, days, hours, minutes, seconds, microsecond }, column.decimals);
}

function readTiny(reader: PacketReader, column: Column): number | boolean {
  const value = unsigned(column) ? reader.u8() : reader.i8();
  return isBooleanColumn(column) ? value !== 0 : value;
}

function readValue(reader: PacketReader, column: Column, settings: DecodeSettings): WireValue | null {
  switch (column.type) {
    case T.TINY:
      return readTiny(reader, column);
    case T.SHORT:
    case T.YEAR:
      return unsigned(column) || column.type === T.YEAR ? reader.u16() : reader.i16();
    case T.INT24:
    case T.LONG:
      return unsigned(column) ? reader.u32() : reader.i32();
    case T.LONGLONG:
      return integerValue(unsigned(column) ? reader.u64() : reader.i64());
    case T.FLOAT:
      return float32Value(reader.f32());
    case T.DOUBLE:
      return reader.f64();
    case T.DATE:
    case T.NEWDATE:
    case T.DATETIME:
    case T.TIMESTAMP:
      return readDate(reader, settings);
    case T.TIME:
      return readTime(reader, column);
    case T.NULL:
      return null;
    default:
      return decodeTextValue(reader.lenencBytes(), column, settings);
  }
}

function isNull(bitmap: Buffer, index: number): boolean {
  const bit = index + NULL_BITMAP_OFFSET;
  return ((bitmap[bit >> 3] ?? 0) & (1 << (bit & 7))) !== 0;
}

export function decodeBinaryRow(
  payload: Buffer,
  columns: readonly Column[],
  settings: DecodeSettings,
): Array<WireValue | null> {
  const reader = new PacketReader(payload);
  if (reader.u8() !== ROW_HEADER) throw protocolError("binary row without its header");
  const bitmap = reader.bytes(Math.floor((columns.length + 7 + NULL_BITMAP_OFFSET) / 8));
  const values = columns.map((column, index) => (isNull(bitmap, index) ? null : readValue(reader, column, settings)));
  if (!reader.atEnd()) throw protocolError("extra data after the last column of a row");
  return values;
}
