// driver/src/mysql/column.ts
// ColumnDefinition41: the metadata each value is decoded with.

import { PacketReader, protocolError } from "../transport/packet-reader";

export type Column = {
  readonly name: string;
  readonly type: number;
  readonly flags: number;
  readonly charset: number;
  /** Display length: 1 for TINYINT(1) and BIT(1). */
  readonly length: number;
  readonly decimals: number;
};

const FIXED_FIELDS_LENGTH = 0x0c;

export function parseColumn(payload: Buffer): Column {
  const reader = new PacketReader(payload);
  for (let index = 0; index < 4; index += 1) reader.lenencBytes(); // catalog, schema, table, org_table
  const name = reader.lenencBytes().toString("utf8");
  reader.lenencBytes(); // org_name
  if (reader.lenencInt() < FIXED_FIELDS_LENGTH) throw protocolError("short column definition");
  const charset = reader.u16();
  const length = reader.u32();
  const type = reader.u8();
  const flags = reader.u16();
  const decimals = reader.u8();
  return { name, type, flags, charset, length, decimals };
}
