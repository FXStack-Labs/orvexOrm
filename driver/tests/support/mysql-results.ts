// driver/tests/support/mysql-results.ts
// Server-side result packets for tests (column definitions, rows, OK/EOF, prepare answers),
// written from the protocol documentation.

import { COLUMN_TYPE } from "../../src/mysql/constants";
import { PacketWriter } from "../../src/transport/packet-writer";

export const UTF8MB4 = 255;
export const BINARY = 63;

export type ColumnSpec = {
  readonly name: string;
  readonly type: number;
  readonly flags?: number;
  readonly charset?: number;
  readonly length?: number;
  readonly decimals?: number;
};

const STRING_TYPES: ReadonlySet<number> = new Set([
  COLUMN_TYPE.VARCHAR,
  COLUMN_TYPE.VAR_STRING,
  COLUMN_TYPE.STRING,
  COLUMN_TYPE.ENUM,
  COLUMN_TYPE.SET,
  COLUMN_TYPE.TINY_BLOB,
  COLUMN_TYPE.MEDIUM_BLOB,
  COLUMN_TYPE.LONG_BLOB,
  COLUMN_TYPE.BLOB,
]);

function lenencText(writer: PacketWriter, text: string): PacketWriter {
  return writer.lenencBytes(Buffer.from(text, "utf8"));
}

/** ColumnDefinition41. Strings default to utf8mb4, everything else to the binary charset. */
export function columnDef(spec: ColumnSpec): Buffer {
  const writer = new PacketWriter();
  for (const part of ["def", "orvex_test", "t", "t", spec.name, spec.name]) lenencText(writer, part);
  const charset = spec.charset ?? (STRING_TYPES.has(spec.type) ? UTF8MB4 : BINARY);
  return writer
    .u8(0x0c)
    .u16(charset)
    .u32(spec.length ?? 11)
    .u8(spec.type)
    .u16(spec.flags ?? 0)
    .u8(spec.decimals ?? 0)
    .u16(0)
    .toBuffer();
}

export function columnCount(count: number): Buffer {
  return new PacketWriter().lenencInt(count).toBuffer();
}

/** Text protocol row: every value a length-encoded string, NULL as 0xfb. */
export function textRow(values: ReadonlyArray<string | Buffer | null>): Buffer {
  const writer = new PacketWriter();
  for (const value of values) {
    if (value === null) writer.u8(0xfb);
    else writer.lenencBytes(typeof value === "string" ? Buffer.from(value, "utf8") : value);
  }
  return writer.toBuffer();
}

/** Binary protocol row: 0x00, NULL bitmap (offset 2), then the encoded non-NULL values. */
export function binaryRow(values: ReadonlyArray<Buffer | null>): Buffer {
  const bitmap = Buffer.alloc(Math.floor((values.length + 7 + 2) / 8));
  values.forEach((value, index) => {
    if (value === null) {
      const bit = index + 2;
      bitmap[bit >> 3] = (bitmap[bit >> 3] ?? 0) | (1 << (bit & 7));
    }
  });
  const encoded = values.filter((value): value is Buffer => value !== null);
  return Buffer.concat([Buffer.from([0x00]), bitmap, ...encoded]);
}

/** Length-encoded bytes, as binary rows carry strings and decimals. */
export function lenenc(value: string | Buffer): Buffer {
  return new PacketWriter().lenencBytes(typeof value === "string" ? Buffer.from(value, "utf8") : value).toBuffer();
}

export type OkSpec = {
  readonly affectedRows?: number;
  readonly insertId?: bigint;
  readonly status?: number;
  readonly warnings?: number;
  readonly info?: string;
};

function okBody(header: number, spec: OkSpec): Buffer {
  const insertId = spec.insertId ?? 0n;
  const id = Buffer.alloc(9);
  id[0] = 0xfe;
  id.writeBigUInt64LE(insertId, 1);
  const writer = new PacketWriter().u8(header).lenencInt(spec.affectedRows ?? 0);
  if (insertId <= 0xfan) writer.u8(Number(insertId));
  else writer.bytes(id);
  writer.u16(spec.status ?? 0x0002).u16(spec.warnings ?? 0);
  // Without SESSION_TRACK the protocol documents a plain string, but the servers send it length-encoded.
  if (spec.info !== undefined) writer.lenencBytes(Buffer.from(spec.info, "utf8"));
  return writer.toBuffer();
}

export function ok(spec: OkSpec = {}): Buffer {
  return okBody(0x00, spec);
}

/** End of a result set with DEPRECATE_EOF: an OK packet with the 0xfe header. */
export function eof(spec: OkSpec = {}): Buffer {
  return okBody(0xfe, spec);
}

export function prepareOk(statementId: number, columns: number, params: number, warnings = 0): Buffer {
  return new PacketWriter().u8(0x00).u32(statementId).u16(columns).u16(params).u8(0).u16(warnings).toBuffer();
}

/** Every packet of a text result set after the request: count, columns, rows, EOF. */
export function textResult(
  columns: readonly ColumnSpec[],
  rows: ReadonlyArray<ReadonlyArray<string | null>>,
): Buffer[] {
  return [columnCount(columns.length), ...columns.map(columnDef), ...rows.map(textRow), eof()];
}
