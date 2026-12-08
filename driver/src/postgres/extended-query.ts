// driver/src/postgres/extended-query.ts
// One statement through the extended protocol, in one write (plan §2.2 and §3.3):
// Parse (unnamed) + Bind + Describe + Execute + Sync, then every answer up to
// ReadyForQuery. Parameters are text with OID 0 (the server infers the type), except
// Buffers: bytea in binary. Results are text, decoded by type OID. A server error, a COPY
// or a result over the limits ends the command cleanly (ReadyForQuery read): it comes back
// as a failed Outcome. Anything that leaves the stream in an unknown state (a value that
// does not decode, an unexpected message) aborts the channel before it is thrown: the rest
// of the answer must never be read as the answer of the next command.

import type { BindValue } from "../fivem/params";
import type { Outcome, ResultLimits } from "../mysql/result-set";
import { failure, success, tooLarge } from "../mysql/result-set";
import { type DecodeSettings, type Row, type RowBuilder, rowBuilder, type WireValue } from "../mysql/values";
import { DriverError } from "../protocol/envelope";
import { protocolError } from "../transport/packet-reader";
import type { PgChannel } from "./channel";
import { FORMAT, OID, readTxStatus, type TxStatus } from "./constants";
import { decodeValue } from "./decode";
import { endsSession, parseNotice, serverError, sessionEnded } from "./errors";
import { bind, copyFail, describePortal, execute, parse, sync } from "./messages";
import { MessageReader } from "./reader";

export type PgResponse = {
  readonly rows: Row[];
  readonly columns: string[];
  /** CommandComplete tag ("" for an empty query). */
  readonly tag: string;
  /** Size of the row description and rows read. */
  readonly bytes: number;
};

export type PgOutcome = { readonly outcome: Outcome<PgResponse>; readonly txStatus: TxStatus };

type Field = { readonly name: string; readonly typeOid: number };

const NULL_LENGTH = -1;
/** Parse and Bind carry the parameter count as an unsigned 16-bit integer. */
export const MAX_PARAMS = 65535;
const UNEXPECTED = "unexpected error while reading a query answer";
const COPY_REFUSED = "COPY through the driver is not supported";

function invalidParam(position: number): DriverError {
  return new DriverError("PARAMS_INVALID", `params[${position}] is not a finite number`, { index: position });
}

type Encoded = { readonly types: number[]; readonly values: Array<Buffer | null>; readonly formats: number[] };

/** Text for everything but binary data; NaN and Infinity are refused, as on MySQL. */
export function encodeParams(params: readonly BindValue[]): Encoded {
  if (params.length > MAX_PARAMS) {
    throw new DriverError("PARAMS_INVALID", `${params.length} params given; PostgreSQL accepts at most ${MAX_PARAMS}`);
  }
  const types: number[] = [];
  const values: Array<Buffer | null> = [];
  const formats: number[] = [];
  params.forEach((value, index) => {
    if (Buffer.isBuffer(value)) {
      types.push(OID.BYTEA);
      values.push(value);
      formats.push(FORMAT.BINARY);
      return;
    }
    if (typeof value === "number" && !Number.isFinite(value)) throw invalidParam(index + 1);
    types.push(0);
    values.push(value === null ? null : Buffer.from(String(value), "utf8"));
    formats.push(FORMAT.TEXT);
  });
  return { types, values, formats };
}

/** RowDescription payload; exported for the parser fuzz suite. */
export function readFields(payload: Buffer): Field[] {
  const reader = new MessageReader(payload);
  const count = reader.i16();
  if (count < 0) throw protocolError("negative column count");
  const fields: Field[] = [];
  for (let index = 0; index < count; index += 1) {
    const name = reader.cstring();
    reader.bytes(6);
    const typeOid = reader.i32() >>> 0;
    reader.bytes(8);
    fields.push({ name, typeOid });
  }
  if (!reader.atEnd()) throw protocolError("unexpected bytes after the last column description");
  return fields;
}

/** DataRow payload against its description; exported for the parser fuzz suite. */
export function readRow(payload: Buffer, fields: readonly Field[], settings: DecodeSettings): Array<WireValue | null> {
  const reader = new MessageReader(payload);
  const count = reader.i16();
  if (count !== fields.length) throw protocolError("row does not match its description");
  const values = fields.map((field) => {
    const length = reader.i32();
    return length === NULL_LENGTH ? null : decodeValue(field.typeOid, reader.bytes(length), settings);
  });
  if (!reader.atEnd()) throw protocolError("unexpected bytes after the last column");
  return values;
}

/** Reading state of one command; mutable, local to readResponse. */
class Collector {
  fields: Field[] = [];
  names: string[] = [];
  private buildRow: RowBuilder = rowBuilder([]);
  rows: Row[] = [];
  bytes = 0;
  tag = "";
  error: DriverError | null = null;
  overflow = false;

  constructor(
    private readonly limits: ResultLimits,
    private readonly settings: DecodeSettings,
  ) {}

  describe(payload: Buffer): void {
    this.bytes += payload.length;
    this.fields = readFields(payload);
    this.names = this.fields.map((field) => field.name);
    this.buildRow = rowBuilder(this.names);
  }

  row(payload: Buffer): void {
    if (this.overflow) return;
    this.bytes += payload.length;
    if (this.rows.length >= this.limits.maxRows || this.bytes > this.limits.maxResultBytes) {
      // Keep reading to ReadyForQuery so the connection stays usable; nothing more is decoded.
      this.overflow = true;
      this.rows = [];
      return;
    }
    this.rows.push(this.buildRow(readRow(payload, this.fields, this.settings)));
  }

  fail(error: DriverError): void {
    this.error ??= error;
  }

  outcome(): Outcome<PgResponse> {
    if (this.error !== null) return failure(this.error);
    if (this.overflow) return failure(tooLarge(this.limits));
    return success({ rows: this.rows, columns: this.names, tag: this.tag, bytes: this.bytes });
  }
}

const IGNORED: ReadonlySet<string> = new Set(["1", "2", "n", "s", "d", "c"]);

/**
 * The error of an ErrorResponse within a command. A FATAL one ends the session: thrown at once
 * (inCommand closes the channel) rather than waiting for a ReadyForQuery that never comes.
 */
function commandError(payload: Buffer): DriverError {
  const notice = parseNotice(payload);
  if (endsSession(notice)) throw sessionEnded(notice);
  return serverError(notice);
}

async function readResponse(channel: PgChannel, collector: Collector): Promise<TxStatus> {
  for (;;) {
    const message = await channel.read();
    switch (message.type) {
      case "T":
        collector.describe(message.payload);
        break;
      case "D":
        collector.row(message.payload);
        break;
      case "C":
        collector.tag = new MessageReader(message.payload).cstring();
        break;
      case "I":
        collector.tag = "";
        break;
      case "E":
        collector.fail(commandError(message.payload));
        break;
      case "G":
        // The Sync sent with the query is ignored in copy-in mode: one more ends the command.
        collector.fail(new DriverError("STATEMENT_UNSUPPORTED", COPY_REFUSED));
        await channel.write(Buffer.concat([copyFail(COPY_REFUSED), sync()]));
        break;
      case "H":
        collector.fail(new DriverError("STATEMENT_UNSUPPORTED", COPY_REFUSED));
        break;
      case "Z":
        return readTxStatus(message.payload);
      default:
        if (!IGNORED.has(message.type)) throw protocolError("unexpected message in a query answer");
    }
  }
}

/** Runs the reads of one command; a throw leaves the stream unknown, so the channel is aborted. */
async function inCommand<T>(channel: PgChannel, request: Buffer, read: () => Promise<T>): Promise<T> {
  channel.beginCommand();
  try {
    await channel.write(request);
    const result = await read();
    channel.endCommand();
    return result;
  } catch (error) {
    const typed = error instanceof DriverError ? error : new DriverError("INTERNAL_ERROR", UNEXPECTED, {}, error);
    channel.abort(typed);
    throw typed;
  }
}

/** Sends the statement; the SQL is already numbered ($n) and checked against params. */
export async function runExtended(
  channel: PgChannel,
  sql: string,
  params: readonly BindValue[],
  limits: ResultLimits,
  settings: DecodeSettings,
): Promise<PgOutcome> {
  const encoded = encodeParams(params);
  const request = Buffer.concat([
    parse(sql, encoded.types),
    bind(encoded.values, encoded.formats),
    describePortal(),
    execute(),
    sync(),
  ]);
  const collector = new Collector(limits, settings);
  const txStatus = await inCommand(channel, request, () => readResponse(channel, collector));
  return { outcome: collector.outcome(), txStatus };
}

async function readSyncAnswer(channel: PgChannel): Promise<Outcome<TxStatus>> {
  let error: DriverError | null = null;
  for (;;) {
    const message = await channel.read();
    if (message.type === "Z") {
      const status = readTxStatus(message.payload);
      return error === null ? success(status) : failure(error);
    }
    if (message.type !== "E") throw protocolError("unexpected message in a ping answer");
    error ??= commandError(message.payload);
  }
}

/** Sync alone: the server answers ReadyForQuery (a round trip to the backend). */
export async function runSync(channel: PgChannel): Promise<TxStatus> {
  const outcome = await inCommand(channel, sync(), () => readSyncAnswer(channel));
  if (!outcome.ok) throw outcome.error;
  return outcome.value;
}
