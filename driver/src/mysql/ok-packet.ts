// driver/src/mysql/ok-packet.ts
// OK packet (PROTOCOL_41, without SESSION_TRACK): affected rows, last insert id, status
// flags, warnings and the info text. With DEPRECATE_EOF a result set ends with the same
// packet under the 0xfe header.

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

function readOk(payload: Buffer): OkPacket {
  const reader = new PacketReader(payload);
  reader.u8();
  return {
    affectedRows: reader.lenencInt(),
    insertId: integerValue(reader.lenencBigInt()),
    statusFlags: reader.u16(),
    warnings: reader.u16(),
    info: reader.rest().toString("utf8"),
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
const WORD_CHAR = /[A-Za-z0-9_$]/;
/** Statements whose OK info text carries "Rows matched: m  Changed: c" (a CTE may lead UPDATE). */
const MATCHED_CHANGED_KEYWORDS: ReadonlySet<string> = new Set(["update", "with"]);

function skipLineComment(sql: string, from: number): number {
  const end = sql.indexOf("\n", from);
  return end === -1 ? sql.length : end + 1;
}

function skipBlockComment(sql: string, from: number): number {
  const end = sql.indexOf("*/", from + 2);
  return end === -1 ? sql.length : end + 2;
}

/** Index of the first character after leading spaces and comments; only ever moves forward. */
function firstTokenIndex(sql: string): number {
  let index = 0;
  while (index < sql.length) {
    const char = sql[index] as string;
    if (char.trim() === "") index += 1;
    else if (char === "#" || sql.startsWith("--", index)) index = skipLineComment(sql, index);
    else if (sql.startsWith("/*", index)) index = skipBlockComment(sql, index);
    else return index;
  }
  return index;
}

/** The first keyword of the statement, lowercased ("" when there is none). */
function leadingKeyword(sql: string): string {
  const start = firstTokenIndex(sql);
  let end = start;
  while (end < sql.length && WORD_CHAR.test(sql[end] as string)) end += 1;
  return sql.slice(start, end).toLowerCase();
}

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
