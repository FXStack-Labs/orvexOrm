// driver/src/mysql/ok-packet.ts
// OK packet (PROTOCOL_41): affected rows, last insert id, status flags, warnings.

import { PacketReader, protocolError } from "../transport/packet-reader";
import { PACKET } from "./constants";

export type OkPacket = {
  readonly affectedRows: number;
  readonly insertId: number;
  readonly statusFlags: number;
  readonly warnings: number;
};

export function isOkPacket(payload: Buffer): boolean {
  return payload[0] === PACKET.OK;
}

export function parseOkPacket(payload: Buffer): OkPacket {
  if (!isOkPacket(payload)) throw protocolError("expected an OK packet");
  const reader = new PacketReader(payload);
  reader.u8();
  return {
    affectedRows: reader.lenencInt(),
    insertId: reader.lenencInt(),
    statusFlags: reader.u16(),
    warnings: reader.u16(),
  };
}
