// driver/src/mysql/ok-packet.ts
// OK packet (PROTOCOL_41, without SESSION_TRACK): affected rows, last insert id, status
// flags, warnings and the info text. With DEPRECATE_EOF a result set ends with the same
// packet under the 0xfe header.

import { leadingKeyword } from "../statement-guard";
import { PacketReader, protocolError } from "../transport/packet-reader";
import { PACKET } from "./constants";
import { integerValue } from "./values";

export type OkPacket = {
  /** Rows found (CLIENT_FOUND_ROWS), not only the changed ones. */
  readonly affectedRows: number;
  /** Above 2^53 - 1 as a decimal string. */
  readonly insertId: number | string;
  readonly statusFlags: number;
  readonly warnings: number;
  readonly info: string;
};

const EOF_HEADER = 0xfe;

export function isOkPacket(payload: Buffer): boolean {
  return payload[0] === PACKET.OK;
}

/** End of a result set: 0xfe header, shorter than a 16 MiB row that would start the same way. */
export function isEofPacket(payload: Buffer): boolean {
  return payload[0] === EOF_HEADER && payload.length < 0xffffff;
}

/**
 * The info text. The protocol documents a plain string here without SESSION_TRACK, but mysqld
 * and mariadbd still send its length first, and that byte reads as a digit for a text of 48
 * to 57 bytes ("Rows matched: 50000  Changed: 12345  Warnings: 0"). Taken off when it fits.
 */
function readInfo(rest: Buffer): string {
  const prefixed = rest.length > 0 && rest[0] === rest.length - 1;
  return rest.toString("utf8", prefixed ? 1 : 0);
}

function readOk(payload: Buffer): OkPacket {
  const reader = new PacketReader(payload);
  reader.u8();
  return {
    affectedRows: reader.lenencInt(),
    insertId: integerValue(reader.lenencBigInt()),
    statusFlags: reader.u16(),
    warnings: reader.u16(),
    info: readInfo(reader.rest()),
  };
}

export function parseOkPacket(payload: Buffer): OkPacket {
  if (!isOkPacket(payload)) throw protocolError("expected an OK packet");
  return readOk(payload);
}

export function parseEofPacket(payload: Buffer): OkPacket {
  if (!isEofPacket(payload)) throw protocolError("expected the end of a result set");
  return readOk(payload);
}

// ─── Changed rows ───

const INTEGER = /\d+/g;
/** Statements whose OK info text carries "Rows matched: m  Changed: c" (a CTE may lead UPDATE). */
const MATCHED_CHANGED_KEYWORDS: ReadonlySet<string> = new Set(["update", "with"]);

/**
 * Rows whose value really changed. The server only tells it for UPDATE (also behind a WITH
 * clause), in the info text ("Rows matched: 3  Changed: 1  Warnings: 0", translated with
 * lc_messages, numbers in the same order): the second number. Any other statement changed
 * every affected row.
 */
export function changedRows(sql: string, ok: OkPacket): number {
  if (!MATCHED_CHANGED_KEYWORDS.has(leadingKeyword(sql))) return ok.affectedRows;
  const numbers = ok.info.match(INTEGER);
  const changed = numbers?.[1];
  return changed === undefined ? ok.affectedRows : Number(changed);
}
