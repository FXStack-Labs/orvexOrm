// driver/src/mysql/result-set.ts
// Response to COM_QUERY or COM_STMT_EXECUTE: OK, ERR, or a result set (column count,
// column definitions, rows, then an OK packet under the 0xfe header with DEPRECATE_EOF).
// A server error or a result over the limits ends the command cleanly: it comes back as
// a failed Outcome. Anything that leaves the stream in an unknown state is thrown, and
// the caller closes the connection.

import { DriverError } from "../protocol/envelope";
import { PacketReader, protocolError } from "../transport/packet-reader";
import type { PacketChannel } from "./channel";
import { type Column, parseColumn } from "./column";
import { PACKET, SERVER_STATUS } from "./constants";
import { parseErrPacket } from "./err-packet";
import { isEofPacket, type OkPacket, parseEofPacket, parseOkPacket } from "./ok-packet";
import { queryError } from "./query-errors";
import { type Row, rowBuilder, type WireValue } from "./values";

export type ResultLimits = { readonly maxRows: number; readonly maxResultBytes: number };
export type RowDecoder = (payload: Buffer, columns: readonly Column[]) => Array<WireValue | null>;

export type Response =
  | { readonly kind: "ok"; readonly ok: OkPacket }
  | {
      readonly kind: "rows";
      readonly columns: readonly Column[];
      readonly rows: Row[];
      readonly end: OkPacket;
      /** Size of the column definitions and rows read. */
      readonly bytes: number;
    };

/** Result of a command whose last packet was read: the stream is ready for the next one. */
export type Outcome<T> = { readonly ok: true; readonly value: T } | { readonly ok: false; readonly error: DriverError };

export function success<T>(value: T): Outcome<T> {
  return { ok: true, value };
}

export function failure<T>(error: DriverError): Outcome<T> {
  return { ok: false, error };
}

const MULTI_RESULTS_REFUSED =
  "the statement returned several results; multiple statements and procedures returning rows are not supported";

function checkSingleResult(ok: OkPacket): OkPacket {
  if ((ok.statusFlags & SERVER_STATUS.MORE_RESULTS_EXISTS) !== 0) {
    throw new DriverError("STATEMENT_UNSUPPORTED", MULTI_RESULTS_REFUSED);
  }
  return ok;
}

function serverFailure<T>(payload: Buffer): Outcome<T> {
  return failure(queryError(parseErrPacket(payload)));
}

/** LOCAL INFILE was never announced: answer with an empty packet (no file) and give up. */
async function refuseLocalInfile(channel: PacketChannel): Promise<never> {
  await channel.write(Buffer.alloc(0));
  throw protocolError("the server asked for a local file (LOCAL INFILE), which the driver never sends");
}

type ColumnsRead = { readonly columns: Column[]; readonly bytes: number };

/**
 * Column definitions count toward maxResultBytes: a server announcing a huge column count
 * cannot grow the heap past the limit. Beyond it the definitions are read but not kept.
 */
async function readColumns(channel: PacketChannel, count: number, limits: ResultLimits): Promise<ColumnsRead> {
  const columns: Column[] = [];
  let bytes = 0;
  for (let index = 0; index < count; index += 1) {
    const payload = await channel.read();
    bytes += payload.length;
    if (bytes <= limits.maxResultBytes) columns.push(parseColumn(payload));
  }
  return { columns, bytes };
}

/** A result over maxRows or maxResultBytes (MySQL and PostgreSQL alike). */
export function tooLarge(limits: ResultLimits): DriverError {
  return new DriverError(
    "RESULT_TOO_LARGE",
    `the result has more than ${limits.maxRows} rows or ${limits.maxResultBytes} bytes; paginate the query (LIMIT)`,
  );
}

async function readRows(
  channel: PacketChannel,
  { columns, bytes: columnBytes }: ColumnsRead,
  decode: RowDecoder,
  limits: ResultLimits,
): Promise<Outcome<Response>> {
  const buildRow = rowBuilder(columns.map((column) => column.name));
  let rows: Row[] = [];
  let bytes = columnBytes;
  let overflow = bytes > limits.maxResultBytes;
  for (;;) {
    const payload = await channel.read();
    if (payload[0] === PACKET.ERR) return serverFailure(payload);
    if (isEofPacket(payload)) {
      const end = checkSingleResult(parseEofPacket(payload));
      return overflow ? failure(tooLarge(limits)) : success({ kind: "rows", columns, rows, end, bytes });
    }
    if (overflow) continue;
    bytes += payload.length;
    if (rows.length >= limits.maxRows || bytes > limits.maxResultBytes) {
      // Keep reading to the end so the connection stays usable; nothing more is decoded.
      overflow = true;
      rows = [];
      continue;
    }
    rows.push(buildRow(decode(payload, columns)));
  }
}

export async function readResponse(
  channel: PacketChannel,
  decode: RowDecoder,
  limits: ResultLimits,
): Promise<Outcome<Response>> {
  const first = await channel.read();
  const kind = first[0];
  if (kind === PACKET.ERR) return serverFailure(first);
  if (kind === PACKET.OK) return success({ kind: "ok", ok: checkSingleResult(parseOkPacket(first)) });
  if (kind === PACKET.LOCAL_INFILE) return refuseLocalInfile(channel);
  const reader = new PacketReader(first);
  const count = reader.lenencInt();
  if (!reader.atEnd() || count === 0) throw protocolError("malformed column count");
  return readRows(channel, await readColumns(channel, count, limits), decode, limits);
}
